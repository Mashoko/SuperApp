const express = require('express');
const { requirePermission } = require('../middleware/auth.middleware');
const { audited } = require('../audit/audit');
const service = require('./service');
const reports = require('./reports');

// Staff: Messages reports. Staff see only what was reported, never chats.
const router = express.Router();

const VIEW = 'messaging.reports.view';
const ACT = 'messaging.reports.act';

// Inline only for types a browser shows safely; everything else downloads.
const INLINE = /^(image\/(jpeg|png|webp|gif)|video\/(mp4|quicktime|webm)|audio\/[a-z0-9.+-]+)$/;

const handle = (fn) => async (req, res) => {
  try {
    await fn(req, res);
  } catch (err) {
    if (err instanceof service.MessagingError) return res.status(err.status).json({ message: err.message, code: err.code });
    console.error('Messages admin error:', err.name, err.code);
    if (!res.headersSent) res.status(500).json({ message: 'Something went wrong.' });
  }
};

const staffName = (req) => req.staff?.username || 'staff';

router.get('/reports', requirePermission(VIEW), handle(async (req, res) => {
  res.json(await reports.listReports({ status: req.query.status === 'closed' ? 'closed' : 'open', page: req.query.page }));
}));

router.get('/reports/:id', requirePermission(VIEW), handle(async (req, res) => {
  res.json(await reports.getReport(req.params.id));
}));

router.get('/reports/:id/evidence/:index/file', requirePermission(VIEW), handle(async (req, res) => {
  const file = await reports.evidenceFile(req.params.id, req.params.index);
  const type = INLINE.test(file.mime) ? file.mime : 'application/octet-stream';
  res.set({
    'Content-Type': type,
    'X-Content-Type-Options': 'nosniff',
    'Cache-Control': 'private, no-store',
    'Content-Security-Policy': "default-src 'none'; sandbox",
    'Content-Disposition': type === 'application/octet-stream' ? 'attachment; filename="evidence"' : 'inline',
  });
  res.sendFile(file.path, { dotfiles: 'deny' }, (err) => {
    if (err && !res.headersSent) res.status(404).json({ message: 'File not found.' });
  });
}));

router.post('/reports/:id/dismiss', requirePermission(ACT), handle(async (req, res) => {
  const { before, report } = await reports.dismissReport(req.params.id, staffName(req), req.body?.note);
  const ok = await audited(req, res, {
    action: 'MESSAGES_REPORT_DISMISSED',
    resourceType: 'messaging_report',
    resourceId: report._id,
    before: { status: before.status },
    after: { status: report.status },
    reason: report.resolution?.note || undefined,
  });
  if (ok) res.json({ ok: true });
}));

router.post('/reports/:id/suspend', requirePermission(ACT), handle(async (req, res) => {
  const days = Number(req.body?.days);
  const { before, report, userId, until } = await reports.suspendFromReport(req.params.id, staffName(req), days, req.body?.note);
  const ok = await audited(req, res, {
    action: 'MESSAGES_USER_SUSPENDED',
    resourceType: 'app_user',
    resourceId: userId,
    before: { reportStatus: before.status },
    after: { reportId: String(report._id), reportStatus: report.status, suspendedUntil: until },
    reason: report.resolution?.note || undefined,
  });
  if (ok) res.json({ ok: true, until });
}));

router.post('/users/:userId/unsuspend', requirePermission(ACT), handle(async (req, res) => {
  const { before } = await reports.liftSuspension(req.params.userId);
  const note = typeof req.body?.note === 'string' ? req.body.note.slice(0, 500) : undefined;
  const ok = await audited(req, res, {
    action: 'MESSAGES_SUSPENSION_LIFTED',
    resourceType: 'app_user',
    resourceId: req.params.userId,
    before: { suspendedUntil: before },
    after: { suspendedUntil: null },
    reason: note,
  });
  if (ok) res.json({ ok: true });
}));

module.exports = router;
