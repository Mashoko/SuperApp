const fs = require('fs');
const os = require('os');
const path = require('path');
const http = require('http');
const request = require('supertest');
const mongoose = require('mongoose');
const WebSocket = require('ws');
const { MongoMemoryServer } = require('mongodb-memory-server');
const { createAppUserWithToken } = require('./helpers/app_user');
const fx = require('./helpers/media_fixtures');

const STORAGE = fs.mkdtempSync(path.join(os.tmpdir(), 'story-storage-'));
process.env.MESSAGING_STORAGE_DIR = STORAGE;

let mongoServer;
let app;
let server;
let wss;
let stories;
let reports;
let storage;
let Story;
let StoryView;
let Report;
let AppUser;
let realFreeBytes;
const sockets = [];

beforeAll(async () => {
  mongoServer = await MongoMemoryServer.create();
  process.env.MONGO_URI = mongoServer.getUri();
  app = require('../index');
  stories = require('../messaging/stories');
  reports = require('../messaging/reports');
  storage = require('../messaging/storage');
  Story = require('../messaging/models/story.model');
  StoryView = require('../messaging/models/story_view.model');
  Report = require('../messaging/models/report.model');
  AppUser = require('../models/app_user.model');
  await new Promise((resolve) => {
    if (mongoose.connection.readyState === 1) return resolve();
    mongoose.connection.once('open', resolve);
  });
  await Promise.all([
    Story.init(),
    StoryView.init(),
    require('../messaging/models/conversation.model').init(),
    require('../messaging/models/message.model').init(),
  ]);
  server = http.createServer(app);
  wss = require('../messaging/socket').attachMessagingSocket(server);
  await new Promise((r) => server.listen(0, '127.0.0.1', r));
  realFreeBytes = stories.disk.freeBytes;
});

beforeEach(() => {
  // The result must not depend on how full the test machine is.
  stories.disk.freeBytes = async () => stories.disk.minFreeBytes * 2;
});

afterEach(async () => {
  while (sockets.length) sockets.pop().terminate();
  await Promise.all([Story.deleteMany({}), StoryView.deleteMany({}), Report.deleteMany({})]);
});

afterAll(async () => {
  require('../messaging/hub').closeAll();
  wss.close();
  await new Promise((r) => server.close(r));
  await mongoose.disconnect();
  await mongoServer.stop();
  fs.rmSync(STORAGE, { recursive: true, force: true });
});

const API = '/api/messaging';
let n = 0;
const next = () => (n += 1);
const clientId = () => `story-client-${next()}`;
const newUser = async () => {
  const phone = `+26377800${String(next()).padStart(4, '0')}`;
  const { appUser, token } = await createAppUserWithToken({ sipUsername: phone });
  return { id: String(appUser._id), phone, token, auth: { Authorization: `Bearer ${token}` } };
};
const openChat = async (a, b) =>
  (await request(app).post(`${API}/conversations/direct`).set(a.auth).send({ phone: b.phone })).body.conversation;
const say = async (u, convId, text = 'hi') => {
  const res = await request(app).post(`${API}/conversations/${convId}/messages`).set(u.auth).send({ clientId: clientId(), text });
  expect(res.status).toBe(201);
};
const befriend = async (a, b) => {
  const c = await openChat(a, b);
  await say(a, c.id);
  await say(b, c.id);
  return c;
};
const friends = async () => {
  const [a, b] = [await newUser(), await newUser()];
  const chat = await befriend(a, b);
  return { a, b, chat };
};
const post = (u, body = {}) => request(app).post(`${API}/stories`).set(u.auth).send({ clientId: clientId(), text: 'Open till 6', ...body });
const postOk = async (u, body) => {
  const res = await post(u, body);
  expect(res.status).toBe(201);
  return res.body.story;
};
const postMedia = (u, kind, buf, { id = clientId(), text } = {}) => {
  const r = request(app).post(`${API}/stories/media?kind=${kind}`).set(u.auth).field('clientId', id);
  if (text) r.field('text', text);
  return r.attach('file', buf, 'f');
};
const list = async (u) => {
  const res = await request(app).get(`${API}/stories`).set(u.auth);
  expect(res.status).toBe(200);
  return res.body;
};
const seenBy = async (u) => (await list(u)).people.flatMap((p) => p.stories.map((s) => s.id));
const view = (u, id) => request(app).put(`${API}/stories/${id}/view`).set(u.auth);
const viewers = async (u, id) => (await request(app).get(`${API}/stories/${id}/viewers`).set(u.auth)).body;
const audience = (u, mode, userIds) => request(app).put(`${API}/stories/settings`).set(u.auth).send({ mode, userIds });
const privacySet = (u, body) => request(app).patch(`${API}/privacy`).set(u.auth).send(body);
const block = (a, b) => request(app).put(`${API}/blocked/${b.id}`).set(a.auth);
const reply = (u, id, body) => request(app).post(`${API}/stories/${id}/reply`).set(u.auth).send({ clientId: clientId(), ...body });
const expire = (id) => Story.updateOne({ _id: id }, { $set: { expiresAt: new Date(Date.now() - 1000) } });
const filesIn = (dir) =>
  fs.existsSync(dir)
    ? fs.readdirSync(dir, { recursive: true, withFileTypes: true }).filter((d) => d.isFile())
    : [];
// Uploads wait in tmp until checked, and are cleared just after the response.
const tmpFiles = () => filesIn(path.join(STORAGE, 'tmp')).length;
const storedFiles = () => filesIn(STORAGE).map((d) => d.name).filter((name) => /^[a-f0-9]{32}$/.test(name));
const keyOf = async (id) => (await Story.findById(id).lean()).file.storageKey;
const connect = (u) =>
  new Promise((resolve, reject) => {
    const ws = new WebSocket(`ws://127.0.0.1:${server.address().port}/ws/messaging`);
    sockets.push(ws);
    ws.events = [];
    ws.on('error', reject);
    ws.on('open', () => ws.send(JSON.stringify({ type: 'auth', token: u.token })));
    ws.on('message', (raw) => {
      const e = JSON.parse(raw);
      ws.events.push(e.type);
      if (e.type === 'ready') resolve(ws);
    });
  });
const until = async (check) => {
  for (let i = 0; i < 100; i += 1) {
    if (check()) return true;
    await new Promise((r) => setTimeout(r, 20));
  }
  return false;
};

test('every story route needs a login', async () => {
  const id = 'a'.repeat(24);
  const calls = [
    ['get', '/stories'],
    ['post', '/stories'],
    ['post', '/stories/media?kind=image'],
    ['get', '/stories/settings'],
    ['put', '/stories/settings'],
    ['delete', `/stories/${id}`],
    ['put', `/stories/${id}/view`],
    ['get', `/stories/${id}/viewers`],
    ['post', `/stories/${id}/reply`],
    ['post', `/stories/${id}/report`],
  ];
  for (const [method, url] of calls) {
    expect([url, (await request(app)[method](API + url)).status]).toEqual([url, 401]);
  }
});

describe('posting', () => {
  test('a text story reaches someone the author chats with, for 24 hours', async () => {
    const { a, b } = await friends();
    const s = await postOk(a, { color: 'teal' });
    expect(new Date(s.expiresAt) - new Date(s.createdAt)).toBeGreaterThan(24 * 3600e3 - 5000);
    expect(new Date(s.expiresAt) - new Date(s.createdAt)).toBeLessThan(24 * 3600e3 + 5000);
    const got = await list(b);
    expect(got.own).toEqual([]);
    expect(got.people).toHaveLength(1);
    expect(got.people[0].user).toEqual({ id: a.id, phone: a.phone, displayName: null });
    expect(got.people[0].stories[0]).toMatchObject({ id: s.id, type: 'text', text: 'Open till 6', color: 'teal', viewed: false });
    // What only the author may know is not sent to others.
    expect(got.people[0].stories[0]).not.toHaveProperty('viewCount');
    expect(got.people[0].stories[0]).not.toHaveProperty('audience');
    expect((await list(a)).own[0]).toMatchObject({ id: s.id, viewCount: 0, audience: 'chats' });
  });

  test('bad input is refused', async () => {
    const a = await newUser();
    expect((await post(a, { text: '   ' })).status).toBe(400);
    expect((await post(a, { text: 'x'.repeat(701) })).body.code).toBe('TOO_LONG');
    expect((await post(a, { text: { $ne: 1 } })).status).toBe(400);
    expect((await post(a, { color: 'gradient' })).status).toBe(400);
    expect((await post(a, { clientId: 'x' })).status).toBe(400);
    expect((await postMedia(a, 'file', fx.pdf())).status).toBe(400);
    expect(await Story.countDocuments()).toBe(0);
  });

  test('a retried post returns the same story, also for files', async () => {
    const a = await newUser();
    const id = clientId();
    const first = await post(a, { clientId: id });
    const again = await post(a, { clientId: id });
    expect([first.status, again.status]).toEqual([201, 200]);
    expect(again.body.story.id).toBe(first.body.story.id);

    const before = storedFiles().length;
    const fileId = clientId();
    const one = await postMedia(a, 'image', fx.jpegWithGps(), { id: fileId });
    const two = await postMedia(a, 'image', fx.jpegWithGps(), { id: fileId });
    expect([one.status, two.status]).toEqual([201, 200]);
    expect(storedFiles().length).toBe(before + 1);
  });

  test('the same photo sent twice at the same moment is stored once, with one file', async () => {
    const a = await newUser();
    const before = storedFiles().length;
    const id = clientId();
    const both = await Promise.all([1, 2].map(() => postMedia(a, 'image', fx.jpegWithGps(), { id })));
    expect(both.map((r) => r.status).sort()).toEqual([200, 201]);
    expect(both[0].body.story.id).toBe(both[1].body.story.id);
    expect(storedFiles().length).toBe(before + 1);
    expect(storedFiles()).toContain(await keyOf(both[0].body.story.id));
  });

  test('at most 10 at a time, even when posted together; deleting one makes room', async () => {
    const a = await newUser();
    for (let i = 0; i < 8; i += 1) await postOk(a);
    const burst = await Promise.all([1, 2, 3, 4, 5].map(() => post(a)));
    expect(burst.filter((r) => r.status === 201).length).toBeLessThanOrEqual(2);
    expect(await Story.countDocuments({ authorId: a.id })).toBeLessThanOrEqual(10);
    while ((await Story.countDocuments({ authorId: a.id })) < 10) await postOk(a);
    const over = await post(a);
    expect([over.status, over.body.code]).toEqual([409, 'STORY_LIMIT']);
    const { own } = await list(a);
    expect((await request(app).delete(`${API}/stories/${own[0].id}`).set(a.auth)).status).toBe(204);
    await postOk(a);
  });

  test('a suspended person cannot post, and their live stories are hidden until it is lifted', async () => {
    const { a, b } = await friends();
    const s = await postOk(a);
    await AppUser.updateOne({ _id: a.id }, { $set: { messagingSuspendedUntil: new Date(Date.now() + 3600e3) } });
    expect((await post(a)).body.code).toBe('SUSPENDED');
    expect((await postMedia(a, 'image', fx.jpegWithGps())).body.code).toBe('SUSPENDED');
    expect(await seenBy(b)).toEqual([]);
    expect((await view(b, s.id)).status).toBe(404);
    await AppUser.updateOne({ _id: a.id }, { $unset: { messagingSuspendedUntil: 1 } });
    expect(await seenBy(b)).toEqual([s.id]);
  });
});

describe('photos and videos', () => {
  test('a photo loses its GPS data and opens only through a signed link', async () => {
    const { a, b } = await friends();
    const res = await postMedia(a, 'image', fx.jpegWithGps(), { text: 'New stock' });
    expect(res.status).toBe(201);
    const s = (await list(b)).people[0].stories[0];
    expect(s).toMatchObject({ type: 'image', text: 'New stock', file: { mime: 'image/jpeg' } });
    expect(JSON.stringify(s)).not.toContain(await keyOf(s.id));
    const file = await request(app).get(s.file.url).buffer(true);
    expect(file.status).toBe(200);
    expect(file.headers['content-type']).toBe('image/jpeg');
    expect(file.body.toString('latin1')).not.toContain('GPS-SECRET');

    expect((await request(app).get(`${API}/story-files/${s.id}`)).status).toBe(403);
    expect((await request(app).get(s.file.url.replace(/sig=./, 'sig=_'))).status).toBe(403);
    // A story link's signature does not open a chat file, or the reverse.
    expect((await request(app).get(s.file.url.replace('story-files', 'files'))).status).toBe(403);
    expect((await request(app).get(storage.signedPath(s.id).url.replace('/files/', '/story-files/'))).status).toBe(403);
  });

  test('videos: 30 seconds and 20 MB at most, and the length must be readable', async () => {
    const a = await newUser();
    expect((await postMedia(a, 'video', fx.mp4WithLocation({ durationMs: 30400 }))).status).toBe(201);
    expect((await postMedia(a, 'video', fx.mp4WithLocation({ durationMs: 32000 }))).body.code).toBe('TOO_LONG');
    expect((await postMedia(a, 'video', fx.mp4WithLocation({ durationMs: 0 }))).body.code).toBe('BAD_VIDEO');
    const big = Buffer.concat([fx.mp4WithLocation(), Buffer.alloc(20 * 1024 * 1024)]);
    expect((await postMedia(a, 'video', big)).status).toBe(413);
    expect((await postMedia(a, 'video', fx.exe())).status).toBe(415);
  });

  test('a refused upload leaves no file behind', async () => {
    const a = await newUser();
    const before = storedFiles().length;
    await postMedia(a, 'video', fx.mp4WithLocation({ durationMs: 32000 }));
    await postMedia(a, 'image', fx.exe());
    await postMedia(a, 'image', fx.jpegWithGps(), { text: 'x'.repeat(701) });
    expect(await until(() => tmpFiles() === 0)).toBe(true);
    expect(storedFiles().length).toBe(before);
  });

  test('when the disk is nearly full only text stories are accepted', async () => {
    const a = await newUser();
    stories.disk.freeBytes = async () => stories.disk.minFreeBytes - 1;
    const res = await postMedia(a, 'image', fx.jpegWithGps());
    expect([res.status, res.body.code]).toEqual([507, 'STORAGE_LOW']);
    await postOk(a);
    expect(await realFreeBytes()).toBeGreaterThan(0);
  });
});

describe('who can see a story', () => {
  test('not strangers, not people who never wrote back, not people who share only a group', async () => {
    const [a, stranger, quiet, grouped] = [await newUser(), await newUser(), await newUser(), await newUser()];
    const c = await openChat(a, quiet);
    await say(a, c.id);
    const g = await request(app).post(`${API}/conversations/group`).set(a.auth).send({ title: 'Team', phones: [grouped.phone] });
    expect(g.status).toBe(201);
    const s = await postOk(a);
    for (const u of [stranger, quiet, grouped]) {
      expect(await seenBy(u)).toEqual([]);
      expect((await view(u, s.id)).status).toBe(404);
      expect((await reply(u, s.id, { text: 'hey' })).status).toBe(404);
      expect((await request(app).post(`${API}/stories/${s.id}/report`).set(u.auth).send({ reason: 'spam' })).status).toBe(404);
    }
    await say(quiet, c.id);
    expect(await seenBy(quiet)).toEqual([s.id]);
  });

  test('"except" and "only" apply to stories posted after the change', async () => {
    const a = await newUser();
    const [b, c] = [await newUser(), await newUser()];
    await befriend(a, b);
    await befriend(a, c);
    const all = await postOk(a);
    expect((await audience(a, 'except', [b.id])).status).toBe(200);
    const notB = await postOk(a);
    await audience(a, 'only', [b.id]);
    const onlyB = await postOk(a);
    expect(await seenBy(b)).toEqual([all.id, onlyB.id]);
    expect(await seenBy(c)).toEqual([all.id, notB.id]);
    expect((await view(b, notB.id)).status).toBe(404);
    expect((await view(c, onlyB.id)).status).toBe(404);
    // Each list is remembered when switching.
    const s = (await audience(a, 'chats')).body;
    expect(s).toMatchObject({ mode: 'chats', except: [b.id], only: [b.id] });
    expect(s.people.map((p) => p.id).sort()).toEqual([b.id, c.id].sort());
  });

  test('audience settings refuse bad input', async () => {
    const a = await newUser();
    expect((await audience(a, 'everyone')).status).toBe(400);
    expect((await audience(a, 'only', [])).body.code).toBe('NO_ONE');
    expect((await audience(a, 'only', ['nope'])).status).toBe(400);
    expect((await audience(a, 'only', 'x')).status).toBe(400);
    expect((await audience(a, 'only', [{ $gt: '' }])).status).toBe(400);
  });

  test.each(['author', 'viewer'])('a block by the %s hides stories both ways, also ones already posted', async (who) => {
    const { a, b } = await friends();
    const mine = await postOk(a);
    const theirs = await postOk(b);
    expect(await seenBy(b)).toEqual([mine.id]);
    await view(b, mine.id);
    await (who === 'author' ? block(a, b) : block(b, a));
    expect(await seenBy(a)).toEqual([]);
    expect(await seenBy(b)).toEqual([]);
    expect((await view(b, mine.id)).status).toBe(404);
    expect((await reply(a, theirs.id, { text: 'x' })).status).toBe(404);
    expect((await viewers(a, mine.id)).viewers).toEqual([]);
    expect((await list(a)).own[0].viewCount).toBe(0);
  });
});

describe('views', () => {
  test('the author sees each viewer once; viewers cannot see the list', async () => {
    const { a, b } = await friends();
    const s = await postOk(a);
    await Promise.all([view(b, s.id), view(b, s.id)]);
    await view(b, s.id);
    await view(a, s.id);
    expect((await viewers(a, s.id)).viewers.map((v) => v.user.id)).toEqual([b.id]);
    expect((await list(a)).own[0].viewCount).toBe(1);
    expect((await list(b)).people[0].stories[0].viewed).toBe(true);
    expect((await request(app).get(`${API}/stories/${s.id}/viewers`).set(b.auth)).status).toBe(404);
  });

  test('a viewer with read receipts off stays unknown, even after turning them on', async () => {
    const { a, b } = await friends();
    const s = await postOk(a);
    await privacySet(b, { readReceipts: false });
    await view(b, s.id);
    expect((await list(b)).people[0].stories[0].viewed).toBe(true);
    expect((await viewers(a, s.id)).viewers).toEqual([]);
    await privacySet(b, { readReceipts: true });
    await view(b, s.id);
    expect((await viewers(a, s.id)).viewers).toEqual([]);
    expect((await list(a)).own[0].viewCount).toBe(0);
  });

  test('an author with read receipts off cannot see who viewed', async () => {
    const { a, b } = await friends();
    const s = await postOk(a);
    await view(b, s.id);
    await privacySet(a, { readReceipts: false });
    expect(await viewers(a, s.id)).toEqual({ readReceipts: false, viewers: [] });
    expect((await list(a)).own[0].viewCount).toBe(0);
  });

  test('people with something unseen come first', async () => {
    const me = await newUser();
    const [b, c] = [await newUser(), await newUser()];
    await befriend(me, b);
    await befriend(me, c);
    await postOk(b);
    const fromC = await postOk(c);
    expect((await list(me)).people.map((p) => p.user.id)).toEqual([c.id, b.id]);
    await view(me, fromC.id);
    expect((await list(me)).people.map((p) => p.user.id)).toEqual([b.id, c.id]);
  });
});

describe('replies and reactions', () => {
  test('arrive as messages in the chat and keep nothing of the story', async () => {
    const { a, b, chat } = await friends();
    const s = await postOk(a, { text: 'SECRET-STORY' });
    const r = await reply(b, s.id, { text: 'Nice' });
    expect(r.status).toBe(201);
    expect(r.body.message).toMatchObject({ conversationId: chat.id, type: 'text', text: 'Nice', story: { id: s.id, type: 'text', reaction: false } });
    const e = await reply(b, s.id, { emoji: '\u2764\ufe0f' });
    expect(e.body.message.story.reaction).toBe(true);
    const got = (await request(app).get(`${API}/conversations/${chat.id}/messages`).set(a.auth)).body.messages;
    expect(got.slice(-2).map((m) => m.story?.reaction)).toEqual([false, true]);
    expect(JSON.stringify(got)).not.toContain('SECRET-STORY');
    const conv = (await request(app).get(`${API}/conversations/${chat.id}`).set(a.auth)).body.conversation;
    expect(conv.lastMessage.preview).toBe('Reacted \u2764\ufe0f to a story');
    expect(conv.unread).toBeGreaterThan(0);
    // A reaction cannot be edited into something else.
    const edit = await request(app).patch(`${API}/conversations/${chat.id}/messages/${e.body.message.seq}`).set(b.auth).send({ text: 'no' });
    expect(edit.status).toBe(400);
  });

  test('bad replies are refused, and a client cannot fake the story field', async () => {
    const { a, b, chat } = await friends();
    const s = await postOk(a);
    expect((await reply(a, s.id, { text: 'me' })).body.code).toBe('SELF');
    expect((await reply(b, s.id, { text: ' ' })).status).toBe(400);
    expect((await reply(b, s.id, { emoji: 'hello' })).status).toBe(400);
    expect((await reply(b, s.id, { emoji: '' })).status).toBe(400);
    const fake = await request(app)
      .post(`${API}/conversations/${chat.id}/messages`)
      .set(b.auth)
      .send({ clientId: clientId(), text: 'x', story: { id: s.id, type: 'text', reaction: true } });
    expect(fake.body.message.story).toBeNull();
    const id = clientId();
    expect((await reply(b, s.id, { clientId: id, text: 'once' })).status).toBe(201);
    expect((await reply(b, s.id, { clientId: id, text: 'once' })).status).toBe(200);
  });
});

describe('the end of a story', () => {
  test('only the author can delete it; its file, views and link go at once', async () => {
    const { a, b } = await friends();
    const s = (await postMedia(a, 'image', fx.jpegWithGps())).body.story;
    const key = await keyOf(s.id);
    await view(b, s.id);
    expect((await request(app).delete(`${API}/stories/${s.id}`).set(b.auth)).status).toBe(404);
    expect(storedFiles()).toContain(key);
    expect((await request(app).delete(`${API}/stories/${s.id}`).set(a.auth)).status).toBe(204);
    expect(storedFiles()).not.toContain(key);
    expect(await StoryView.countDocuments({ storyId: s.id })).toBe(0);
    expect((await request(app).get(s.file.url)).status).toBe(404);
    expect(await seenBy(b)).toEqual([]);
  });

  test('an expired story is gone for everyone before clean-up, then erased', async () => {
    const { a, b } = await friends();
    const s = (await postMedia(a, 'image', fx.jpegWithGps())).body.story;
    const live = await postOk(a);
    const key = await keyOf(s.id);
    await view(b, s.id);
    await expire(s.id);
    expect((await list(a)).own.map((x) => x.id)).toEqual([live.id]);
    expect(await seenBy(b)).toEqual([live.id]);
    expect((await request(app).get(s.file.url)).status).toBe(404);
    expect((await reply(b, s.id, { text: 'late' })).status).toBe(404);
    expect(storedFiles()).toContain(key);
    expect(await stories.purgeExpiredStories()).toBe(1);
    expect(storedFiles()).not.toContain(key);
    expect(await Story.exists({ _id: s.id })).toBeNull();
    expect(await StoryView.countDocuments({ storyId: s.id })).toBe(0);
    expect(await Story.exists({ _id: live.id })).not.toBeNull();
  });
});

describe('reports', () => {
  const report = (u, id, body = {}) => request(app).post(`${API}/stories/${id}/report`).set(u.auth).send({ reason: 'scam', ...body });

  test('staff get a copy of that story only, and its file outlives the story', async () => {
    const { a, b } = await friends();
    await postOk(a, { text: 'OTHER-STORY' });
    const s = (await postMedia(a, 'image', fx.jpegWithGps(), { text: 'Send money here' })).body.story;
    const key = await keyOf(s.id);
    const first = await report(b, s.id, { note: 'Fake shop' });
    expect(first.status).toBe(201);
    expect((await report(b, s.id)).body.report.id).toBe(first.body.report.id);
    await request(app).delete(`${API}/stories/${s.id}`).set(a.auth);

    const { report: r } = await reports.getReport(first.body.report.id);
    expect(r).toMatchObject({ kind: 'story', reason: 'scam', note: 'Fake shop', reported: { id: a.id }, reporter: { id: b.id } });
    expect(r.evidence).toHaveLength(1);
    expect(r.evidence[0]).toMatchObject({ type: 'image', text: 'Send money here', attachment: { kind: 'image', mime: 'image/jpeg' } });
    expect(JSON.stringify(r)).not.toContain('OTHER-STORY');
    expect(JSON.stringify(r)).not.toContain(key);
    expect(fs.existsSync((await reports.evidenceFile(r.id, 0)).path)).toBe(true);

    // Erased with the closed report after the retention period.
    await reports.dismissReport(r.id, 'mod');
    await reports.purgeClosedReports(Date.now() + 181 * 24 * 3600e3);
    expect(storedFiles()).not.toContain(key);
  });

  test('report and block; own and badly formed reports are refused', async () => {
    const { a, b } = await friends();
    const s = await postOk(a);
    expect((await report(a, s.id)).body.code).toBe('SELF');
    expect((await report(b, s.id, { reason: 'dislike' })).status).toBe(400);
    expect((await report(b, s.id, { note: 'x'.repeat(501) })).status).toBe(400);
    expect((await report(b, s.id, { block: true })).status).toBe(201);
    expect(await seenBy(b)).toEqual([]);
    // The ordinary report route does not accept stories.
    const other = await request(app).post(`${API}/reports`).set(b.auth).send({ kind: 'story', reason: 'spam' });
    expect(other.status).toBe(400);
  });
});

test('open apps are told when stories change, but only people who can see them', async () => {
  const a = await newUser();
  const [b, c] = [await newUser(), await newUser()];
  await befriend(a, b);
  await befriend(a, c);
  await audience(a, 'except', [c.id]);
  const [wsA, wsB, wsC] = [await connect(a), await connect(b), await connect(c)];
  const s = await postOk(a);
  const count = (ws) => ws.events.filter((t) => t === 'stories').length;
  expect(await until(() => count(wsB) === 1 && count(wsA) === 1)).toBe(true);
  await request(app).delete(`${API}/stories/${s.id}`).set(a.auth);
  expect(await until(() => count(wsB) === 2)).toBe(true);
  await block(b, a);
  expect(await until(() => count(wsA) === 3 && count(wsB) === 3)).toBe(true);
  expect(count(wsC)).toBe(0);
});
