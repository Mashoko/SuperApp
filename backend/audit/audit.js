const mongoose = require('mongoose');
const AuditLog = require('./audit_log.model');

// Keys whose values never go into the log, at any depth.
const SECRET_KEY = /pass(word)?|token|secret|hash|pin$|cvv|otp|api[_-]?key|authorization|cookie|idnumber/i;
const MAX_DEPTH = 6;

const sanitize = (value, depth = 0) => {
  if (value == null) return value ?? null;
  if (depth > MAX_DEPTH) return '[truncated]';
  if (value instanceof Date) return value;
  if (value instanceof mongoose.Types.ObjectId) return String(value);
  if (typeof value.toObject === 'function') value = value.toObject({ depopulate: true });
  if (Array.isArray(value)) return value.slice(0, 200).map((v) => sanitize(v, depth + 1));
  if (typeof value === 'object') {
    const out = {};
    for (const [k, v] of Object.entries(value)) {
      if (k === '__v') continue;
      out[k] = SECRET_KEY.test(k) ? '[redacted]' : sanitize(v, depth + 1);
    }
    return out;
  }
  if (typeof value === 'string' && value.length > 2000) return `${value.slice(0, 2000)}…`;
  return value;
};

// Only the fields that differ, so an edit's entry shows what changed.
const diff = (before, after) => {
  const b = sanitize(before) || {};
  const a = sanitize(after) || {};
  const keys = new Set([...Object.keys(b), ...Object.keys(a)]);
  const out = { before: {}, after: {} };
  for (const k of keys) {
    if (['updatedAt', 'createdAt', '_id'].includes(k)) continue;
    if (JSON.stringify(b[k]) !== JSON.stringify(a[k])) {
      out.before[k] = b[k] === undefined ? null : b[k];
      out.after[k] = a[k] === undefined ? null : a[k];
    }
  }
  return out;
};

const toObjectIdOrNull = (id) => (id && mongoose.isValidObjectId(id) ? new mongoose.Types.ObjectId(String(id)) : null);

// Writes one entry. Throws if it cannot be stored: callers must not report a
// critical change as fully done when its record is missing.
const recordAudit = async (req, entry) => {
  const actor = req?.staff;
  const doc = {
    actorId: toObjectIdOrNull(entry.actorId ?? actor?._id),
    actorUsername: entry.actorUsername ?? actor?.username ?? null,
    action: entry.action,
    resourceType: entry.resourceType,
    resourceId: entry.resourceId == null ? null : String(entry.resourceId),
    branchId: toObjectIdOrNull(entry.branchId),
    before: entry.before === undefined ? null : sanitize(entry.before),
    after: entry.after === undefined ? null : sanitize(entry.after),
    reason: entry.reason ? String(entry.reason).slice(0, 1000) : null,
    ipAddress: req?.ip || null,
    userAgent: req?.get ? (req.get('user-agent') || '').slice(0, 300) || null : null,
  };
  return AuditLog.create(doc);
};

const AUDIT_FAILED = {
  message: 'The change was saved, but the activity log could not record it. Tell the shop owner.',
};

// For route handlers: record, or answer 500 and return false. Never silent.
const audited = async (req, res, entry) => {
  try {
    await recordAudit(req, entry);
    return true;
  } catch (err) {
    console.error('[audit] failed to record', entry.action, entry.resourceType, entry.resourceId, err.message);
    if (!res.headersSent) res.status(500).json(AUDIT_FAILED);
    return false;
  }
};

module.exports = { recordAudit, audited, sanitize, diff, AuditLog };
