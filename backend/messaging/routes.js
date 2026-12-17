const express = require('express');
const { rateLimit, ipKeyGenerator } = require('express-rate-limit');
const { requireAppUser } = require('../middleware/auth.middleware');
const service = require('./service');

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

router.use(requireAppUser, generalLimiter);

const handle = (fn) => async (req, res) => {
  try {
    await fn(req, res);
  } catch (err) {
    if (err instanceof service.MessagingError) {
      return res.status(err.status).json({ message: err.message, code: err.code });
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

router.get('/conversations/:id', handle(async (req, res) => {
  res.json({ conversation: await service.getConversation(me(req), req.params.id) });
}));

router.get('/conversations/:id/messages', handle(async (req, res) => {
  const { before, after, limit } = req.query;
  res.json(await service.getMessages(me(req), req.params.id, { before, after, limit }));
}));

router.post('/conversations/:id/messages', sendLimiter, handle(async (req, res) => {
  const { clientId, text, replyToSeq } = req.body || {};
  const { message, created } = await service.sendMessage(me(req), req.params.id, { clientId, text, replyToSeq });
  res.status(created ? 201 : 200).json({ message });
}));

router.post('/conversations/:id/receipts', handle(async (req, res) => {
  const { kind, seq } = req.body || {};
  res.json(await service.markReceipt(me(req), req.params.id, kind, seq));
}));

router.post('/contacts/match', matchLimiter, handle(async (req, res) => {
  res.json({ users: await service.matchContacts(me(req), req.body?.phones) });
}));

module.exports = router;
