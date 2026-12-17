const request = require('supertest');
const mongoose = require('mongoose');
const { MongoMemoryServer } = require('mongodb-memory-server');
const { createAppUserWithToken } = require('./helpers/app_user');

let mongoServer;
let app;
let Conversation;
let Message;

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
});

afterEach(async () => {
  await Promise.all([
    mongoose.connection.collection('appusers').deleteMany({}),
    Conversation.deleteMany({}),
    Message.deleteMany({}),
  ]);
});

afterAll(async () => {
  await mongoose.disconnect();
  await mongoServer.stop();
});

let phoneSeq = 0;
const newUser = async () => {
  phoneSeq += 1;
  const phone = `+26377800${String(phoneSeq).padStart(4, '0')}`;
  const { appUser, token } = await createAppUserWithToken({ sipUsername: phone });
  return { id: String(appUser._id), phone, auth: { Authorization: `Bearer ${token}` } };
};
let cid = 0;
const clientId = () => `client-id-${Date.now()}-${(cid += 1)}`;

const openChat = async (a, b) => {
  const res = await request(app).post('/api/messaging/conversations/direct').set(a.auth).send({ phone: b.phone });
  expect(res.status).toBe(200);
  return res.body.conversation;
};
const send = (u, convId, body) =>
  request(app).post(`/api/messaging/conversations/${convId}/messages`).set(u.auth).send(body);

describe('authentication', () => {
  test('every route refuses a request without a token', async () => {
    const res = await request(app).get('/api/messaging/conversations');
    expect(res.status).toBe(401);
  });

  test('a staff (admin-audience) token is refused', async () => {
    const jwt = require('jsonwebtoken');
    const staff = jwt.sign({ id: new mongoose.Types.ObjectId(), aud: 'admin' }, process.env.JWT_SECRET);
    const res = await request(app).get('/api/messaging/conversations').set({ Authorization: `Bearer ${staff}` });
    expect(res.status).toBe(401);
  });
});

describe('direct conversations', () => {
  test('opening twice, from either side, returns the same conversation', async () => {
    const a = await newUser();
    const b = await newUser();
    const first = await openChat(a, b);
    const again = await openChat(a, b);
    const fromB = await openChat(b, a);
    expect(again.id).toBe(first.id);
    expect(fromB.id).toBe(first.id);
    expect(first.peer).toMatchObject({ id: b.id, phone: b.phone });
    expect(await Conversation.countDocuments()).toBe(1);
  });

  test('accepts the number without + or with spaces', async () => {
    const a = await newUser();
    const b = await newUser();
    const spaced = b.phone.slice(1).replace(/(\d{3})/, '$1 ');
    const res = await request(app).post('/api/messaging/conversations/direct').set(a.auth).send({ phone: spaced });
    expect(res.status).toBe(200);
    expect(res.body.conversation.peer.id).toBe(b.id);
  });

  test('unknown number is 404, own number is 400', async () => {
    const a = await newUser();
    const unknown = await request(app).post('/api/messaging/conversations/direct').set(a.auth).send({ phone: '+263779999999' });
    expect(unknown.status).toBe(404);
    const self = await request(app).post('/api/messaging/conversations/direct').set(a.auth).send({ phone: a.phone });
    expect(self.status).toBe(400);
  });
});

describe('sending and reading messages', () => {
  test('messages get increasing seqs and both members can page them', async () => {
    const a = await newUser();
    const b = await newUser();
    const conv = await openChat(a, b);
    for (let i = 1; i <= 3; i += 1) {
      const res = await send(i % 2 ? a : b, conv.id, { clientId: clientId(), text: `msg ${i}` });
      expect(res.status).toBe(201);
      expect(res.body.message.seq).toBe(i);
    }
    const page = await request(app).get(`/api/messaging/conversations/${conv.id}/messages?limit=2`).set(b.auth);
    expect(page.status).toBe(200);
    expect(page.body.messages.map((m) => m.seq)).toEqual([2, 3]);
    expect(page.body.hasMore).toBe(true);
    const older = await request(app).get(`/api/messaging/conversations/${conv.id}/messages?before=2`).set(b.auth);
    expect(older.body.messages.map((m) => m.text)).toEqual(['msg 1']);
    const sync = await request(app).get(`/api/messaging/conversations/${conv.id}/messages?after=1`).set(a.auth);
    expect(sync.body.messages.map((m) => m.seq)).toEqual([2, 3]);
  });

  test('a retried send with the same clientId does not create a duplicate', async () => {
    const a = await newUser();
    const b = await newUser();
    const conv = await openChat(a, b);
    const id = clientId();
    const first = await send(a, conv.id, { clientId: id, text: 'hello' });
    const retry = await send(a, conv.id, { clientId: id, text: 'hello' });
    expect(first.status).toBe(201);
    expect(retry.status).toBe(200);
    expect(retry.body.message.id).toBe(first.body.message.id);
    expect(await Message.countDocuments()).toBe(1);
  });

  test('concurrent sends all succeed with distinct seqs', async () => {
    const a = await newUser();
    const b = await newUser();
    const conv = await openChat(a, b);
    const results = await Promise.all(
      Array.from({ length: 10 }, (_, i) => send(i % 2 ? a : b, conv.id, { clientId: clientId(), text: `m${i}` }))
    );
    const seqs = results.map((r) => r.body.message.seq).sort((x, y) => x - y);
    expect(seqs).toEqual([1, 2, 3, 4, 5, 6, 7, 8, 9, 10]);
  });

  test('rejects empty, oversized and badly identified messages', async () => {
    const a = await newUser();
    const b = await newUser();
    const conv = await openChat(a, b);
    expect((await send(a, conv.id, { clientId: clientId(), text: '   ' })).status).toBe(400);
    expect((await send(a, conv.id, { clientId: clientId(), text: 'x'.repeat(4097) })).status).toBe(400);
    expect((await send(a, conv.id, { clientId: 'short', text: 'hi' })).status).toBe(400);
    expect((await send(a, conv.id, { clientId: clientId(), text: 'hi', replyToSeq: 5 })).status).toBe(400);
    expect((await send(a, conv.id, { clientId: clientId(), text: { $gt: '' } })).status).toBe(400);
  });

  test('conversation list shows last message and unread count for the receiver only', async () => {
    const a = await newUser();
    const b = await newUser();
    const conv = await openChat(a, b);
    await send(a, conv.id, { clientId: clientId(), text: 'one' });
    await send(a, conv.id, { clientId: clientId(), text: 'two' });
    const listB = await request(app).get('/api/messaging/conversations').set(b.auth);
    expect(listB.body.conversations[0]).toMatchObject({ id: conv.id, unread: 2, lastMessage: { preview: 'two' } });
    const listA = await request(app).get('/api/messaging/conversations').set(a.auth);
    expect(listA.body.conversations[0].unread).toBe(0);
  });

  test('read receipts never move backwards and clamp to the last seq', async () => {
    const a = await newUser();
    const b = await newUser();
    const conv = await openChat(a, b);
    await send(a, conv.id, { clientId: clientId(), text: 'one' });
    await send(a, conv.id, { clientId: clientId(), text: 'two' });
    const url = `/api/messaging/conversations/${conv.id}/receipts`;
    const read = await request(app).post(url).set(b.auth).send({ kind: 'read', seq: 99 });
    expect(read.body).toMatchObject({ readSeq: 2, deliveredSeq: 2 });
    const back = await request(app).post(url).set(b.auth).send({ kind: 'read', seq: 1 });
    expect(back.body.readSeq).toBe(2);
    const listA = await request(app).get('/api/messaging/conversations').set(a.auth);
    expect(listA.body.conversations[0]).toMatchObject({ peerReadSeq: 2, peerDeliveredSeq: 2 });
  });
});

describe('access control', () => {
  test('a non-member cannot read, send to, mark or see a conversation', async () => {
    const a = await newUser();
    const b = await newUser();
    const outsider = await newUser();
    const conv = await openChat(a, b);
    await send(a, conv.id, { clientId: clientId(), text: 'private' });

    const reads = [
      request(app).get(`/api/messaging/conversations/${conv.id}`).set(outsider.auth),
      request(app).get(`/api/messaging/conversations/${conv.id}/messages`).set(outsider.auth),
      send(outsider, conv.id, { clientId: clientId(), text: 'intrude' }),
      request(app).post(`/api/messaging/conversations/${conv.id}/receipts`).set(outsider.auth).send({ kind: 'read', seq: 1 }),
    ];
    for (const res of await Promise.all(reads)) {
      expect(res.status).toBe(404);
      expect(JSON.stringify(res.body)).not.toContain('private');
    }
    const list = await request(app).get('/api/messaging/conversations').set(outsider.auth);
    expect(list.body.conversations).toEqual([]);
    expect(await Message.countDocuments()).toBe(1);
  });

  test('a clientId cannot be replayed into another conversation', async () => {
    const a = await newUser();
    const b = await newUser();
    const c = await newUser();
    const ab = await openChat(a, b);
    const ac = await openChat(a, c);
    const id = clientId();
    await send(a, ab.id, { clientId: id, text: 'for b' });
    const res = await send(a, ac.id, { clientId: id, text: 'for c' });
    expect(res.status).toBe(409);
    expect(JSON.stringify(res.body)).not.toContain('for b');
  });

  test('malformed ids are a plain 404', async () => {
    const a = await newUser();
    for (const bad of ['nope', '{"$ne":null}', '0'.repeat(24)]) {
      const res = await request(app).get(`/api/messaging/conversations/${encodeURIComponent(bad)}/messages`).set(a.auth);
      expect(res.status).toBe(404);
    }
  });
});

describe('contact matching', () => {
  test('returns only registered numbers, never the caller, with public fields only', async () => {
    const a = await newUser();
    const b = await newUser();
    const res = await request(app)
      .post('/api/messaging/contacts/match')
      .set(a.auth)
      .send({ phones: [b.phone, a.phone, '+263770000001', 42, b.phone.slice(1)] });
    expect(res.status).toBe(200);
    expect(res.body.users).toHaveLength(1);
    expect(Object.keys(res.body.users[0]).sort()).toEqual(['displayName', 'id', 'lastSeenAt', 'online', 'phone']);
    expect(res.body.users[0].id).toBe(b.id);
  });

  test('refuses more than 500 numbers', async () => {
    const a = await newUser();
    const phones = Array.from({ length: 501 }, (_, i) => `+26377${String(i).padStart(7, '0')}`);
    const res = await request(app).post('/api/messaging/contacts/match').set(a.auth).send({ phones });
    expect(res.status).toBe(400);
  });
});
