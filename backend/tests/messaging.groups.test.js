const fs = require('fs');
const request = require('supertest');
const mongoose = require('mongoose');
const { MongoMemoryServer } = require('mongodb-memory-server');
const { createAppUserWithToken } = require('./helpers/app_user');
const fx = require('./helpers/media_fixtures');

let mongoServer;
let app;
let Conversation;
let Message;
let Attachment;
let storage;

beforeAll(async () => {
  mongoServer = await MongoMemoryServer.create();
  process.env.MONGO_URI = mongoServer.getUri();
  app = require('../index');
  Conversation = require('../messaging/models/conversation.model');
  Message = require('../messaging/models/message.model');
  Attachment = require('../messaging/models/attachment.model');
  storage = require('../messaging/storage');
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
    Attachment.deleteMany({}),
  ]);
});

afterAll(async () => {
  await mongoose.disconnect();
  await mongoServer.stop();
});

let phoneSeq = 0;
const newUser = async () => {
  phoneSeq += 1;
  const phone = `+26377500${String(phoneSeq).padStart(4, '0')}`;
  const { appUser, token } = await createAppUserWithToken({ sipUsername: phone });
  return { id: String(appUser._id), phone, auth: { Authorization: `Bearer ${token}` } };
};
let cid = 0;
const clientId = () => `group-client-${Date.now()}-${(cid += 1)}`;
const API = '/api/messaging';
const openChat = async (a, b) =>
  (await request(app).post(`${API}/conversations/direct`).set(a.auth).send({ phone: b.phone })).body.conversation;
const sendText = async (u, convId, text) => {
  const res = await request(app).post(`${API}/conversations/${convId}/messages`).set(u.auth).send({ clientId: clientId(), text });
  expect(res.status).toBe(201);
  return res.body.message;
};
const sendPhoto = async (u, convId, caption = '') => {
  const up = await request(app)
    .post(`${API}/conversations/${convId}/attachments?kind=image`)
    .set(u.auth)
    .attach('file', fx.jpegWithGps(), 'p.jpg');
  expect(up.status).toBe(201);
  const res = await request(app)
    .post(`${API}/conversations/${convId}/messages`)
    .set(u.auth)
    .send({ clientId: clientId(), type: 'image', attachmentId: up.body.attachment.id, text: caption });
  expect(res.status).toBe(201);
  return res.body.message;
};
const page = async (u, convId) => (await request(app).get(`${API}/conversations/${convId}/messages`).set(u.auth)).body;
const changes = async (u, convId, since) =>
  (await request(app).get(`${API}/conversations/${convId}/changes?since=${since}`).set(u.auth)).body;
const age = (msg, ms) =>
  Message.collection.updateOne({ _id: new mongoose.Types.ObjectId(msg.id) }, { $set: { createdAt: new Date(Date.now() - ms) } });
const edit = (u, convId, seq, text) => request(app).patch(`${API}/conversations/${convId}/messages/${seq}`).set(u.auth).send({ text });
const del = (u, convId, seq, everyone) =>
  request(app).delete(`${API}/conversations/${convId}/messages/${seq}${everyone ? '?for=everyone' : ''}`).set(u.auth);
const react = (u, convId, seq, emoji) =>
  request(app).put(`${API}/conversations/${convId}/messages/${seq}/reaction`).set(u.auth).send({ emoji });
const forward = (u, convId, seq, targets) =>
  request(app).post(`${API}/conversations/${convId}/messages/${seq}/forward`).set(u.auth).send({ targets });
const settings = (u, convId, body) => request(app).patch(`${API}/conversations/${convId}/settings`).set(u.auth).send(body);
const storedPath = async (attachmentId) => storage.pathFor((await Attachment.findById(attachmentId)).storageKey);

const group = (u, title, members) =>
  request(app).post(`${API}/conversations/group`).set(u.auth).send({ title, phones: members.map((m) => m.phone) });
const getConv = async (u, id) => request(app).get(`${API}/conversations/${id}`).set(u.auth);
const add = (u, id, members) => request(app).post(`${API}/conversations/${id}/members`).set(u.auth).send({ phones: members.map((m) => m.phone) });
const remove = (u, id, target) => request(app).delete(`${API}/conversations/${id}/members/${target.id}`).set(u.auth);
const role = (u, id, target, r) => request(app).patch(`${API}/conversations/${id}/members/${target.id}`).set(u.auth).send({ role: r });
const receipt = (u, id, kind, seq) => request(app).post(`${API}/conversations/${id}/receipts`).set(u.auth).send({ kind, seq });

describe('creating groups', () => {
  test('the creator is admin, everyone sees the group and its first event', async () => {
    const a = await newUser();
    const b = await newUser();
    const c = await newUser();
    const res = await group(a, '  Team   Harare ', [b, c]);
    expect(res.status).toBe(201);
    const g = res.body.conversation;
    expect(g).toMatchObject({ type: 'group', title: 'Team Harare', myRole: 'admin', peer: null, lastSeq: 1 });
    expect(g.members.map((m) => [m.id, m.role])).toEqual([[a.id, 'admin'], [b.id, 'member'], [c.id, 'member']]);
    expect(g.lastMessage.preview).toBe(`${a.phone} created the group "Team Harare"`);

    const seen = (await getConv(b, g.id)).body.conversation;
    expect(seen).toMatchObject({ title: 'Team Harare', myRole: 'member', unread: 1 });
    const first = (await page(b, g.id)).messages[0];
    expect(first).toMatchObject({ seq: 1, type: 'system', senderId: a.id, system: { action: 'created', actorId: a.id, title: 'Team Harare' } });
  });

  test('bad names, unknown numbers and empty member lists create nothing', async () => {
    const a = await newUser();
    const b = await newUser();
    expect((await group(a, '   ', [b])).status).toBe(400);
    expect((await group(a, 'x'.repeat(65), [b])).status).toBe(400);
    expect((await group(a, 'Team', [])).status).toBe(400);
    expect((await group(a, 'Team', [a])).status).toBe(400);
    const unknown = await group(a, 'Team', [b, { phone: '+263771234567' }]);
    expect(unknown.status).toBe(404);
    expect(unknown.body.code).toBe('USER_NOT_FOUND');
    expect(await Conversation.countDocuments({ type: 'group' })).toBe(0);
  });
});

describe('group messages and receipts', () => {
  test('ticks count a message delivered or read only when every other member has it', async () => {
    const a = await newUser();
    const b = await newUser();
    const c = await newUser();
    const g = (await group(a, 'Team', [b, c])).body.conversation;
    const m = await sendText(a, g.id, 'hello team');
    for (const u of [b, c]) expect((await page(u, g.id)).messages.map((x) => x.text)).toContain('hello team');

    await receipt(b, g.id, 'read', m.seq);
    let mine = (await getConv(a, g.id)).body.conversation;
    expect(mine.peerReadSeq).toBeLessThan(m.seq);
    expect(mine.members.find((x) => x.id === b.id).readSeq).toBe(m.seq);
    await receipt(c, g.id, 'delivered', m.seq);
    mine = (await getConv(a, g.id)).body.conversation;
    expect(mine.peerDeliveredSeq).toBe(m.seq);
    expect(mine.peerReadSeq).toBeLessThan(m.seq);
    await receipt(c, g.id, 'read', m.seq);
    expect((await getConv(a, g.id)).body.conversation.peerReadSeq).toBe(m.seq);
  });

  test('group events cannot be edited, deleted, reacted to or forwarded', async () => {
    const a = await newUser();
    const b = await newUser();
    const g = (await group(a, 'Team', [b])).body.conversation;
    const ab = await openChat(a, b);
    expect((await edit(a, g.id, 1, 'x')).status).toBe(400);
    expect((await del(a, g.id, 1, true)).status).toBe(400);
    expect((await react(b, g.id, 1, '👍')).status).toBe(400);
    expect((await forward(a, g.id, 1, [{ conversationId: ab.id, clientId: clientId() }])).status).toBe(400);
    // Clients cannot send system messages themselves.
    const fake = await request(app).post(`${API}/conversations/${g.id}/messages`).set(b.auth).send({ clientId: clientId(), type: 'system', text: 'x' });
    expect(fake.status).toBe(400);
  });
});

describe('membership', () => {
  test('a member added later sees nothing from before they joined', async () => {
    const a = await newUser();
    const b = await newUser();
    const late = await newUser();
    const g = (await group(a, 'Team', [b])).body.conversation;
    const secret = await sendText(b, g.id, 'salary figures before you joined');
    const photo = await sendPhoto(a, g.id, 'old photo');
    await react(a, g.id, secret.seq, '👍');

    expect((await add(b, g.id, [late])).status).toBe(403);
    const added = await add(a, g.id, [late]);
    expect(added.status).toBe(200);
    expect(added.body.conversation.members.map((m) => m.id)).toContain(late.id);
    const hello = await sendText(b, g.id, 'welcome');

    const theirs = (await page(late, g.id)).messages;
    expect(theirs.map((m) => m.type === 'system' ? m.system.action : m.text)).toEqual(['added', 'welcome']);
    expect((await request(app).get(`${API}/conversations/${g.id}/messages?after=0`).set(late.auth)).body.messages).toHaveLength(2);
    expect((await changes(late, g.id, 0)).messages.map((m) => m.seq)).toEqual(expect.not.arrayContaining([secret.seq, photo.seq]));
    expect((await request(app).get(`${API}/search?q=salary`).set(late.auth)).body.messages).toEqual([]);
    expect((await request(app).get(`${API}/attachments/${photo.attachment.id}/url`).set(late.auth)).status).toBe(404);
    expect((await react(late, g.id, secret.seq, '👍')).status).toBe(404);
    expect((await react(late, g.id, hello.seq, '👍')).status).toBe(200);
    const conv = (await getConv(late, g.id)).body.conversation;
    expect(conv.unread).toBe(2);
    // Adding someone already in the group is refused.
    expect((await add(a, g.id, [late])).status).toBe(400);
  });

  test('a removed member loses all access; a member who leaves too', async () => {
    const a = await newUser();
    const b = await newUser();
    const c = await newUser();
    const g = (await group(a, 'Team', [b, c])).body.conversation;
    expect((await remove(b, g.id, c)).status).toBe(403);
    const res = await remove(a, g.id, c);
    expect(res.status).toBe(200);
    expect(res.body.conversation.members.map((m) => m.id)).toEqual([a.id, b.id]);
    expect(res.body.conversation.lastMessage.preview).toBe(`${a.phone} removed ${c.phone}`);
    // The event itself too, so each phone can say "You removed …".
    expect(res.body.conversation.lastMessage.system).toEqual({
      action: 'removed',
      actorId: a.id,
      targetIds: [c.id],
      title: null,
    });
    await sendText(a, g.id, 'after c left');
    expect((await getConv(c, g.id)).status).toBe(404);
    expect((await page(c, g.id)).messages).toBeUndefined();
    expect((await request(app).get(`${API}/conversations/${g.id}/messages`).set(c.auth)).status).toBe(404);
    expect((await request(app).post(`${API}/conversations/${g.id}/messages`).set(c.auth).send({ clientId: clientId(), text: 'hi' })).status).toBe(404);
    expect((await request(app).get(`${API}/conversations`).set(c.auth)).body.conversations).toEqual([]);

    expect((await remove(b, g.id, b)).status).toBe(200);
    expect((await getConv(b, g.id)).status).toBe(404);
    const left = (await page(a, g.id)).messages.filter((m) => m.type === 'system').map((m) => m.system.action);
    expect(left).toEqual(['created', 'removed', 'left']);
  });

  test('when the last admin leaves, the longest-standing member becomes admin', async () => {
    const a = await newUser();
    const b = await newUser();
    const c = await newUser();
    const g = (await group(a, 'Team', [b, c])).body.conversation;
    await remove(a, g.id, a);
    const now = (await getConv(b, g.id)).body.conversation;
    expect(now.myRole).toBe('admin');
    expect(now.members.find((m) => m.id === c.id).role).toBe('member');
  });

  test('admins promote and demote; a group keeps at least one admin', async () => {
    const a = await newUser();
    const b = await newUser();
    const c = await newUser();
    const g = (await group(a, 'Team', [b, c])).body.conversation;
    expect((await role(b, g.id, c, 'admin')).status).toBe(403);
    expect((await role(a, g.id, a, 'member')).body.code).toBe('LAST_ADMIN');
    expect((await role(a, g.id, b, 'boss')).status).toBe(400);
    const promoted = await role(a, g.id, b, 'admin');
    expect(promoted.body.conversation.members.find((m) => m.id === b.id).role).toBe('admin');
    expect(promoted.body.conversation.lastMessage.preview).toBe(`${a.phone} made ${b.phone} an admin`);
    // Now b, as admin, can demote a.
    expect((await role(b, g.id, a, 'member')).status).toBe(200);
    expect((await getConv(a, g.id)).body.conversation.myRole).toBe('member');
    expect((await add(a, g.id, [await newUser()])).status).toBe(403);
  });

  test('admins rename the group; others cannot; direct chats are not groups', async () => {
    const a = await newUser();
    const b = await newUser();
    const g = (await group(a, 'Team', [b])).body.conversation;
    const rename = (u, id, title) => request(app).patch(`${API}/conversations/${id}/group`).set(u.auth).send({ title });
    expect((await rename(b, g.id, 'Mine now')).status).toBe(403);
    const res = await rename(a, g.id, 'Harare office');
    expect(res.body.conversation.title).toBe('Harare office');
    expect((await getConv(b, g.id)).body.conversation.lastMessage.preview).toBe(`${a.phone} renamed the group to "Harare office"`);
    const ab = await openChat(a, b);
    expect((await rename(a, ab.id, 'x')).body.code).toBe('NOT_GROUP');
    expect((await add(a, ab.id, [await newUser()])).body.code).toBe('NOT_GROUP');
  });

  test('outsiders cannot change a group', async () => {
    const a = await newUser();
    const b = await newUser();
    const x = await newUser();
    const g = (await group(a, 'Team', [b])).body.conversation;
    expect((await add(x, g.id, [x])).status).toBe(404);
    expect((await remove(x, g.id, b)).status).toBe(404);
    expect((await role(x, g.id, x, 'admin')).status).toBe(404);
    expect((await request(app).patch(`${API}/conversations/${g.id}/group`).set(x.auth).send({ title: 'mine' })).status).toBe(404);
  });
});
