const fs = require('fs');
const os = require('os');
const path = require('path');
const request = require('supertest');
const mongoose = require('mongoose');
const { MongoMemoryServer } = require('mongodb-memory-server');
const { createAppUserWithToken } = require('./helpers/app_user');
const fx = require('./helpers/media_fixtures');

const STORAGE = fs.mkdtempSync(path.join(os.tmpdir(), 'msg-storage-'));
process.env.MESSAGING_STORAGE_DIR = STORAGE;

let mongoServer;
let app;
let media;
let storage;
let Attachment;

beforeAll(async () => {
  mongoServer = await MongoMemoryServer.create();
  process.env.MONGO_URI = mongoServer.getUri();
  app = require('../index');
  media = require('../messaging/media');
  storage = require('../messaging/storage');
  Attachment = require('../messaging/models/attachment.model');
  await new Promise((resolve) => {
    if (mongoose.connection.readyState === 1) return resolve();
    mongoose.connection.once('open', resolve);
  });
  await Promise.all([
    require('../messaging/models/conversation.model').init(),
    require('../messaging/models/message.model').init(),
  ]);
});

afterAll(async () => {
  await mongoose.disconnect();
  await mongoServer.stop();
  fs.rmSync(STORAGE, { recursive: true, force: true });
});

let phoneSeq = 0;
const newUser = async () => {
  phoneSeq += 1;
  const phone = `+26377700${String(phoneSeq).padStart(4, '0')}`;
  const { appUser, token } = await createAppUserWithToken({ sipUsername: phone });
  return { id: String(appUser._id), phone, auth: { Authorization: `Bearer ${token}` } };
};
let cid = 0;
const clientId = () => `media-client-${Date.now()}-${(cid += 1)}`;
const openChat = async (a, b) =>
  (await request(app).post('/api/messaging/conversations/direct').set(a.auth).send({ phone: b.phone })).body.conversation;
const uploadAs = (u, convId, kind, buf, name) =>
  request(app).post(`/api/messaging/conversations/${convId}/attachments?kind=${kind}`).set(u.auth).attach('file', buf, name);
const download = (url) => request(app).get(url).buffer(true).parse((res, cb) => {
  const chunks = [];
  res.on('data', (c) => chunks.push(c));
  res.on('end', () => cb(null, Buffer.concat(chunks)));
});
const tmpFile = (buf) => {
  const p = path.join(fs.mkdtempSync(path.join(os.tmpdir(), 'media-')), 'f');
  fs.writeFileSync(p, buf);
  return p;
};

describe('metadata removal (unit)', () => {
  test('JPEG: EXIF, GPS, XMP and comments are removed; orientation and size survive', () => {
    const { data, width, height } = media.stripJpeg(fx.jpegWithGps({ orientation: 6, width: 640, height: 480 }));
    const s = data.toString('latin1');
    for (const secret of ['GPS-SECRET', 'XMP-SECRET', 'COMMENT-SECRET']) expect(s).not.toContain(secret);
    // Orientation 6 rotates 90 degrees, so the shown size is swapped.
    expect({ width, height }).toEqual({ width: 480, height: 640 });
    // Exactly one APP1 left: the rebuilt orientation-only EXIF.
    const app1 = data.indexOf(Buffer.from([0xff, 0xe1]));
    expect(media.exifOrientation(data.subarray(app1 + 4, app1 + 4 + data.readUInt16BE(app1 + 2) - 2))).toBe(6);
    expect(data.indexOf(Buffer.from([0xff, 0xe1]), app1 + 2)).toBe(-1);
    expect(data.subarray(-2)).toEqual(Buffer.from([0xff, 0xd9]));
  });

  test('JPEG without rotation gets no EXIF at all', () => {
    const { data } = media.stripJpeg(fx.jpegWithGps({ orientation: 1 }));
    expect(data.indexOf(Buffer.from([0xff, 0xe1]))).toBe(-1);
  });

  test('PNG: text and EXIF chunks are removed', () => {
    const { data, width, height } = media.stripPng(fx.pngWithText());
    const s = data.toString('latin1');
    expect(s).not.toContain('PNG-TEXT-SECRET');
    expect(s).not.toContain('PNG-EXIF-SECRET');
    expect(s).toContain('IDAT');
    expect({ width, height }).toEqual({ width: 320, height: 200 });
  });

  test('MP4: udta/meta boxes are neutralised in place, size unchanged, duration read', () => {
    const original = fx.mp4WithLocation({ durationMs: 7300 });
    const p = tmpFile(original);
    const { durationMs } = media.neutraliseMp4(p);
    const out = fs.readFileSync(p);
    expect(out.length).toBe(original.length);
    expect(durationMs).toBe(7300);
    const s = out.toString('latin1');
    expect(s).not.toContain('udta');
    expect(s).not.toContain('meta');
    expect(s).toContain('mdat');
  });

  test('WAV: metadata chunks are dropped, samples kept, duration read', () => {
    const chunk = (id, body) => {
      const h = Buffer.alloc(8);
      h.write(id, 0, 'latin1');
      h.writeUInt32LE(body.length, 4);
      return Buffer.concat(body.length % 2 ? [h, body, Buffer.alloc(1)] : [h, body]);
    };
    const fmt = Buffer.alloc(16);
    fmt.writeUInt16LE(1, 0); // PCM
    fmt.writeUInt16LE(1, 2); // mono
    fmt.writeUInt32LE(16000, 4);
    fmt.writeUInt32LE(32000, 8); // byte rate
    fmt.writeUInt16LE(2, 12);
    fmt.writeUInt16LE(16, 14);
    const samples = Buffer.alloc(32000 * 2.5, 7);
    const info = chunk('LIST', Buffer.from('INFOIART\u0005\u0000\u0000\u0000Tanakaa', 'latin1'));
    const body = Buffer.concat([chunk('fmt ', fmt), info, chunk('data', samples)]);
    const head = Buffer.alloc(12);
    head.write('RIFF', 0, 'latin1');
    head.writeUInt32LE(4 + body.length, 4);
    head.write('WAVE', 8, 'latin1');
    const p = tmpFile(Buffer.concat([head, body]));
    const out = media.prepare('voice', p, 'note.wav');
    expect(out).toMatchObject({ mime: 'audio/wav', durationMs: 2500 });
    const kept = fs.readFileSync(p);
    expect(kept.length).toBe(out.size);
    expect(kept.toString('latin1')).not.toContain('Tanaka');
    expect(kept.subarray(kept.length - samples.length).equals(samples)).toBe(true);
    expect(() => media.prepare('voice', tmpFile(head), 'x.wav')).toThrow(media.MediaError);
  });

  test('types come from the bytes, not the name', () => {
    expect(() => media.sniff('file', fx.exe(), 'invoice.pdf')).toThrow(media.MediaError);
    expect(() => media.sniff('image', fx.pdf(), 'photo.jpg')).toThrow(media.MediaError);
    expect(media.sniff('file', fx.pdf(), 'whatever.bin')).toBe('application/pdf');
    expect(() => media.sniff('video', fx.mp4WithLocation({ brand: 'M4A ' }), 'v.mp4')).toThrow(media.MediaError);
  });

  test('safe names drop folders and control characters', () => {
    expect(media.safeName('../../etc/passwd')).toBe('passwd');
    expect(media.safeName('C:\\Users\\x\\Report "Q4".pdf')).toBe('Report Q4.pdf');
    expect(media.safeName('\u0000\u0007')).toBe('file');
  });
});

describe('upload, send and download', () => {
  test('a photo is stored without GPS, sent, and downloadable by the other member', async () => {
    const a = await newUser();
    const b = await newUser();
    const conv = await openChat(a, b);
    const up = await uploadAs(a, conv.id, 'image', fx.jpegWithGps(), 'IMG_0001.jpg');
    expect(up.status).toBe(201);
    expect(up.body.attachment).toMatchObject({ kind: 'image', mime: 'image/jpeg', width: 480, height: 640, name: null });

    const sent = await request(app)
      .post(`/api/messaging/conversations/${conv.id}/messages`)
      .set(a.auth)
      .send({ clientId: clientId(), type: 'image', attachmentId: up.body.attachment.id, text: 'the view' });
    expect(sent.status).toBe(201);
    expect(sent.body.message).toMatchObject({ type: 'image', text: 'the view', attachment: { id: up.body.attachment.id } });

    const page = await request(app).get(`/api/messaging/conversations/${conv.id}/messages`).set(b.auth);
    const url = page.body.messages[0].attachment.url;
    const file = await download(url);
    expect(file.status).toBe(200);
    expect(file.headers['content-type']).toBe('image/jpeg');
    expect(file.headers['content-security-policy']).toContain('sandbox');
    expect(file.body.toString('latin1')).not.toContain('GPS-SECRET');

    const list = await request(app).get('/api/messaging/conversations').set(b.auth);
    expect(list.body.conversations[0].lastMessage).toMatchObject({ type: 'image', preview: 'Photo: the view' });
  });

  test('documents keep a safe name and download as attachments; files on disk are private', async () => {
    const a = await newUser();
    const b = await newUser();
    const conv = await openChat(a, b);
    const up = await uploadAs(a, conv.id, 'file', fx.pdf(), '../Q4 report.pdf');
    expect(up.status).toBe(201);
    expect(up.body.attachment).toMatchObject({ kind: 'file', mime: 'application/pdf', name: 'Q4 report.pdf' });
    const res = await download(up.body.attachment.url);
    expect(res.headers['content-disposition']).toMatch(/^attachment;/);
    const stored = await Attachment.findById(up.body.attachment.id);
    const onDisk = storage.pathFor(stored.storageKey);
    expect(onDisk.startsWith(STORAGE)).toBe(true);
    expect(fs.statSync(onDisk).mode & 0o077).toBe(0);
  });

  test('videos and voice notes get a duration and lose their metadata', async () => {
    const a = await newUser();
    const b = await newUser();
    const conv = await openChat(a, b);
    const video = await uploadAs(a, conv.id, 'video', fx.mp4WithLocation({ durationMs: 4200 }), 'clip.mp4');
    expect(video.status).toBe(201);
    expect(video.body.attachment).toMatchObject({ mime: 'video/mp4', durationMs: 4200 });
    const bytes = (await download(video.body.attachment.url)).body.toString('latin1');
    expect(bytes).not.toContain('udta');

    const voice = await uploadAs(a, conv.id, 'voice', fx.mp4WithLocation({ brand: 'M4A ', durationMs: 12000 }), 'note.m4a');
    expect(voice.status).toBe(201);
    expect(voice.body.attachment).toMatchObject({ mime: 'audio/mp4', durationMs: 12000 });
  });

  test('video download supports byte ranges (seeking)', async () => {
    const a = await newUser();
    const b = await newUser();
    const conv = await openChat(a, b);
    const up = await uploadAs(a, conv.id, 'video', fx.mp4WithLocation(), 'clip.mp4');
    const res = await request(app).get(up.body.attachment.url).set('Range', 'bytes=0-9');
    expect(res.status).toBe(206);
    expect(res.headers['content-range']).toMatch(/^bytes 0-9\//);
  });

  test('disguised and oversized files are refused and nothing is kept', async () => {
    const a = await newUser();
    const b = await newUser();
    const conv = await openChat(a, b);
    const disguised = await uploadAs(a, conv.id, 'file', fx.exe(), 'invoice.pdf');
    expect(disguised.status).toBe(415);
    const big = Buffer.concat([fx.jpegWithGps(), Buffer.alloc(11 * 1024 * 1024)]);
    const tooBig = await uploadAs(a, conv.id, 'image', big, 'big.jpg');
    expect(tooBig.status).toBe(413);
    expect(await Attachment.countDocuments({ uploaderId: a.id })).toBe(0);
    expect(fs.readdirSync(storage.tmpDir())).toEqual([]);
  });
});

describe('access control', () => {
  test('outsiders cannot upload, get a URL for, or attach someone else\'s file', async () => {
    const a = await newUser();
    const b = await newUser();
    const outsider = await newUser();
    const conv = await openChat(a, b);
    const up = await uploadAs(a, conv.id, 'file', fx.pdf(), 'private.pdf');

    expect((await uploadAs(outsider, conv.id, 'file', fx.pdf(), 'x.pdf')).status).toBe(404);
    expect((await request(app).get(`/api/messaging/attachments/${up.body.attachment.id}/url`).set(outsider.auth)).status).toBe(404);

    // The outsider's own chat cannot carry a's file.
    const other = await openChat(outsider, b);
    const steal = await request(app)
      .post(`/api/messaging/conversations/${other.id}/messages`)
      .set(outsider.auth)
      .send({ clientId: clientId(), type: 'file', attachmentId: up.body.attachment.id });
    expect(steal.status).toBe(400);
    // Nor can b (a member) send a's upload as their own.
    const reuse = await request(app)
      .post(`/api/messaging/conversations/${conv.id}/messages`)
      .set(b.auth)
      .send({ clientId: clientId(), type: 'file', attachmentId: up.body.attachment.id });
    expect(reuse.status).toBe(400);
  });

  test('a member gets a fresh URL; tampered and expired links are refused', async () => {
    const a = await newUser();
    const b = await newUser();
    const conv = await openChat(a, b);
    const up = await uploadAs(a, conv.id, 'file', fx.pdf(), 'doc.pdf');
    const fresh = await request(app).get(`/api/messaging/attachments/${up.body.attachment.id}/url`).set(b.auth);
    expect(fresh.status).toBe(200);
    expect((await download(fresh.body.attachment.url)).status).toBe(200);

    const tampered = fresh.body.attachment.url.replace(/sig=./, 'sig=A');
    expect((await request(app).get(tampered)).status).toBe(403);
    const wrongFile = fresh.body.attachment.url.replace(up.body.attachment.id, new mongoose.Types.ObjectId().toString());
    expect((await request(app).get(wrongFile)).status).toBe(403);
    const past = storage.signedPath(up.body.attachment.id, Date.now() - 2 * 3600 * 1000).url;
    expect((await request(app).get(past)).status).toBe(403);
    expect((await request(app).get(`/api/messaging/files/${up.body.attachment.id}`)).status).toBe(403);
  });

  test('one upload backs one message; a retry with the same clientId is fine', async () => {
    const a = await newUser();
    const b = await newUser();
    const conv = await openChat(a, b);
    const up = await uploadAs(a, conv.id, 'image', fx.jpegWithGps(), 'p.jpg');
    const id = clientId();
    const body = { clientId: id, type: 'image', attachmentId: up.body.attachment.id };
    const url = `/api/messaging/conversations/${conv.id}/messages`;
    expect((await request(app).post(url).set(a.auth).send(body)).status).toBe(201);
    expect((await request(app).post(url).set(a.auth).send(body)).status).toBe(200);
    const second = await request(app).post(url).set(a.auth).send({ ...body, clientId: clientId() });
    expect(second.status).toBe(400);
    // Type must match the upload.
    const up2 = await uploadAs(a, conv.id, 'image', fx.jpegWithGps(), 'q.jpg');
    const mismatch = await request(app).post(url).set(a.auth).send({ clientId: clientId(), type: 'file', attachmentId: up2.body.attachment.id });
    expect(mismatch.status).toBe(400);
  });
});
