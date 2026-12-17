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
  const phone = `+26377600${String(phoneSeq).padStart(4, '0')}`;
  const { appUser, token } = await createAppUserWithToken({ sipUsername: phone });
  return { id: String(appUser._id), phone, auth: { Authorization: `Bearer ${token}` } };
};
let cid = 0;
const clientId = () => `action-client-${Date.now()}-${(cid += 1)}`;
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

describe('editing', () => {
  test('the sender edits within 15 minutes; others see it through the change feed and the preview', async () => {
    const a = await newUser();
    const b = await newUser();
    const conv = await openChat(a, b);
    await sendText(a, conv.id, 'first');
    const m = await sendText(a, conv.id, 'meet at 3');
    const before = await page(b, conv.id);

    const res = await edit(a, conv.id, m.seq, 'meet at 4');
    expect(res.status).toBe(200);
    expect(res.body.message).toMatchObject({ seq: m.seq, text: 'meet at 4' });
    expect(res.body.message.editedAt).toBeTruthy();

    const feed = await changes(b, conv.id, before.rev);
    expect(feed.messages.map((x) => [x.seq, x.text])).toEqual([[m.seq, 'meet at 4']]);
    expect(feed.rev).toBeGreaterThan(before.rev);
    expect((await changes(b, conv.id, feed.rev)).messages).toEqual([]);

    const list = (await request(app).get(`${API}/conversations`).set(b.auth)).body.conversations;
    expect(list[0].lastMessage.preview).toBe('meet at 4');
  });

  test('others cannot edit; old, emptied and deleted messages cannot be edited', async () => {
    const a = await newUser();
    const b = await newUser();
    const conv = await openChat(a, b);
    const m = await sendText(a, conv.id, 'hello');
    expect((await edit(b, conv.id, m.seq, 'hacked')).status).toBe(403);
    expect((await edit(a, conv.id, m.seq, '   ')).status).toBe(400);
    expect((await edit(a, conv.id, m.seq, 42)).status).toBe(400);
    expect((await edit(a, conv.id, 99, 'x')).status).toBe(404);
    await age(m, 16 * 60 * 1000);
    expect((await edit(a, conv.id, m.seq, 'late')).status).toBe(403);
    const n = await sendText(a, conv.id, 'oops');
    expect((await del(a, conv.id, n.seq, true)).status).toBe(200);
    expect((await edit(a, conv.id, n.seq, 'back')).status).toBe(400);
    expect((await Message.findById(m.id)).text).toBe('hello');
  });

  test('a photo caption can be edited and removed', async () => {
    const a = await newUser();
    const b = await newUser();
    const conv = await openChat(a, b);
    const p = await sendPhoto(a, conv.id, 'sunset');
    const res = await edit(a, conv.id, p.seq, '');
    expect(res.status).toBe(200);
    expect(res.body.message.text).toBeNull();
    expect(res.body.message.attachment.id).toBe(p.attachment.id);
  });
});

describe('deleting', () => {
  test('delete for everyone erases text and file, leaves a tombstone, and updates the preview', async () => {
    const a = await newUser();
    const b = await newUser();
    const conv = await openChat(a, b);
    const p = await sendPhoto(a, conv.id, 'private');
    const file = await storedPath(p.attachment.id);
    expect(fs.existsSync(file)).toBe(true);

    expect((await del(b, conv.id, p.seq, true)).status).toBe(403);
    const res = await del(a, conv.id, p.seq, true);
    expect(res.status).toBe(200);
    expect(res.body.message).toMatchObject({ seq: p.seq, deleted: true, text: null, attachment: null });

    expect(fs.existsSync(file)).toBe(false);
    expect(await Attachment.findById(p.attachment.id)).toBeNull();
    expect((await request(app).get(`${API}/attachments/${p.attachment.id}/url`).set(b.auth)).status).toBe(404);
    expect((await request(app).get(p.attachment.url)).status).toBe(404);

    const seen = (await page(b, conv.id)).messages.find((x) => x.seq === p.seq);
    expect(seen).toMatchObject({ deleted: true, text: null, attachment: null });
    const list = (await request(app).get(`${API}/conversations`).set(b.auth)).body.conversations;
    expect(list[0].lastMessage.preview).toBe('This message was deleted');
    expect((await react(b, conv.id, p.seq, '👍')).status).toBe(400);
    // Deleting again is harmless.
    expect((await del(a, conv.id, p.seq, true)).status).toBe(200);
  });

  test('delete for everyone is limited to 48 hours', async () => {
    const a = await newUser();
    const b = await newUser();
    const conv = await openChat(a, b);
    const m = await sendText(a, conv.id, 'old news');
    await age(m, 49 * 60 * 60 * 1000);
    expect((await del(a, conv.id, m.seq, true)).status).toBe(403);
    expect((await Message.findById(m.id)).text).toBe('old news');
  });

  test('delete for me hides the message from that member only, everywhere', async () => {
    const a = await newUser();
    const b = await newUser();
    const conv = await openChat(a, b);
    const m = await sendText(b, conv.id, 'secret plan');
    const res = await del(a, conv.id, m.seq, false);
    expect(res.status).toBe(200);
    expect(res.body.message).toEqual({ id: m.id, conversationId: conv.id, seq: m.seq, rev: expect.any(Number), hidden: true });

    expect((await page(a, conv.id)).messages).toEqual([expect.objectContaining({ seq: m.seq, hidden: true })]);
    expect((await page(a, conv.id)).messages[0].text).toBeUndefined();
    expect((await page(b, conv.id)).messages[0]).toMatchObject({ seq: m.seq, text: 'secret plan' });
    expect((await request(app).get(`${API}/search?q=secret`).set(a.auth)).body.messages).toEqual([]);
    expect((await request(app).get(`${API}/search?q=secret`).set(b.auth)).body.messages).toHaveLength(1);
    // Hidden means gone for that member: no reacting, editing or forwarding it.
    expect((await react(a, conv.id, m.seq, '👍')).status).toBe(404);
  });
});

describe('reactions', () => {
  test('one reaction per member: set, replace, remove', async () => {
    const a = await newUser();
    const b = await newUser();
    const conv = await openChat(a, b);
    const m = await sendText(a, conv.id, 'good news');
    expect((await react(b, conv.id, m.seq, '👍')).body.message.reactions).toEqual([{ userId: b.id, emoji: '👍' }]);
    await react(a, conv.id, m.seq, '❤️');
    const replaced = (await react(b, conv.id, m.seq, '😂')).body.message.reactions;
    expect(replaced).toHaveLength(2);
    expect(replaced).toEqual(expect.arrayContaining([{ userId: a.id, emoji: '❤️' }, { userId: b.id, emoji: '😂' }]));
    const cleared = (await react(b, conv.id, m.seq, null)).body.message.reactions;
    expect(cleared).toEqual([{ userId: a.id, emoji: '❤️' }]);
  });

  test('only a single emoji is accepted', async () => {
    const a = await newUser();
    const b = await newUser();
    const conv = await openChat(a, b);
    const m = await sendText(a, conv.id, 'x');
    for (const bad of ['a', 'ok', '👍👍', ' 👍', '<script>', 5, 'x'.repeat(40)]) {
      expect((await react(b, conv.id, m.seq, bad)).status).toBe(400);
    }
    for (const good of ['👍🏽', '🇿🇼', '👨‍👩‍👧', '1️⃣']) {
      expect((await react(b, conv.id, m.seq, good)).status).toBe(200);
    }
  });
});

describe('forwarding', () => {
  test('a photo is forwarded without a new upload; each chat keeps its own access', async () => {
    const a = await newUser();
    const b = await newUser();
    const c = await newUser();
    const ab = await openChat(a, b);
    const ac = await openChat(a, c);
    const p = await sendPhoto(b, ab.id, 'look');

    const res = await forward(a, ab.id, p.seq, [{ conversationId: ac.id, clientId: clientId() }]);
    expect(res.status).toBe(200);
    const [fwd] = res.body.messages;
    expect(fwd).toMatchObject({ conversationId: ac.id, senderId: a.id, type: 'image', text: 'look', forwarded: true });
    expect(fwd.attachment.id).not.toBe(p.attachment.id);
    const shared = await storedPath(p.attachment.id);
    expect(await storedPath(fwd.attachment.id)).toBe(shared);

    // c can fetch the forwarded copy but not the original.
    expect((await request(app).get(`${API}/attachments/${fwd.attachment.id}/url`).set(c.auth)).status).toBe(200);
    expect((await request(app).get(`${API}/attachments/${p.attachment.id}/url`).set(c.auth)).status).toBe(404);

    // The original's sender deletes it: the forwarded copy still works.
    await del(b, ab.id, p.seq, true);
    expect(fs.existsSync(shared)).toBe(true);
    expect((await request(app).get(fwd.attachment.url)).status).toBe(200);
    // Once the last copy goes, so do the bytes.
    await del(a, ac.id, fwd.seq, true);
    expect(fs.existsSync(shared)).toBe(false);
  });

  test('a retry with the same clientIds sends nothing new', async () => {
    const a = await newUser();
    const b = await newUser();
    const c = await newUser();
    const ab = await openChat(a, b);
    const ac = await openChat(a, c);
    const p = await sendPhoto(a, ab.id);
    const targets = [{ conversationId: ac.id, clientId: clientId() }];
    const first = (await forward(a, ab.id, p.seq, targets)).body.messages[0];
    const again = (await forward(a, ab.id, p.seq, targets)).body.messages[0];
    expect(again.id).toBe(first.id);
    expect(await Message.countDocuments({ conversationId: ac.id })).toBe(1);
    expect(await Attachment.countDocuments({ conversationId: ac.id })).toBe(1);
  });

  test('a chat the sender is not in, too many targets, or duplicates send nothing', async () => {
    const a = await newUser();
    const b = await newUser();
    const c = await newUser();
    const d = await newUser();
    const ab = await openChat(a, b);
    const ac = await openChat(a, c);
    const cd = await openChat(c, d);
    const m = await sendText(a, ab.id, 'hi');
    const t = (id) => ({ conversationId: id, clientId: clientId() });
    expect((await forward(a, ab.id, m.seq, [t(ac.id), t(cd.id)])).status).toBe(404);
    expect(await Message.countDocuments({ conversationId: { $in: [ac.id, cd.id] } })).toBe(0);
    expect((await forward(a, ab.id, m.seq, Array.from({ length: 6 }, () => t(ac.id)))).status).toBe(400);
    expect((await forward(a, ab.id, m.seq, [t(ac.id), t(ac.id)])).status).toBe(400);
    expect((await forward(a, ab.id, m.seq, [])).status).toBe(400);
    // Someone outside the source chat cannot forward from it.
    expect((await forward(d, ab.id, m.seq, [t(cd.id)])).status).toBe(404);
  });
});

describe('chat settings', () => {
  test('pin up to three chats, mute and archive, per member only', async () => {
    const a = await newUser();
    const peers = [await newUser(), await newUser(), await newUser(), await newUser()];
    const convs = [];
    for (const p of peers) convs.push(await openChat(a, p));
    for (const c of convs.slice(0, 3)) expect((await settings(a, c.id, { pinned: true })).body.conversation.pinnedAt).toBeTruthy();
    const fourth = await settings(a, convs[3].id, { pinned: true });
    expect(fourth.status).toBe(400);
    expect(fourth.body.code).toBe('PIN_LIMIT');
    // Pinning one that is already pinned is fine; unpinning frees a slot.
    expect((await settings(a, convs[0].id, { pinned: true })).status).toBe(200);
    await settings(a, convs[0].id, { pinned: false });
    expect((await settings(a, convs[3].id, { pinned: true })).status).toBe(200);

    const muted = (await settings(a, convs[1].id, { mutedUntil: 'always', archived: true })).body.conversation;
    expect(new Date(muted.mutedUntil).getUTCFullYear()).toBe(9999);
    expect(muted.archived).toBe(true);
    const later = new Date(Date.now() + 8 * 3600 * 1000).toISOString();
    expect((await settings(a, convs[1].id, { mutedUntil: later })).body.conversation.mutedUntil).toBe(later);
    expect((await settings(a, convs[1].id, { mutedUntil: null })).body.conversation.mutedUntil).toBeNull();

    // The other member's view is untouched.
    const theirs = (await request(app).get(`${API}/conversations/${convs[1].id}`).set(peers[1].auth)).body.conversation;
    expect(theirs).toMatchObject({ archived: false, pinnedAt: null, mutedUntil: null });
  });

  test('bad values and other people\'s chats are refused', async () => {
    const a = await newUser();
    const b = await newUser();
    const c = await newUser();
    const conv = await openChat(a, b);
    expect((await settings(a, conv.id, { pinned: 'yes' })).status).toBe(400);
    expect((await settings(a, conv.id, { mutedUntil: '2001-01-01T00:00:00Z' })).status).toBe(400);
    expect((await settings(a, conv.id, { mutedUntil: 'soon' })).status).toBe(400);
    expect((await settings(a, conv.id, { archived: 1 })).status).toBe(400);
    expect((await settings(c, conv.id, { archived: true })).status).toBe(404);
  });
});

describe('search', () => {
  test('finds text in the caller\'s chats only, treats the query literally', async () => {
    const a = await newUser();
    const b = await newUser();
    const c = await newUser();
    const d = await newUser();
    const ab = await openChat(a, b);
    const cd = await openChat(c, d);
    await sendText(a, ab.id, 'Invoice for December is ready');
    await sendText(b, ab.id, 'thanks (paid)');
    await sendText(c, cd.id, 'my invoice is private');
    const gone = await sendText(a, ab.id, 'old invoice');
    await del(a, ab.id, gone.seq, true);

    const found = (await request(app).get(`${API}/search?q=invoice`).set(a.auth)).body.messages;
    expect(found.map((m) => m.text)).toEqual(['Invoice for December is ready']);
    expect((await request(app).get(`${API}/search?q=(paid)`).set(b.auth)).body.messages).toHaveLength(1);
    expect((await request(app).get(`${API}/search?q=.*`).set(a.auth)).body.messages).toEqual([]);
    expect((await request(app).get(`${API}/search?q=a`).set(a.auth)).status).toBe(400);
    expect((await request(app).get(`${API}/search`).set(a.auth)).status).toBe(400);
  });
});

describe('change feed', () => {
  test('only members can read it, and it pages by rev', async () => {
    const a = await newUser();
    const b = await newUser();
    const c = await newUser();
    const conv = await openChat(a, b);
    const msgs = [];
    for (let i = 0; i < 4; i += 1) msgs.push(await sendText(a, conv.id, `m${i}`));
    const { rev } = await page(b, conv.id);
    for (const m of msgs) await react(b, conv.id, m.seq, '👍');
    const first = (await request(app).get(`${API}/conversations/${conv.id}/changes?since=${rev}&limit=3`).set(a.auth)).body;
    expect(first.messages).toHaveLength(3);
    expect(first.hasMore).toBe(true);
    const rest = await changes(a, conv.id, first.rev);
    expect(rest.messages.map((m) => m.seq)).toEqual([msgs[3].seq]);
    expect(rest.hasMore).toBe(false);
    expect((await request(app).get(`${API}/conversations/${conv.id}/changes?since=0`).set(c.auth)).status).toBe(404);
  });
});
