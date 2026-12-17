const fs = require('fs');
const os = require('os');
const path = require('path');
const crypto = require('crypto');
const http = require('http');
const jwt = require('jsonwebtoken');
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
let push;
let Device;
let Conversation;
let Message;
const open = [];

// Records every push instead of calling Google. `results` maps a token to the
// answer FCM would give.
const fakeSender = () => {
  const s = { calls: [], results: {} };
  s.send = async (token, data, opts) => {
    s.calls.push({ token, data, opts });
    return s.results[token] || 'sent';
  };
  return s;
};
let sender;

beforeAll(async () => {
  mongoServer = await MongoMemoryServer.create();
  process.env.MONGO_URI = mongoServer.getUri();
  app = require('../index');
  push = require('../messaging/push');
  Device = require('../messaging/models/device.model');
  Conversation = require('../messaging/models/conversation.model');
  Message = require('../messaging/models/message.model');
  await new Promise((resolve) => {
    if (mongoose.connection.readyState === 1) return resolve();
    mongoose.connection.once('open', resolve);
  });
  await Promise.all([Conversation.init(), Message.init(), Device.init()]);
  server = http.createServer(app);
  wss = require('../messaging/socket').attachMessagingSocket(server);
  await new Promise((r) => server.listen(0, '127.0.0.1', r));
  url = `ws://127.0.0.1:${server.address().port}/ws/messaging`;
});

beforeEach(() => {
  sender = fakeSender();
  push.configure({ sender, throttleMs: 300 });
});

afterEach(async () => {
  push.reset();
  push.configure({ sender: null, throttleMs: 10_000 });
  while (open.length) open.pop().close();
  await new Promise((r) => setTimeout(r, 50));
  await Promise.all([
    mongoose.connection.collection('appusers').deleteMany({}),
    Conversation.deleteMany({}),
    Message.deleteMany({}),
    Device.deleteMany({}),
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
const newUser = async () => {
  phoneSeq += 1;
  const phone = `+26377900${String(phoneSeq).padStart(4, '0')}`;
  const { appUser, token } = await createAppUserWithToken({ sipUsername: phone });
  return { id: String(appUser._id), phone, token, auth: { Authorization: `Bearer ${token}` } };
};

const connect = (token) =>
  new Promise((resolve, reject) => {
    const ws = new WebSocket(url);
    open.push(ws);
    ws.on('error', reject);
    ws.on('open', () => ws.send(JSON.stringify({ type: 'auth', token })));
    ws.on('message', (raw) => {
      if (JSON.parse(raw.toString()).type === 'ready') resolve(ws);
    });
  });
const wait = (ms) => new Promise((r) => setTimeout(r, ms));

let cid = 0;
const API = '/api/messaging';
const openChat = async (a, b) =>
  (await request(app).post(`${API}/conversations/direct`).set(a.auth).send({ phone: b.phone })).body.conversation;
const sendOk = async (u, convId, text) => {
  const res = await request(app)
    .post(`${API}/conversations/${convId}/messages`)
    .set(u.auth)
    .send({ clientId: `push-${Date.now()}-${(cid += 1)}`, text });
  expect(res.status).toBe(201);
  return res.body.message;
};
const register = (u, token, platform = 'android') =>
  request(app).put(`${API}/devices`).set(u.auth).send({ token, platform });
const tokensOf = async (u) => (await Device.find({ userId: u.id }).lean()).map((d) => d.token).sort();
const pushesTo = (token) => sender.calls.filter((c) => c.token === token);

describe('devices', () => {
  test('need a signed-in user', async () => {
    expect((await request(app).put(`${API}/devices`).send({ token: 't', platform: 'android' })).status).toBe(401);
    expect((await request(app).delete(`${API}/devices`).send({ token: 't' })).status).toBe(401);
  });

  test('register once per token, and only take a token and a known platform', async () => {
    const a = await newUser();
    expect((await register(a, 'tok-a')).status).toBe(204);
    expect((await register(a, 'tok-a')).status).toBe(204);
    expect(await tokensOf(a)).toEqual(['tok-a']);
    expect((await register(a, '', 'android')).status).toBe(400);
    expect((await register(a, 'x'.repeat(4097))).status).toBe(400);
    expect((await register(a, 'tok-b', 'windows')).status).toBe(400);
    expect((await request(app).put(`${API}/devices`).set(a.auth).send({ token: { $gt: '' }, platform: 'android' })).status).toBe(400);
  });

  test('a token moves to whoever signs in on that phone', async () => {
    const a = await newUser();
    const b = await newUser();
    await register(a, 'shared-phone');
    await register(b, 'shared-phone');
    expect(await tokensOf(a)).toEqual([]);
    expect(await tokensOf(b)).toEqual(['shared-phone']);
  });

  test('keeps the 10 most recently used phones', async () => {
    const a = await newUser();
    for (let i = 0; i < 12; i += 1) {
      await register(a, `tok-${String(i).padStart(2, '0')}`);
      await wait(2);
    }
    const left = await tokensOf(a);
    expect(left).toHaveLength(10);
    expect(left).not.toContain('tok-00');
    expect(left).not.toContain('tok-01');
  });

  test('signing out removes only your own token', async () => {
    const a = await newUser();
    const b = await newUser();
    await register(a, 'tok-a');
    await register(b, 'tok-b');
    expect((await request(app).delete(`${API}/devices`).set(a.auth).send({ token: 'tok-b' })).status).toBe(204);
    expect(await tokensOf(b)).toEqual(['tok-b']);
    expect((await request(app).delete(`${API}/devices`).set(a.auth).send({ token: 'tok-a' })).status).toBe(204);
    expect(await tokensOf(a)).toEqual([]);
  });
});

describe('pushes on new messages', () => {
  test('wake an offline recipient with no content, only the chat and seq', async () => {
    const a = await newUser();
    const b = await newUser();
    await register(a, 'tok-a');
    await register(b, 'tok-b');
    const conv = await openChat(a, b);
    const m = await sendOk(a, conv.id, 'Meet at 4?');
    await wait(50);
    expect(pushesTo('tok-a')).toEqual([]);
    expect(pushesTo('tok-b')).toEqual([
      { token: 'tok-b', data: { type: 'message', conversationId: conv.id, seq: String(m.seq) }, opts: { collapseKey: conv.id } },
    ]);
    expect(JSON.stringify(sender.calls)).not.toContain('Meet at 4');
  });

  test('skip anyone with Messages open', async () => {
    const a = await newUser();
    const b = await newUser();
    await register(b, 'tok-b');
    const conv = await openChat(a, b);
    await connect(b.token);
    await sendOk(a, conv.id, 'hi');
    await wait(50);
    expect(sender.calls).toEqual([]);
  });

  test('push at once to someone who just closed Messages', async () => {
    const a = await newUser();
    const b = await newUser();
    await register(b, 'tok-b');
    const conv = await openChat(a, b);
    const ws = await connect(b.token);
    await sendOk(a, conv.id, 'while open');
    ws.close();
    await wait(100);
    const m = await sendOk(a, conv.id, 'after closing');
    await wait(50);
    expect(pushesTo('tok-b').map((c) => c.data.seq)).toEqual([String(m.seq)]);
  });

  test('skip muted chats', async () => {
    const a = await newUser();
    const b = await newUser();
    await register(b, 'tok-b');
    const conv = await openChat(a, b);
    await request(app).patch(`${API}/conversations/${conv.id}/settings`).set(b.auth).send({ mutedUntil: 'always' });
    await sendOk(a, conv.id, 'hi');
    await wait(50);
    expect(sender.calls).toEqual([]);
  });

  test('skip messages from someone you blocked', async () => {
    const a = await newUser();
    const b = await newUser();
    await register(b, 'tok-b');
    const conv = await openChat(a, b);
    await request(app).put(`${API}/blocked/${a.id}`).set(b.auth);
    await sendOk(a, conv.id, 'hi');
    await wait(50);
    expect(sender.calls).toEqual([]);
  });

  test('reach every group member who is away, but not the sender', async () => {
    const a = await newUser();
    const b = await newUser();
    const c = await newUser();
    await Promise.all([register(a, 'tok-a'), register(b, 'tok-b'), register(c, 'tok-c')]);
    const g = (await request(app).post(`${API}/conversations/group`).set(a.auth).send({ title: 'Team', phones: [b.phone, c.phone] })).body
      .conversation;
    sender.calls.length = 0;
    const m = await sendOk(a, g.id, 'hello team');
    await wait(50);
    expect(sender.calls.map((x) => x.token).sort()).toEqual(['tok-b', 'tok-c']);
    expect(pushesTo('tok-c')[0].data.seq).toBe(String(m.seq));
  });

  test('fold a burst into one push now and one for the newest when the window ends', async () => {
    const a = await newUser();
    const b = await newUser();
    await register(b, 'tok-b');
    const conv = await openChat(a, b);
    const first = await sendOk(a, conv.id, 'one');
    await sendOk(a, conv.id, 'two');
    const last = await sendOk(a, conv.id, 'three');
    await wait(50);
    expect(pushesTo('tok-b').map((c) => c.data.seq)).toEqual([String(first.seq)]);
    await wait(400);
    expect(pushesTo('tok-b').map((c) => c.data.seq)).toEqual([String(first.seq), String(last.seq)]);
    await wait(400);
    expect(pushesTo('tok-b')).toHaveLength(2);
  });

  test('drop the end-of-window push if they opened Messages meanwhile', async () => {
    const a = await newUser();
    const b = await newUser();
    await register(b, 'tok-b');
    const conv = await openChat(a, b);
    await sendOk(a, conv.id, 'one');
    await sendOk(a, conv.id, 'two');
    await connect(b.token);
    await wait(500);
    expect(pushesTo('tok-b')).toHaveLength(1);
  });

  test('forget a phone that FCM says is gone, and keep the others', async () => {
    const a = await newUser();
    const b = await newUser();
    await register(b, 'tok-old');
    await register(b, 'tok-new');
    sender.results['tok-old'] = 'unregistered';
    const conv = await openChat(a, b);
    await sendOk(a, conv.id, 'hi');
    await wait(100);
    expect(await tokensOf(b)).toEqual(['tok-new']);
  });

  test('do nothing while pushes are off', async () => {
    push.configure({ sender: null });
    const a = await newUser();
    const b = await newUser();
    await register(b, 'tok-b');
    const conv = await openChat(a, b);
    await sendOk(a, conv.id, 'hi');
    await wait(50);
    expect(sender.calls).toEqual([]);
  });
});

describe('FCM sender', () => {
  const { privateKey, publicKey } = crypto.generateKeyPairSync('rsa', {
    modulusLength: 2048,
    publicKeyEncoding: { type: 'spki', format: 'pem' },
    privateKeyEncoding: { type: 'pkcs8', format: 'pem' },
  });
  const serviceAccount = {
    type: 'service_account',
    project_id: 'demo-project',
    client_email: 'push@demo-project.iam.gserviceaccount.com',
    private_key: privateKey,
    token_uri: 'https://oauth2.googleapis.com/token',
  };
  const reply = (status, body) => ({ ok: status >= 200 && status < 300, status, json: async () => body });

  // A fake fetch: the token endpoint always succeeds; sends answer from `answers` in order.
  const fakeFetch = (answers = []) => {
    const f = async (u, init) => {
      f.calls.push({ url: u, init });
      if (u === serviceAccount.token_uri) return reply(200, { access_token: `at-${f.calls.length}`, expires_in: 3600 });
      return answers.length ? answers.shift() : reply(200, { name: 'projects/demo-project/messages/1' });
    };
    f.calls = [];
    return f;
  };

  test('signs a token request with the key, then sends a data-only high-priority message', async () => {
    const f = fakeFetch();
    const s = push.createFcmSender({ serviceAccount, fetchImpl: f });
    expect(await s.send('device-token', { type: 'message', conversationId: 'c1', seq: '4' }, { collapseKey: 'c1' })).toBe('sent');

    const tokenCall = f.calls[0];
    const form = new URLSearchParams(tokenCall.init.body);
    expect(form.get('grant_type')).toBe('urn:ietf:params:oauth:grant-type:jwt-bearer');
    const claims = jwt.verify(form.get('assertion'), publicKey, { algorithms: ['RS256'] });
    expect(claims).toMatchObject({
      iss: serviceAccount.client_email,
      scope: 'https://www.googleapis.com/auth/firebase.messaging',
      aud: serviceAccount.token_uri,
    });

    const sendCall = f.calls[1];
    expect(sendCall.url).toBe('https://fcm.googleapis.com/v1/projects/demo-project/messages:send');
    expect(sendCall.init.headers.authorization).toBe('Bearer at-1');
    expect(JSON.parse(sendCall.init.body)).toEqual({
      message: {
        token: 'device-token',
        data: { type: 'message', conversationId: 'c1', seq: '4' },
        android: { priority: 'HIGH', ttl: '86400s', collapse_key: 'c1' },
      },
    });
  });

  test('reuses the access token until it nearly expires', async () => {
    let t = 1_000_000;
    const f = fakeFetch();
    const s = push.createFcmSender({ serviceAccount, fetchImpl: f, now: () => t });
    await s.send('a', {});
    await s.send('b', {});
    expect(f.calls.filter((c) => c.url === serviceAccount.token_uri)).toHaveLength(1);
    t += 3550 * 1000;
    await s.send('c', {});
    expect(f.calls.filter((c) => c.url === serviceAccount.token_uri)).toHaveLength(2);
  });

  test('gets a new access token once when the old one is refused', async () => {
    const f = fakeFetch([reply(401, {}), reply(200, {})]);
    const s = push.createFcmSender({ serviceAccount, fetchImpl: f });
    expect(await s.send('a', {})).toBe('sent');
    expect(f.calls.filter((c) => c.url === serviceAccount.token_uri)).toHaveLength(2);
  });

  test('reports a gone phone, but not a bad message or an outage', async () => {
    const unregistered = reply(404, { error: { status: 'NOT_FOUND', details: [{ errorCode: 'UNREGISTERED' }] } });
    const badToken = reply(400, { error: { status: 'INVALID_ARGUMENT', message: 'The registration token is not a valid FCM registration token' } });
    const badMessage = reply(400, { error: { status: 'INVALID_ARGUMENT', message: 'Invalid value at message.android.ttl' } });
    const outage = reply(503, { error: { status: 'UNAVAILABLE' } });
    const quietErrors = jest.spyOn(console, 'error').mockImplementation(() => {});
    try {
      const s = push.createFcmSender({ serviceAccount, fetchImpl: fakeFetch([unregistered, badToken, badMessage, outage]) });
      expect(await s.send('a', {})).toBe('unregistered');
      expect(await s.send('a', {})).toBe('unregistered');
      expect(await s.send('a', {})).toBe('failed');
      expect(await s.send('a', {})).toBe('failed');
      const down = push.createFcmSender({ serviceAccount, fetchImpl: async () => { throw new Error('ENOTFOUND'); } });
      expect(await down.send('a', {})).toBe('failed');
    } finally {
      quietErrors.mockRestore();
    }
  });

  test('turns on only with a readable service-account key', () => {
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'push-'));
    const good = path.join(dir, 'fcm.json');
    const bad = path.join(dir, 'bad.json');
    fs.writeFileSync(good, JSON.stringify(serviceAccount));
    fs.writeFileSync(bad, JSON.stringify({ type: 'authorized_user' }));
    const quietErrors = jest.spyOn(console, 'error').mockImplementation(() => {});
    try {
      expect(push.senderFromEnv({})).toBeNull();
      expect(push.senderFromEnv({ FCM_SERVICE_ACCOUNT_FILE: path.join(dir, 'missing.json') })).toBeNull();
      expect(push.senderFromEnv({ FCM_SERVICE_ACCOUNT_FILE: bad })).toBeNull();
      expect(push.senderFromEnv({ FCM_SERVICE_ACCOUNT_FILE: good })).not.toBeNull();
      expect(JSON.stringify(quietErrors.mock.calls)).not.toContain('PRIVATE KEY');
    } finally {
      quietErrors.mockRestore();
      fs.rmSync(dir, { recursive: true, force: true });
    }
  });
});
