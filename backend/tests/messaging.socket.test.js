const http = require('http');
const request = require('supertest');
const mongoose = require('mongoose');
const WebSocket = require('ws');
const { MongoMemoryServer } = require('mongodb-memory-server');
const { createAppUserWithToken } = require('./helpers/app_user');

let mongoServer;
let app;
let server;
let wss;
let url;
const open = [];

beforeAll(async () => {
  mongoServer = await MongoMemoryServer.create();
  process.env.MONGO_URI = mongoServer.getUri();
  app = require('../index');
  await new Promise((resolve) => {
    if (mongoose.connection.readyState === 1) return resolve();
    mongoose.connection.once('open', resolve);
  });
  await Promise.all([
    require('../messaging/models/conversation.model').init(),
    require('../messaging/models/message.model').init(),
  ]);
  server = http.createServer(app);
  wss = require('../messaging/socket').attachMessagingSocket(server);
  await new Promise((r) => server.listen(0, '127.0.0.1', r));
  url = `ws://127.0.0.1:${server.address().port}/ws/messaging`;
});

afterEach(async () => {
  while (open.length) open.pop().close();
  await new Promise((r) => setTimeout(r, 50));
});

afterAll(async () => {
  require('../messaging/hub').closeAll();
  wss.close();
  await new Promise((r) => server.close(r));
  await mongoose.disconnect();
  await mongoServer.stop();
});

let phoneSeq = 0;
const newUser = async () => {
  phoneSeq += 1;
  const phone = `+26377900${String(phoneSeq).padStart(4, '0')}`;
  const { appUser, token } = await createAppUserWithToken({ sipUsername: phone });
  return { id: String(appUser._id), phone, token, auth: { Authorization: `Bearer ${token}` } };
};

// A connected socket with a queue of received events and a waitFor helper.
const connect = (token) =>
  new Promise((resolve, reject) => {
    const ws = new WebSocket(url);
    open.push(ws);
    ws.events = [];
    ws.waiters = [];
    ws.on('message', (raw) => {
      const ev = JSON.parse(raw.toString());
      const i = ws.waiters.findIndex((w) => w.match(ev));
      if (i >= 0) ws.waiters.splice(i, 1)[0].resolve(ev);
      else ws.events.push(ev);
    });
    ws.waitFor = (match, ms = 3000) => {
      const i = ws.events.findIndex(match);
      if (i >= 0) return Promise.resolve(ws.events.splice(i, 1)[0]);
      return new Promise((res, rej) => {
        const timer = setTimeout(() => rej(new Error('timed out waiting for event')), ms);
        ws.waiters.push({ match, resolve: (ev) => { clearTimeout(timer); res(ev); } });
      });
    };
    ws.emitJson = (obj) => ws.send(JSON.stringify(obj));
    ws.on('error', reject);
    ws.on('open', async () => {
      if (!token) return resolve(ws);
      ws.emitJson({ type: 'auth', token });
      try {
        await ws.waitFor((e) => e.type === 'ready');
        resolve(ws);
      } catch (e) {
        reject(e);
      }
    });
  });

const closed = (ws) => new Promise((r) => ws.on('close', (code) => r(code)));

const openChat = async (a, b) =>
  (await request(app).post('/api/messaging/conversations/direct').set(a.auth).send({ phone: b.phone })).body.conversation;

test('a bad token closes the socket with 4401', async () => {
  const ws = await connect(null);
  const done = closed(ws);
  ws.emitJson({ type: 'auth', token: 'not-a-token' });
  expect(await done).toBe(4401);
});

test('any event before auth closes the socket', async () => {
  const ws = await connect(null);
  const done = closed(ws);
  ws.emitJson({ type: 'send', conversationId: 'x', clientId: 'abcdefgh', text: 'hi' });
  expect(await done).toBe(4401);
});

test('a sent message is acked to the sender and pushed live to the receiver', async () => {
  const a = await newUser();
  const b = await newUser();
  const conv = await openChat(a, b);
  const wa = await connect(a.token);
  const wb = await connect(b.token);

  wa.emitJson({ type: 'send', conversationId: conv.id, clientId: 'abcdefgh-1', text: 'live hello' });
  const ack = await wa.waitFor((e) => e.type === 'ack');
  expect(ack).toMatchObject({ clientId: 'abcdefgh-1', message: { seq: 1, text: 'live hello' } });
  const got = await wb.waitFor((e) => e.type === 'message');
  expect(got.message).toMatchObject({ seq: 1, senderId: a.id, text: 'live hello' });

  wb.emitJson({ type: 'receipt', conversationId: conv.id, kind: 'read', seq: 1 });
  const receipt = await wa.waitFor((e) => e.type === 'receipt' && e.userId === b.id);
  expect(receipt).toMatchObject({ readSeq: 1, deliveredSeq: 1 });
});

test('typing goes to the other member only, with a ttl', async () => {
  const a = await newUser();
  const b = await newUser();
  const conv = await openChat(a, b);
  const wa = await connect(a.token);
  const wb = await connect(b.token);
  wa.emitJson({ type: 'typing', conversationId: conv.id, typing: true });
  const ev = await wb.waitFor((e) => e.type === 'typing');
  expect(ev).toMatchObject({ conversationId: conv.id, userId: a.id, typing: true });
  expect(ev.ttlMs).toBeGreaterThan(0);
  await new Promise((r) => setTimeout(r, 100));
  expect(wa.events.find((e) => e.type === 'typing')).toBeUndefined();
});

test('an outsider socket gets nothing from a conversation and cannot write to it', async () => {
  const a = await newUser();
  const b = await newUser();
  const outsider = await newUser();
  const conv = await openChat(a, b);
  const wa = await connect(a.token);
  const wo = await connect(outsider.token);

  wo.emitJson({ type: 'send', ref: 'r1', conversationId: conv.id, clientId: 'outsider-1', text: 'intrude' });
  const err = await wo.waitFor((e) => e.type === 'error' && e.ref === 'r1');
  expect(err.code).toBe('NOT_FOUND');
  wo.emitJson({ type: 'typing', ref: 'r2', conversationId: conv.id, typing: true });
  expect((await wo.waitFor((e) => e.ref === 'r2')).code).toBe('NOT_FOUND');

  wa.emitJson({ type: 'send', conversationId: conv.id, clientId: 'abcdefgh-2', text: 'secret' });
  await wa.waitFor((e) => e.type === 'ack');
  await new Promise((r) => setTimeout(r, 100));
  expect(JSON.stringify(wo.events)).not.toContain('secret');
});

test('presence: contacts see online and then offline with lastSeenAt', async () => {
  const a = await newUser();
  const b = await newUser();
  await openChat(a, b);
  const wa = await connect(a.token);
  const wb = await connect(b.token);
  const online = await wa.waitFor((e) => e.type === 'presence' && e.userId === b.id);
  expect(online.online).toBe(true);
  wb.close();
  const offline = await wa.waitFor((e) => e.type === 'presence' && e.userId === b.id && !e.online);
  expect(offline.lastSeenAt).toBeTruthy();
});

test('flooding is rate limited', async () => {
  const a = await newUser();
  const wa = await connect(a.token);
  for (let i = 0; i < 70; i += 1) wa.emitJson({ type: 'ping', ref: `p${i}` });
  const err = await wa.waitFor((e) => e.type === 'error' && e.code === 'RATE_LIMITED');
  expect(err).toBeTruthy();
});

test('a photo can be sent over the socket (messageType, not the event type)', async () => {
  const fx = require('./helpers/media_fixtures');
  const a = await newUser();
  const b = await newUser();
  const conv = await openChat(a, b);
  const up = await request(app)
    .post(`/api/messaging/conversations/${conv.id}/attachments?kind=image`)
    .set(a.auth)
    .attach('file', fx.jpegWithGps(), 'p.jpg');
  expect(up.status).toBe(201);
  const wa = await connect(a.token);
  const wb = await connect(b.token);
  wa.emitJson({ type: 'send', conversationId: conv.id, clientId: 'photo-msg-1', messageType: 'image', attachmentId: up.body.attachment.id });
  const ack = await wa.waitFor((e) => e.type === 'ack');
  expect(ack.message).toMatchObject({ type: 'image', attachment: { id: up.body.attachment.id, kind: 'image' } });
  const got = await wb.waitFor((e) => e.type === 'message');
  expect(got.message.attachment.url).toMatch(/^\/api\/messaging\/files\//);
});

test('edits, reactions and deletes reach members live; "delete for me" only reaches the hider', async () => {
  const a = await newUser();
  const b = await newUser();
  const conv = await openChat(a, b);
  const wa = await connect(a.token);
  const wb = await connect(b.token);
  const API = `/api/messaging/conversations/${conv.id}`;
  const sent = (await request(app).post(`${API}/messages`).set(a.auth).send({ clientId: 'live-edit-0001', text: 'see you at 3' })).body.message;
  await wb.waitFor((e) => e.type === 'message');

  await request(app).patch(`${API}/messages/${sent.seq}`).set(a.auth).send({ text: 'see you at 4' });
  expect((await wb.waitFor((e) => e.type === 'update')).message).toMatchObject({ seq: sent.seq, text: 'see you at 4' });

  await request(app).put(`${API}/messages/${sent.seq}/reaction`).set(b.auth).send({ emoji: '👍' });
  expect((await wa.waitFor((e) => e.type === 'update' && e.message.reactions?.length)).message.reactions).toEqual([
    { userId: b.id, emoji: '👍' },
  ]);

  wa.events.length = 0;
  await request(app).delete(`${API}/messages/${sent.seq}`).set(b.auth);
  expect((await wb.waitFor((e) => e.type === 'update' && e.message.hidden)).message.seq).toBe(sent.seq);
  await new Promise((r) => setTimeout(r, 150));
  expect(wa.events.filter((e) => e.type === 'update')).toEqual([]);

  await request(app).patch(`${API}/settings`).set(b.auth).send({ archived: true });
  expect((await wb.waitFor((e) => e.type === 'conversation')).conversation).toMatchObject({ id: conv.id, archived: true });
  await new Promise((r) => setTimeout(r, 150));
  expect(wa.events.filter((e) => e.type === 'conversation')).toEqual([]);
});

test('group messages reach every member live; a removed member is told and gets nothing more', async () => {
  const a = await newUser();
  const b = await newUser();
  const c = await newUser();
  const wa = await connect(a.token);
  const wb = await connect(b.token);
  const wc = await connect(c.token);
  const g = (await request(app).post('/api/messaging/conversations/group').set(a.auth).send({ title: 'Team', phones: [b.phone, c.phone] })).body.conversation;
  for (const ws of [wb, wc]) {
    expect((await ws.waitFor((e) => e.type === 'conversation')).conversation).toMatchObject({ id: g.id, title: 'Team', myRole: 'member' });
  }
  wa.emitJson({ type: 'send', conversationId: g.id, clientId: 'group-live-0001', text: 'hello team' });
  for (const ws of [wb, wc]) {
    expect((await ws.waitFor((e) => e.type === 'message' && e.message.text === 'hello team')).message.senderId).toBe(a.id);
  }
  await request(app).delete(`/api/messaging/conversations/${g.id}/members/${c.id}`).set(a.auth);
  // c's phone gets the event line first, so it can show "… removed you".
  const line = await wc.waitFor((e) => e.type === 'message' && e.message.system?.action === 'removed');
  expect(line.message.system).toMatchObject({ actorId: a.id, targetIds: [c.id] });
  expect(await wc.waitFor((e) => e.type === 'removed')).toEqual({ type: 'removed', conversationId: g.id });
  wc.events.length = 0;
  wa.emitJson({ type: 'send', conversationId: g.id, clientId: 'group-live-0002', text: 'only for b' });
  await wb.waitFor((e) => e.type === 'message' && e.message.text === 'only for b');
  await new Promise((r) => setTimeout(r, 150));
  expect(wc.events.filter((e) => e.type === 'message')).toEqual([]);
  // c's typing in the group is refused too.
  wc.emitJson({ type: 'typing', conversationId: g.id, typing: true });
  expect((await wc.waitFor((e) => e.type === 'error')).code).toBe('NOT_FOUND');
});
