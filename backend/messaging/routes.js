const fs = require('fs');
const express = require('express');
const multer = require('multer');
const { rateLimit, ipKeyGenerator } = require('express-rate-limit');
const { requireAppUser } = require('../middleware/auth.middleware');
const service = require('./service');
const reports = require('./reports');
const push = require('./push');
const storage = require('./storage');
const media = require('./media');
const Attachment = require('./models/attachment.model');

const router = express.Router();

const limiter = (windowMs, max) =>
  rateLimit({
    windowMs,
    max,
    message: { message: 'Too many requests, please try again later.' },
    standardHeaders: true,
    legacyHeaders: false,
    keyGenerator: (req) => (req.appUser ? `user:${req.appUser.id}` : `ip:${ipKeyGenerator(req.ip)}`),
  });

// General reads and writes, and a tighter bucket for contact matching, which
// could otherwise be used to test which numbers are registered.
const generalLimiter = limiter(60 * 1000, 300);
const sendLimiter = limiter(60 * 1000, 60);
const matchLimiter = limiter(60 * 60 * 1000, 20);
const uploadLimiter = limiter(60 * 60 * 1000, 120);
const actionLimiter = limiter(60 * 1000, 120);
const forwardLimiter = limiter(60 * 1000, 20);
const searchLimiter = limiter(60 * 1000, 60);
const groupCreateLimiter = limiter(60 * 60 * 1000, 20);
const groupEditLimiter = limiter(60 * 60 * 1000, 200);

router.use(requireAppUser, generalLimiter);

// Phones register their push token after signing in, and remove it when
// signing out. A phone refreshes its token now and then, so this is idempotent.
const deviceLimiter = limiter(60 * 60 * 1000, 60);

const handle = (fn) => async (req, res) => {
  try {
    await fn(req, res);
  } catch (err) {
    if (req.file) fs.rm(req.file.path, { force: true }, () => {});
    if (err instanceof service.MessagingError || err instanceof push.PushError) {
      return res.status(err.status).json({ message: err.message, code: err.code });
    }
    if (err instanceof multer.MulterError) {
      const tooLarge = err.code === 'LIMIT_FILE_SIZE';
      return res.status(tooLarge ? 413 : 400).json({
        message: tooLarge ? 'This file is too large.' : 'The upload was not accepted.',
        code: tooLarge ? 'TOO_LARGE' : 'BAD_INPUT',
      });
    }
    console.error('Messaging error:', err.name, err.code);
    res.status(500).json({ message: 'Internal server error' });
  }
};

const me = (req) => req.appUser.id;

router.get('/conversations', handle(async (req, res) => {
  res.json({ conversations: await service.listConversations(me(req)) });
}));

router.post('/conversations/direct', handle(async (req, res) => {
  res.json({ conversation: await service.openDirect(me(req), req.body?.phone) });
}));

router.post('/conversations/group', groupCreateLimiter, handle(async (req, res) => {
  const { title, phones } = req.body || {};
  res.status(201).json({ conversation: await service.createGroup(me(req), { title, phones }) });
}));

router.patch('/conversations/:id/group', groupEditLimiter, handle(async (req, res) => {
  res.json({ conversation: await service.renameGroup(me(req), req.params.id, req.body?.title) });
}));

router.post('/conversations/:id/members', groupEditLimiter, handle(async (req, res) => {
  res.json({ conversation: await service.addMembers(me(req), req.params.id, req.body?.phones) });
}));

// Removes someone (admins), or leaves when the id is the caller's own.
router.delete('/conversations/:id/members/:userId', groupEditLimiter, handle(async (req, res) => {
  res.json({ conversation: await service.removeMember(me(req), req.params.id, req.params.userId) });
}));

router.patch('/conversations/:id/members/:userId', groupEditLimiter, handle(async (req, res) => {
  res.json({ conversation: await service.setRole(me(req), req.params.id, req.params.userId, req.body?.role) });
}));

router.get('/conversations/:id', handle(async (req, res) => {
  res.json({ conversation: await service.getConversation(me(req), req.params.id) });
}));

router.get('/conversations/:id/messages', handle(async (req, res) => {
  const { before, after, limit } = req.query;
  res.json(await service.getMessages(me(req), req.params.id, { before, after, limit }));
}));

router.post('/conversations/:id/messages', sendLimiter, handle(async (req, res) => {
  const { clientId, text, replyToSeq, type, attachmentId } = req.body || {};
  const { message, created } = await service.sendMessage(me(req), req.params.id, {
    clientId,
    text,
    replyToSeq,
    type,
    attachmentId,
  });
  res.status(created ? 201 : 200).json({ message });
}));

router.get('/conversations/:id/changes', handle(async (req, res) => {
  const { since, limit } = req.query;
  res.json(await service.getChanges(me(req), req.params.id, { since, limit }));
}));

router.patch('/conversations/:id/settings', actionLimiter, handle(async (req, res) => {
  const { pinned, archived, mutedUntil } = req.body || {};
  res.json({ conversation: await service.updateSettings(me(req), req.params.id, { pinned, archived, mutedUntil }) });
}));

router.patch('/conversations/:id/messages/:seq', actionLimiter, handle(async (req, res) => {
  res.json({ message: await service.editMessage(me(req), req.params.id, req.params.seq, req.body?.text) });
}));

// ?for=everyone erases the message for all members (sender only); the default
// hides it from the caller's own devices.
router.delete('/conversations/:id/messages/:seq', actionLimiter, handle(async (req, res) => {
  const fn = req.query.for === 'everyone' ? service.deleteForEveryone : service.hideMessage;
  res.json({ message: await fn(me(req), req.params.id, req.params.seq) });
}));

router.put('/conversations/:id/messages/:seq/reaction', actionLimiter, handle(async (req, res) => {
  res.json({ message: await service.reactToMessage(me(req), req.params.id, req.params.seq, req.body?.emoji) });
}));

router.post('/conversations/:id/messages/:seq/forward', forwardLimiter, handle(async (req, res) => {
  res.json({ messages: await service.forwardMessage(me(req), req.params.id, req.params.seq, req.body?.targets) });
}));

router.get('/search', searchLimiter, handle(async (req, res) => {
  res.json({ messages: await service.searchMessages(me(req), req.query.q) });
}));

router.post('/conversations/:id/receipts', handle(async (req, res) => {
  const { kind, seq } = req.body || {};
  res.json(await service.markReceipt(me(req), req.params.id, kind, seq));
}));

// Upload a file for a conversation: ?kind=image|video|voice|file, multipart field "file".
// Membership is checked before any bytes are accepted. The response is the
// attachment; send it with a message of the same type and its attachmentId.
const upload = multer({
  storage: multer.diskStorage({
    destination: (req, file, cb) => cb(null, storage.tmpDir()),
    filename: (req, file, cb) => cb(null, `${Date.now()}-${Math.random().toString(16).slice(2)}`),
  }),
  limits: { fileSize: media.MAX_UPLOAD, files: 1, fields: 5 },
}).single('file');

router.post(
  '/conversations/:id/attachments',
  uploadLimiter,
  handle(async (req, res) => {
    const kind = req.query.kind;
    if (!media.KINDS.includes(kind)) {
      return res.status(400).json({ message: 'kind must be image, video, voice or file.', code: 'BAD_INPUT' });
    }
    await service.loadForMember(me(req), req.params.id);
    await service.assertCanSend(me(req));
    await new Promise((resolve, reject) => upload(req, res, (err) => (err ? reject(err) : resolve())));
    if (!req.file) return res.status(400).json({ message: 'No file was sent.', code: 'BAD_INPUT' });
    const attachment = await service.createAttachment(me(req), req.params.id, kind, req.file.path, req.file.originalname);
    res.status(201).json({ attachment });
  })
);

router.get('/attachments/:id/url', handle(async (req, res) => {
  res.json({ attachment: await service.attachmentUrl(me(req), req.params.id) });
}));

// Privacy settings and the blocked list.
const privacyLimiter = limiter(60 * 60 * 1000, 120);

router.get('/privacy', handle(async (req, res) => {
  res.json(await service.getPrivacy(me(req)));
}));

router.patch('/privacy', privacyLimiter, handle(async (req, res) => {
  res.json(await service.updatePrivacy(me(req), req.body || {}));
}));

router.put('/blocked/:userId', privacyLimiter, handle(async (req, res) => {
  res.json(await service.setBlocked(me(req), req.params.userId, true));
}));

router.delete('/blocked/:userId', privacyLimiter, handle(async (req, res) => {
  res.json(await service.setBlocked(me(req), req.params.userId, false));
}));

// Reports go to staff. At most 20 a day per person.
const reportLimiter = limiter(24 * 60 * 60 * 1000, 20);

router.post('/reports', reportLimiter, handle(async (req, res) => {
  res.status(201).json(await reports.createReport(me(req), req.body || {}));
}));

router.post('/contacts/match', matchLimiter, handle(async (req, res) => {
  res.json({ users: await service.matchContacts(me(req), req.body?.phones) });
}));

// Signed file downloads. No login: the URL itself is the permission, issued
// only to members and valid for an hour. Supports Range for video seeking.
const filesRouter = express.Router();
filesRouter.use(
  rateLimit({ windowMs: 60 * 1000, max: 600, standardHeaders: true, legacyHeaders: false, message: { message: 'Too many requests.' } })
);
filesRouter.get('/:id', async (req, res) => {
  const { id } = req.params;
  if (!service.isId(id) || !storage.verify(id, req.query.exp, req.query.sig)) {
    return res.status(403).json({ message: 'This link has expired or is not valid.' });
  }
  try {
    const a = await Attachment.findById(id);
    if (!a) return res.status(404).json({ message: 'File not found.' });
    const inline = a.kind !== 'file';
    const name = (a.name || `${a.kind}-${id}`).replace(/[^\w.\- ]/g, '_');
    res.set({
      'Content-Type': a.mime,
      'Cache-Control': 'private, max-age=3600',
      'Content-Disposition': `${inline ? 'inline' : 'attachment'}; filename="${name}"`,
      'Content-Security-Policy': "default-src 'none'; sandbox",
      'Cross-Origin-Resource-Policy': 'same-site',
    });
    res.sendFile(storage.pathFor(a.storageKey), { dotfiles: 'deny', acceptRanges: true }, (err) => {
      if (err && !res.headersSent) res.status(404).json({ message: 'File not found.' });
    });
  } catch {
    res.status(500).json({ message: 'Internal server error' });
  }
});

router.put('/devices', deviceLimiter, handle(async (req, res) => {
  await push.registerDevice(me(req), req.body || {});
  res.status(204).end();
}));

router.delete('/devices', deviceLimiter, handle(async (req, res) => {
  await push.unregisterDevice(me(req), req.body || {});
  res.status(204).end();
}));

module.exports = router;
module.exports.filesRouter = filesRouter;
