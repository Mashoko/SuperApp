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
let Conversation;
let Message;
const open = [];

beforeAll(async () => {
  mongoServer = await MongoMemoryServer.create();
  process.env.MONGO_URI = mongoServer.getUri();
  app = require('../index');
  Conversation = require('../messaging/models/conversation.model');
  Message = require('../messaging/models/message.model');
  await new Promise((resolve) => {
    if (mongoose.connection.readyState === 1) return resolve();
    mongoose.connection.once('open', resolve);
  });
  await Promise.all([Conversation.init(), Message.init()]);
  server = http.createServer(app);
  wss = require('../messaging/socket').attachMessagingSocket(server);
  await new Promise((r) => server.listen(0, '127.0.0.1', r));
  url = `ws://127.0.0.1:${server.address().port}/ws/messaging`;
});

afterEach(async () => {
  while (open.length) open.pop().close();
  await new Promise((r) => setTimeout(r, 50));
  await Promise.all([
    mongoose.connection.collection('appusers').deleteMany({}),
    Conversation.deleteMany({}),
    Message.deleteMany({}),
  ]);
});

afterAll(async () => {
  require('../messaging/hub').closeAll();
  wss.close();
  await new Promise((r) => server.close(r));
  await mongoose.disconnect();
  await mongoServer.stop();
});

let phoneSeq = 0;
const newUser = async (displayName) => {
  phoneSeq += 1;
  const phone = `+26377800${String(phoneSeq).padStart(4, '0')}`;
  const { appUser, token } = await createAppUserWithToken({ sipUsername: phone });
  if (displayName) await mongoose.connection.collection('appusers').updateOne({ _id: appUser._id }, { $set: { displayName } });
  return { id: String(appUser._id), phone, token, auth: { Authorization: `Bearer ${token}` } };
};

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
      ws.emitJson({ type: 'auth', token });
      try {
        await ws.waitFor((e) => e.type === 'ready');
        resolve(ws);
      } catch (e) {
        reject(e);
      }
    });
  });
const quiet = (ms = 150) => new Promise((r) => setTimeout(r, ms));

let cid = 0;
const clientId = () => `privacy-client-${Date.now()}-${(cid += 1)}`;
const API = '/api/messaging';
const openChat = async (a, b) =>
  (await request(app).post(`${API}/conversations/direct`).set(a.auth).send({ phone: b.phone })).body.conversation;
const send = (u, convId, text) => request(app).post(`${API}/conversations/${convId}/messages`).set(u.auth).send({ clientId: clientId(), text });
const sendOk = async (u, convId, text) => {
  const res = await send(u, convId, text);
  expect(res.status).toBe(201);
  return res.body.message;
};
const getConv = async (u, id) => (await request(app).get(`${API}/conversations/${id}`).set(u.auth)).body.conversation;
const page = async (u, convId) => (await request(app).get(`${API}/conversations/${convId}/messages`).set(u.auth)).body;
const setPrivacy = (u, body) => request(app).patch(`${API}/privacy`).set(u.auth).send(body);
const block = (u, target) => request(app).put(`${API}/blocked/${target.id}`).set(u.auth);
const unblock = (u, target) => request(app).delete(`${API}/blocked/${target.id}`).set(u.auth);
const receipt = (u, id, kind, seq) => request(app).post(`${API}/conversations/${id}/receipts`).set(u.auth).send({ kind, seq });
const group = (u, title, members) =>
  request(app).post(`${API}/conversations/group`).set(u.auth).send({ title, phones: members.map((m) => m.phone) });

describe('privacy settings', () => {
  test('need a signed-in user', async () => {
    expect((await request(app).get(`${API}/privacy`)).status).toBe(401);
    expect((await request(app).patch(`${API}/privacy`).send({ lastSeen: 'nobody' })).status).toBe(401);
    expect((await request(app).put(`${API}/blocked/6b23ceacc249143a66589384`)).status).toBe(401);
  });

  test('start at the defaults and only take known values', async () => {
    const a = await newUser();
    const res = await request(app).get(`${API}/privacy`).set(a.auth);
    expect(res.body).toEqual({ settings: { lastSeen: 'everyone', readReceipts: true, groupAdd: 'everyone' }, blocked: [] });
    expect((await setPrivacy(a, { lastSeen: 'friends' })).status).toBe(400);
    expect((await setPrivacy(a, { readReceipts: 'no' })).status).toBe(400);
    expect((await setPrivacy(a, { groupAdd: 'nobody' })).status).toBe(400);
    expect((await setPrivacy(a, {})).status).toBe(400);
    const ok = await setPrivacy(a, { lastSeen: 'chats', readReceipts: false, groupAdd: 'chats' });
    expect(ok.status).toBe(200);
    expect(ok.body.settings).toEqual({ lastSeen: 'chats', readReceipts: false, groupAdd: 'chats' });
  });

  test('"Nobody" hides online and last seen, and hides everyone else\'s from you too', async () => {
    const a = await newUser();
    const b = await newUser();
    const conv = await openChat(a, b);
    await connect(a.token);
    await connect(b.token);
    expect((await getConv(b, conv.id)).peer.online).toBe(true);

    await setPrivacy(a, { lastSeen: 'nobody' });
    const seenByB = (await getConv(b, conv.id)).peer;
    expect(seenByB).toMatchObject({ online: false, lastSeenAt: null });
    const seenByA = (await getConv(a, conv.id)).peer;
    expect(seenByA).toMatchObject({ online: false, lastSeenAt: null });
  });

  test('"People I chat with" shows status only to people you have sent a message to', async () => {
    const a = await newUser();
    const b = await newUser();
    const conv = await openChat(b, a);
    await connect(a.token);
    await setPrivacy(a, { lastSeen: 'chats' });
    await sendOk(b, conv.id, 'hello, are you there?');
    expect((await getConv(b, conv.id)).peer.online).toBe(false);
    await sendOk(a, conv.id, 'yes');
    expect((await getConv(b, conv.id)).peer.online).toBe(true);
  });

  test('presence events go only to people allowed to see them, and change live', async () => {
    const a = await newUser();
    const b = await newUser();
    await openChat(a, b);
    const wb = await connect(b.token);
    const wa1 = await connect(a.token);
    expect(await wb.waitFor((e) => e.type === 'presence' && e.userId === a.id)).toMatchObject({ online: true });

    await setPrivacy(a, { lastSeen: 'nobody' });
    expect(await wb.waitFor((e) => e.type === 'presence' && e.userId === a.id)).toEqual({
      type: 'presence',
      userId: a.id,
      online: false,
      lastSeenAt: null,
    });
    wa1.close();
    await quiet();
    await connect(a.token);
    await quiet();
    expect(wb.events.filter((e) => e.type === 'presence' && e.userId === a.id)).toEqual([]);
  });

  test('read receipts off: the other person sees delivered, never read; groups still show read', async () => {
    const a = await newUser();
    const b = await newUser();
    const conv = await openChat(a, b);
    const wa = await connect(a.token);
    await setPrivacy(b, { readReceipts: false });
    const m = await sendOk(a, conv.id, 'invoice attached');
    await receipt(b, conv.id, 'read', m.seq);
    const ev = await wa.waitFor((e) => e.type === 'receipt' && e.userId === b.id);
    expect(ev).toMatchObject({ deliveredSeq: m.seq, readSeq: 0 });
    expect(await getConv(a, conv.id)).toMatchObject({ peerDeliveredSeq: m.seq, peerReadSeq: 0 });
    // b's own unread count still clears.
    expect(await getConv(b, conv.id)).toMatchObject({ unread: 0, readSeq: m.seq });
    // Mutual: b does not see a's read receipts either.
    const back = await sendOk(b, conv.id, 'thanks');
    await receipt(a, conv.id, 'read', back.seq);
    expect((await getConv(b, conv.id)).peerReadSeq).toBe(0);

    const g = (await group(a, 'Team', [b])).body.conversation;
    const gm = await sendOk(a, g.id, 'group hello');
    await receipt(b, g.id, 'read', gm.seq);
    expect((await getConv(a, g.id)).peerReadSeq).toBe(gm.seq);
  });

  test('"Who can add me to groups: People I chat with" refuses others until you message them', async () => {
    const a = await newUser('Tendai');
    const b = await newUser();
    const c = await newUser('Chipo');
    await setPrivacy(c, { groupAdd: 'chats' });
    const refused = await group(a, 'Team', [b, c]);
    expect(refused.status).toBe(403);
    expect(refused.body).toEqual({ message: "Chipo can't be added. Message them first.", code: 'CANT_ADD' });
    expect(await Conversation.countDocuments({ type: 'group' })).toBe(0);

    // a messaging c is not enough; c has to have messaged a.
    const dm = await openChat(a, c);
    await sendOk(a, dm.id, 'hi Chipo');
    expect((await group(a, 'Team', [b, c])).status).toBe(403);
    await sendOk(c, dm.id, 'hi');
    const ok = await group(a, 'Team', [b, c]);
    expect(ok.status).toBe(201);
  });
});

describe('blocking', () => {
  test('block and unblock need a real other person', async () => {
    const a = await newUser();
    expect((await block(a, a)).status).toBe(400);
    expect((await block(a, { id: '6b23ceacc249143a66589384' })).status).toBe(404);
    expect((await request(app).put(`${API}/blocked/not-an-id`).set(a.auth)).status).toBe(404);
  });

  test('a blocked person\'s messages reach only their own devices, with one tick', async () => {
    const a = await newUser('Tendai');
    const b = await newUser('Rudo');
    const conv = await openChat(a, b);
    const before = await sendOk(a, conv.id, 'before the block');
    await receipt(b, conv.id, 'delivered', before.seq);
    const wa = await connect(a.token);
    const wb = await connect(b.token);

    const res = await block(b, a);
    expect(res.status).toBe(200);
    expect(res.body.blocked.map((u) => u.id)).toEqual([a.id]);
    expect((await getConv(b, conv.id)).blocked).toBe(true);
    expect((await getConv(a, conv.id)).blocked).toBe(false);

    const hidden = await sendOk(a, conv.id, 'are you ignoring me?');
    await wa.waitFor((e) => e.type === 'message' && e.message.seq === hidden.seq);
    await quiet();
    expect(wb.events.filter((e) => e.type === 'message')).toEqual([]);

    // b: nothing new, nothing unread, the chat did not move.
    const bConv = await getConv(b, conv.id);
    expect(bConv).toMatchObject({ unread: 0 });
    expect(bConv.lastMessage.seq).toBe(before.seq);
    const bPage = await page(b, conv.id);
    expect(bPage.messages.find((m) => m.seq === hidden.seq)).toEqual(expect.objectContaining({ hidden: true }));
    expect(JSON.stringify(bPage)).not.toContain('are you ignoring me?');

    // a: sees their own message last, and it never shows as delivered,
    // even if b's phone reports receipts past it.
    await receipt(b, conv.id, 'read', hidden.seq);
    const aConv = await getConv(a, conv.id);
    expect(aConv.lastMessage).toMatchObject({ seq: hidden.seq, preview: 'are you ignoring me?' });
    expect(aConv.peerDeliveredSeq).toBe(before.seq);
    expect(aConv.peerReadSeq).toBeLessThan(hidden.seq);
    expect(wa.events.filter((e) => e.type === 'receipt')).toEqual([]);

    // b cannot message a until they unblock.
    const refused = await send(b, conv.id, 'stop');
    expect(refused.status).toBe(403);
    expect(refused.body).toEqual({ message: 'Unblock Tendai to send a message.', code: 'BLOCKED' });

    // Neither can react to or edit messages in the chat.
    const r = await request(app).put(`${API}/conversations/${conv.id}/messages/${before.seq}/reaction`).set(a.auth).send({ emoji: '👍' });
    expect(r.status).toBe(403);

    // After unblocking, new messages flow again; the hidden one stays hidden.
    expect((await unblock(b, a)).body.blocked).toEqual([]);
    const after = await sendOk(a, conv.id, 'hello again');
    expect((await wb.waitFor((e) => e.type === 'message')).message.seq).toBe(after.seq);
    const again = await page(b, conv.id);
    expect(again.messages.find((m) => m.seq === hidden.seq).hidden).toBe(true);
    expect(await sendOk(b, conv.id, 'hi')).toBeTruthy();
  });

  test('blocking hides online status and typing both ways, live', async () => {
    const a = await newUser();
    const b = await newUser();
    const conv = await openChat(a, b);
    const wa = await connect(a.token);
    const wb = await connect(b.token);
    await wa.waitFor((e) => e.type === 'presence' && e.userId === b.id).catch(() => {});

    await block(b, a);
    expect(await wa.waitFor((e) => e.type === 'presence' && e.userId === b.id)).toMatchObject({ online: false, lastSeenAt: null });
    expect((await getConv(a, conv.id)).peer).toMatchObject({ online: false, lastSeenAt: null });
    expect((await getConv(b, conv.id)).peer).toMatchObject({ online: false, lastSeenAt: null });

    wa.emitJson({ type: 'typing', conversationId: conv.id, typing: true });
    await quiet();
    expect(wb.events.filter((e) => e.type === 'typing')).toEqual([]);

    await unblock(b, a);
    expect(await wa.waitFor((e) => e.type === 'presence' && e.userId === b.id && e.online)).toBeTruthy();
    wa.emitJson({ type: 'typing', conversationId: conv.id, typing: true });
    expect(await wb.waitFor((e) => e.type === 'typing')).toMatchObject({ userId: a.id, typing: true });
  });

  test('neither side of a block can add the other to a group; groups they share carry on', async () => {
    const a = await newUser('Tendai');
    const b = await newUser('Rudo');
    const c = await newUser();
    const g = (await group(c, 'Team', [a, b])).body.conversation;
    await block(b, a);
    expect((await group(a, 'New', [b])).status).toBe(403);
    expect((await group(b, 'New', [a])).status).toBe(403);
    const m = await sendOk(a, g.id, 'hello team');
    expect((await page(b, g.id)).messages.find((x) => x.seq === m.seq).text).toBe('hello team');
  });
});

test('the one-time backfill marks who has sent messages in chats from before the flag existed', async () => {
  const a = await newUser();
  const b = await newUser();
  const conv = await openChat(a, b);
  await sendOk(a, conv.id, 'old message');
  // As stored before this release: no flag.
  await Conversation.updateOne({ _id: conv.id }, { $unset: { 'members.$[].sent': 1 } });
  const { backfillSent } = require('../scripts/migrate-messaging-sent');
  expect(await backfillSent()).toBe(1);
  const stored = await Conversation.findById(conv.id).lean();
  expect(stored.members.map((m) => [String(m.userId), !!m.sent])).toEqual([[a.id, true], [b.id, false]]);
  expect(await backfillSent()).toBe(0);
});

