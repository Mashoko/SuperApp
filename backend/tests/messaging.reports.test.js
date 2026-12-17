const fs = require('fs');
const request = require('supertest');
const mongoose = require('mongoose');
const { MongoMemoryServer } = require('mongodb-memory-server');
const { createAppUserWithToken } = require('./helpers/app_user');
const { createStaff } = require('./helpers/staff');
const fx = require('./helpers/media_fixtures');

let mongoServer;
let app;
let Conversation;
let Message;
let Attachment;
let Report;
let AuditLog;
let storage;
let reports;

beforeAll(async () => {
  mongoServer = await MongoMemoryServer.create();
  process.env.MONGO_URI = mongoServer.getUri();
  app = require('../index');
  Conversation = require('../messaging/models/conversation.model');
  Message = require('../messaging/models/message.model');
  Attachment = require('../messaging/models/attachment.model');
  Report = require('../messaging/models/report.model');
  AuditLog = require('../audit/audit_log.model');
  storage = require('../messaging/storage');
  reports = require('../messaging/reports');
  await new Promise((resolve) => {
    if (mongoose.connection.readyState === 1) return resolve();
    mongoose.connection.once('open', resolve);
  });
  await Promise.all([Conversation.init(), Message.init()]);
});

afterEach(async () => {
  await Promise.all([
    mongoose.connection.collection('appusers').deleteMany({}),
    mongoose.connection.collection('users').deleteMany({}),
    Conversation.deleteMany({}),
    Message.deleteMany({}),
    Attachment.deleteMany({}),
    Report.deleteMany({}),
    AuditLog.collection.deleteMany({}),
  ]);
});

afterAll(async () => {
  await mongoose.disconnect();
  await mongoServer.stop();
});

let phoneSeq = 0;
const newUser = async (displayName) => {
  phoneSeq += 1;
  const phone = `+26377700${String(phoneSeq).padStart(4, '0')}`;
  const { appUser, token } = await createAppUserWithToken({ sipUsername: phone });
  if (displayName) await mongoose.connection.collection('appusers').updateOne({ _id: appUser._id }, { $set: { displayName } });
  return { id: String(appUser._id), phone, auth: { Authorization: `Bearer ${token}` } };
};
const moderator = async (roles = ['messages_moderator']) => {
  const { token } = await createStaff(roles);
  return { Authorization: `Bearer ${token}` };
};

let cid = 0;
const clientId = () => `report-client-${Date.now()}-${(cid += 1)}`;
const API = '/api/messaging';
const ADMIN = '/api/admin/messaging';
const openChat = async (a, b) =>
  (await request(app).post(`${API}/conversations/direct`).set(a.auth).send({ phone: b.phone })).body.conversation;
const send = (u, convId, text) => request(app).post(`${API}/conversations/${convId}/messages`).set(u.auth).send({ clientId: clientId(), text });
const sendOk = async (u, convId, text) => {
  const res = await send(u, convId, text);
  expect(res.status).toBe(201);
  return res.body.message;
};
const sendPhoto = async (u, convId) => {
  const up = await request(app).post(`${API}/conversations/${convId}/attachments?kind=image`).set(u.auth).attach('file', fx.jpegWithGps(), 'p.jpg');
  expect(up.status).toBe(201);
  const res = await request(app)
    .post(`${API}/conversations/${convId}/messages`)
    .set(u.auth)
    .send({ clientId: clientId(), type: 'image', attachmentId: up.body.attachment.id });
  expect(res.status).toBe(201);
  return res.body.message;
};
const report = (u, body) => request(app).post(`${API}/reports`).set(u.auth).send(body);
const group = (u, title, members) =>
  request(app).post(`${API}/conversations/group`).set(u.auth).send({ title, phones: members.map((m) => m.phone) });

describe('reporting from the app', () => {
  test('needs a signed-in user and valid details', async () => {
    const a = await newUser();
    const b = await newUser();
    const conv = await openChat(a, b);
    const m = await sendOk(b, conv.id, 'buy cheap followers');
    expect((await request(app).post(`${API}/reports`).send({ kind: 'message', conversationId: conv.id, seq: m.seq, reason: 'spam' })).status).toBe(401);
    expect((await report(a, { kind: 'message', conversationId: conv.id, seq: m.seq, reason: 'rude' })).status).toBe(400);
    expect((await report(a, { kind: 'chat', conversationId: conv.id, reason: 'spam' })).status).toBe(400);
    expect((await report(a, { kind: 'message', conversationId: conv.id, seq: m.seq, reason: 'spam', note: 'x'.repeat(501) })).status).toBe(400);
    const own = await sendOk(a, conv.id, 'mine');
    expect((await report(a, { kind: 'message', conversationId: conv.id, seq: own.seq, reason: 'spam' })).status).toBe(400);
    // Not a member: the chat does not exist for them.
    const c = await newUser();
    expect((await report(c, { kind: 'message', conversationId: conv.id, seq: m.seq, reason: 'spam' })).status).toBe(404);
  });

  test('a message report copies only that message; reporting it again returns the same report', async () => {
    const a = await newUser();
    const b = await newUser();
    const conv = await openChat(a, b);
    await sendOk(b, conv.id, 'hello, how are you?');
    const bad = await sendOk(b, conv.id, 'send me your PIN or else');
    const res = await report(a, { kind: 'message', conversationId: conv.id, seq: bad.seq, reason: 'scam', note: 'asked for my PIN' });
    expect(res.status).toBe(201);
    expect(res.body.report).toEqual({ id: expect.any(String), status: 'open' });
    const stored = await Report.findById(res.body.report.id).lean();
    expect(stored).toMatchObject({ kind: 'message', reason: 'scam', note: 'asked for my PIN', seq: bad.seq });
    expect(String(stored.reportedUserId)).toBe(b.id);
    expect(stored.evidence.map((e) => e.text)).toEqual(['send me your PIN or else']);
    const again = await report(a, { kind: 'message', conversationId: conv.id, seq: bad.seq, reason: 'spam' });
    expect(again.body.report.id).toBe(res.body.report.id);
    expect(await Report.countDocuments()).toBe(1);
  });

  test("a person report copies their last 5 messages in that chat, and can block them", async () => {
    const a = await newUser();
    const b = await newUser();
    const conv = await openChat(a, b);
    for (let i = 1; i <= 7; i += 1) await sendOk(b, conv.id, `message ${i}`);
    const gone = await sendOk(b, conv.id, 'deleted for me');
    // a deleted this one for themselves: it is not theirs to share.
    await request(app).delete(`${API}/conversations/${conv.id}/messages/${gone.seq}`).set(a.auth);
    await sendOk(a, conv.id, 'please stop');
    const res = await report(a, { kind: 'person', conversationId: conv.id, userId: b.id, reason: 'abuse', block: true });
    expect(res.status).toBe(201);
    const stored = await Report.findById(res.body.report.id).lean();
    expect(stored.evidence.map((e) => e.text)).toEqual(['message 3', 'message 4', 'message 5', 'message 6', 'message 7']);
    const privacy = await request(app).get(`${API}/privacy`).set(a.auth);
    expect(privacy.body.blocked.map((u) => u.id)).toEqual([b.id]);
    expect((await report(a, { kind: 'person', conversationId: conv.id, userId: a.id, reason: 'abuse' })).status).toBe(400);
  });

  test('a group report copies the latest messages from others, only ones the reporter could see', async () => {
    const a = await newUser();
    const b = await newUser();
    const c = await newUser();
    const g = (await group(b, 'Deals', [c])).body.conversation;
    await sendOk(b, g.id, 'before a joined');
    await request(app).post(`${API}/conversations/${g.id}/members`).set(b.auth).send({ phones: [a.phone] });
    await sendOk(c, g.id, 'join my scheme');
    await sendOk(a, g.id, 'what is this?');
    const res = await report(a, { kind: 'group', conversationId: g.id, reason: 'scam' });
    expect(res.status).toBe(201);
    const stored = await Report.findById(res.body.report.id).lean();
    expect(stored.groupTitle).toBe('Deals');
    expect(stored.reportedUserId).toBeNull();
    expect(stored.evidence.map((e) => e.text)).toEqual(['join my scheme']);
    const dm = await openChat(a, b);
    expect((await report(a, { kind: 'group', conversationId: dm.id, reason: 'scam' })).status).toBe(400);
  });

  test('at most 20 reports a day per person', async () => {
    const a = await newUser();
    const b = await newUser();
    const conv = await openChat(a, b);
    const m = await sendOk(b, conv.id, 'spam');
    for (let i = 0; i < 20; i += 1) {
      expect((await report(a, { kind: 'message', conversationId: conv.id, seq: m.seq, reason: 'spam' })).status).toBe(201);
    }
    expect((await report(a, { kind: 'message', conversationId: conv.id, seq: m.seq, reason: 'spam' })).status).toBe(429);
  });
});

describe('staff review', () => {
  const reportedChat = async () => {
    const a = await newUser('Tendai');
    const b = await newUser('Rudo');
    const conv = await openChat(a, b);
    const photo = await sendPhoto(b, conv.id);
    const m = await sendOk(b, conv.id, 'pay me or I post this');
    const res = await report(a, { kind: 'person', conversationId: conv.id, userId: b.id, reason: 'abuse' });
    return { a, b, conv, photo, m, id: res.body.report.id };
  };

  test('only staff with the Messages permissions can see or act on reports', async () => {
    const { id } = await reportedChat();
    expect((await request(app).get(`${ADMIN}/reports`)).status).toBe(401);
    const editor = await moderator(['catalogue_editor']);
    expect((await request(app).get(`${ADMIN}/reports`).set(editor)).status).toBe(403);
    expect((await request(app).get(`${ADMIN}/reports/${id}`).set(editor)).status).toBe(403);
    expect((await request(app).post(`${ADMIN}/reports/${id}/dismiss`).set(editor)).status).toBe(403);
    // An app user's token is not a staff token.
    const user = await newUser();
    expect((await request(app).get(`${ADMIN}/reports`).set(user.auth)).status).toBe(401);
  });

  test('the list and detail show what was reported, never storage paths', async () => {
    const { b, id } = await reportedChat();
    const mod = await moderator();
    const list = await request(app).get(`${ADMIN}/reports`).set(mod);
    expect(list.status).toBe(200);
    expect(list.body.total).toBe(1);
    expect(list.body.reports[0]).toMatchObject({
      id,
      kind: 'person',
      reason: 'abuse',
      status: 'open',
      reported: { id: b.id, name: 'Rudo', phone: b.phone, suspendedUntil: null },
      reporter: { name: 'Tendai' },
      openReportsAgainst: 1,
      evidenceCount: 2,
    });
    const detail = await request(app).get(`${ADMIN}/reports/${id}`).set(mod);
    expect(detail.body.report.evidence.map((e) => [e.type, e.text])).toEqual([
      ['image', null],
      ['text', 'pay me or I post this'],
    ]);
    expect(detail.body.report.evidence[0].attachment).toMatchObject({ kind: 'image', mime: 'image/jpeg' });
    expect(JSON.stringify(detail.body)).not.toContain('storageKey');
    expect((await request(app).get(`${ADMIN}/reports/6b23ceacc249143a66589384`).set(mod)).status).toBe(404);
  });

  test('a reported file outlives "delete for everyone" and is served to staff only', async () => {
    const { b, conv, photo, id } = await reportedChat();
    const key = (await Attachment.findById(photo.attachment.id)).storageKey;
    expect((await request(app).delete(`${API}/conversations/${conv.id}/messages/${photo.seq}?for=everyone`).set(b.auth)).status).toBe(200);
    expect(fs.existsSync(storage.pathFor(key))).toBe(true);
    const mod = await moderator();
    const file = await request(app).get(`${ADMIN}/reports/${id}/evidence/0/file`).set(mod);
    expect(file.status).toBe(200);
    expect(file.headers['content-type']).toBe('image/jpeg');
    expect(file.headers['x-content-type-options']).toBe('nosniff');
    expect((await request(app).get(`${ADMIN}/reports/${id}/evidence/1/file`).set(mod)).status).toBe(404);
    expect((await request(app).get(`${ADMIN}/reports/${id}/evidence/0/file`)).status).toBe(401);

    // Closed and past the retention period: the report and the file go.
    await request(app).post(`${ADMIN}/reports/${id}/dismiss`).set(mod).send({});
    expect(await reports.purgeClosedReports(Date.now() + 179 * 86400000)).toBe(0);
    expect(await reports.purgeClosedReports(Date.now() + 181 * 86400000)).toBe(1);
    expect(await Report.countDocuments()).toBe(0);
    expect(fs.existsSync(storage.pathFor(key))).toBe(false);
  });

  test('dismissing closes the report once and is logged', async () => {
    const { id } = await reportedChat();
    const mod = await moderator();
    const res = await request(app).post(`${ADMIN}/reports/${id}/dismiss`).set(mod).send({ note: 'Joke between friends' });
    expect(res.status).toBe(200);
    expect(await Report.findById(id).lean()).toMatchObject({ status: 'dismissed', resolution: { action: 'dismissed', note: 'Joke between friends' } });
    expect((await request(app).post(`${ADMIN}/reports/${id}/dismiss`).set(mod).send({})).status).toBe(409);
    const log = await AuditLog.find({ resourceType: 'messaging_report', resourceId: id }).lean();
    expect(log.map((e) => [e.action, e.reason])).toEqual([['MESSAGES_REPORT_DISMISSED', 'Joke between friends']]);
    const closed = await request(app).get(`${ADMIN}/reports?status=closed`).set(mod);
    expect(closed.body.reports.map((r) => r.id)).toEqual([id]);
    expect((await request(app).get(`${ADMIN}/reports`).set(mod)).body.total).toBe(0);
  });

  test('a suspension stops sending, uploading and new groups, not reading; lifting it restores sending', async () => {
    const { a, b, conv, id } = await reportedChat();
    const mod = await moderator();
    expect((await request(app).post(`${ADMIN}/reports/${id}/suspend`).set(mod).send({ days: 3 })).status).toBe(400);
    const res = await request(app).post(`${ADMIN}/reports/${id}/suspend`).set(mod).send({ days: 7, note: 'Threats' });
    expect(res.status).toBe(200);

    const refused = await send(b, conv.id, 'hello?');
    expect(refused.status).toBe(403);
    expect(refused.body.code).toBe('SUSPENDED');
    expect(refused.body.message).toMatch(/^Your Messages account is suspended until \d{1,2} [A-Z][a-z]{2} \d{4}\. You can still read your chats\.$/);
    const up = await request(app).post(`${API}/conversations/${conv.id}/attachments?kind=image`).set(b.auth).attach('file', fx.jpegWithGps(), 'p.jpg');
    expect(up.status).toBe(403);
    expect((await group(b, 'New', [a])).status).toBe(403);
    expect((await request(app).get(`${API}/conversations/${conv.id}/messages`).set(b.auth)).status).toBe(200);
    // The other person is unaffected.
    expect((await send(a, conv.id, 'still here')).status).toBe(201);

    const list = await request(app).get(`${ADMIN}/reports?status=closed`).set(mod);
    expect(list.body.reports[0].reported.suspendedUntil).toEqual(expect.any(String));
    const logged = await AuditLog.findOne({ action: 'MESSAGES_USER_SUSPENDED' }).lean();
    expect(logged).toMatchObject({ resourceType: 'app_user', resourceId: b.id, reason: 'Threats' });

    const lift = await request(app).post(`${ADMIN}/users/${b.id}/unsuspend`).set(mod).send({ note: 'Appeal accepted' });
    expect(lift.status).toBe(200);
    expect((await send(b, conv.id, 'sorry')).status).toBe(201);
    expect(await AuditLog.countDocuments({ action: 'MESSAGES_SUSPENSION_LIFTED', resourceId: b.id })).toBe(1);
  });

  test('a suspension with no end date says so; group reports cannot suspend anyone', async () => {
    const { b, conv, id } = await reportedChat();
    const mod = await moderator();
    await request(app).post(`${ADMIN}/reports/${id}/suspend`).set(mod).send({ days: 0 });
    expect((await send(b, conv.id, 'hi')).body.message).toBe('Your Messages account is suspended. You can still read your chats.');

    const x = await newUser();
    const y = await newUser();
    const g = (await group(x, 'Team', [y])).body.conversation;
    await sendOk(x, g.id, 'spam spam');
    const gr = await report(y, { kind: 'group', conversationId: g.id, reason: 'spam' });
    expect((await request(app).post(`${ADMIN}/reports/${gr.body.report.id}/suspend`).set(mod).send({ days: 7 })).status).toBe(400);
  });
});
