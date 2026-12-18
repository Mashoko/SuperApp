const mongoose = require('mongoose');
const AppUser = require('../models/app_user.model');
const Message = require('./models/message.model');
const Attachment = require('./models/attachment.model');
const Report = require('./models/report.model');
const Story = require('./models/story.model');
const storage = require('./storage');
const service = require('./service');

const { MessagingError, isId } = service;

// How many of the reported person's latest messages a person report copies.
const EVIDENCE_COUNT = 5;
const DAY_MS = 24 * 60 * 60 * 1000;

const evidenceOf = async (messages) => {
  const ids = messages.map((m) => m.attachmentId).filter(Boolean);
  const files = new Map((await Attachment.find({ _id: { $in: ids } }).lean()).map((a) => [String(a._id), a]));
  return messages.map((m) => {
    const a = m.attachmentId ? files.get(String(m.attachmentId)) : null;
    return {
      seq: m.seq,
      senderId: m.senderId,
      type: m.type,
      text: m.text || null,
      createdAt: m.createdAt,
      attachment: a
        ? { kind: a.kind, mime: a.mime, size: a.size, name: a.name || null, durationMs: a.durationMs || null, storageKey: a.storageKey }
        : null,
    };
  });
};

// The latest messages the reporter can see in the chat, optionally only from one person.
const latestVisible = async (conv, reporterId, senderId = null) => {
  const query = {
    conversationId: conv._id,
    seq: { $gt: service.fromSeqOf(conv, reporterId) },
    type: { $ne: 'system' },
    deletedAt: null,
    hiddenFor: { $ne: new mongoose.Types.ObjectId(String(reporterId)) },
  };
  if (senderId) query.senderId = senderId;
  else query.senderId = { $ne: new mongoose.Types.ObjectId(String(reporterId)) };
  const list = await Message.find(query).sort({ seq: -1 }).limit(EVIDENCE_COUNT).lean();
  return list.reverse();
};

const cleanNote = (note) => {
  if (note === undefined || note === null || note === '') return null;
  if (typeof note !== 'string' || note.length > 500) {
    throw new MessagingError(400, 'A note can be at most 500 characters.', 'BAD_INPUT');
  }
  return note.trim() || null;
};

// An app user reports a message, a person or a group. With block, a reported
// person is blocked too. Reporting the same thing again while it is open
// returns the open report.
const createReport = async (userId, body) => {
  const { kind, conversationId, seq, userId: personId, reason, block } = body;
  if (!['message', 'person', 'group'].includes(kind)) throw new MessagingError(400, 'kind must be message, person or group.', 'BAD_INPUT');
  if (!Report.REASONS.includes(reason)) throw new MessagingError(400, 'reason must be spam, abuse, scam or other.', 'BAD_INPUT');
  const note = cleanNote(body.note);
  const conv = await service.loadForMember(userId, conversationId);

  let reportedUserId = null;
  let messages;
  let reportedSeq = null;
  if (kind === 'message') {
    const { msg } = await service.loadMessage(userId, conversationId, seq);
    if (msg.type === 'system' || msg.deletedAt) throw new MessagingError(400, 'This message cannot be reported.', 'BAD_INPUT');
    if (String(msg.senderId) === String(userId)) throw new MessagingError(400, 'You cannot report your own message.', 'SELF');
    reportedUserId = msg.senderId;
    reportedSeq = msg.seq;
    messages = [msg.toObject()];
  } else if (kind === 'person') {
    if (!isId(String(personId)) || String(personId) === String(userId)) {
      throw new MessagingError(400, 'Choose someone else to report.', 'BAD_INPUT');
    }
    const inChat = service.memberOf(conv, personId) || (await Message.exists({ conversationId: conv._id, senderId: personId }));
    if (!inChat) throw new MessagingError(404, 'That person is not in this chat.', 'NOT_FOUND');
    reportedUserId = new mongoose.Types.ObjectId(String(personId));
    messages = await latestVisible(conv, userId, reportedUserId);
  } else {
    if (conv.type !== 'group') throw new MessagingError(400, 'This is not a group.', 'NOT_GROUP');
    messages = await latestVisible(conv, userId);
  }

  const key = { reporterId: userId, kind, conversationId: conv._id, seq: reportedSeq, reportedUserId, status: 'open' };
  const existing = await Report.findOne(key);
  const report =
    existing ||
    (await Report.create({
      ...key,
      groupTitle: conv.type === 'group' ? conv.title : null,
      reason,
      note,
      evidence: await evidenceOf(messages),
    }));
  if (block === true && reportedUserId) await service.setBlocked(userId, reportedUserId, true);
  return { report: { id: String(report._id), status: report.status } };
};

// An app user reports a story they can see (checked by the caller). The
// evidence is a copy of that story only, and keeps its file after it expires.
const createStoryReport = async (userId, story, body) => {
  if (!Report.REASONS.includes(body.reason)) throw new MessagingError(400, 'reason must be spam, abuse, scam or other.', 'BAD_INPUT');
  const note = cleanNote(body.note);
  const key = { reporterId: userId, kind: 'story', storyId: story._id, reportedUserId: story.authorId, status: 'open' };
  const { mime, size, durationMs, storageKey } = story.file || {};
  const report =
    (await Report.findOne(key)) ||
    (await Report.create({
      ...key,
      reason: body.reason,
      note,
      evidence: [
        {
          senderId: story.authorId,
          type: story.type,
          text: story.text,
          createdAt: story.createdAt,
          attachment: story.file ? { kind: story.type, mime, size, name: null, durationMs, storageKey } : null,
        },
      ],
    }));
  if (body.block === true) await service.setBlocked(userId, story.authorId, true);
  return { report: { id: String(report._id), status: report.status } };
};

// ---- staff side

const personDto = (u, id) => ({
  id: String(u?._id || id),
  phone: u?.sipUsername || null,
  name: u?.displayName || u?.sipUsername || 'Deleted account',
  suspendedUntil: u?.messagingSuspendedUntil && u.messagingSuspendedUntil > new Date() ? u.messagingSuspendedUntil : null,
});

const usersById = async (ids) => {
  const users = await AppUser.find(
    { _id: { $in: ids.filter(Boolean) } },
    { sipUsername: 1, displayName: 1, messagingSuspendedUntil: 1 }
  ).lean();
  return new Map(users.map((u) => [String(u._id), u]));
};

const summaryDto = (r, users, openAgainst) => ({
  id: String(r._id),
  kind: r.kind,
  reason: r.reason,
  note: r.note,
  status: r.status,
  createdAt: r.createdAt,
  resolvedAt: r.resolvedAt,
  resolvedBy: r.resolvedBy,
  resolution: r.resolution,
  groupTitle: r.groupTitle,
  reporter: personDto(users.get(String(r.reporterId)), r.reporterId),
  reported: r.reportedUserId ? personDto(users.get(String(r.reportedUserId)), r.reportedUserId) : null,
  openReportsAgainst: r.reportedUserId ? openAgainst.get(String(r.reportedUserId)) || 0 : 0,
  evidenceCount: r.evidence.length,
});

const listReports = async ({ status = 'open', page = 1 } = {}) => {
  const statuses = status === 'closed' ? ['dismissed', 'actioned'] : ['open'];
  const n = Math.max(1, Math.min(1000, parseInt(page, 10) || 1));
  const PAGE = 25;
  const filter = { status: { $in: statuses } };
  const [list, total] = await Promise.all([
    Report.find(filter).sort({ createdAt: status === 'closed' ? -1 : 1 }).skip((n - 1) * PAGE).limit(PAGE).lean(),
    Report.countDocuments(filter),
  ]);
  const users = await usersById(list.flatMap((r) => [r.reporterId, r.reportedUserId]));
  const reported = [...new Set(list.map((r) => r.reportedUserId).filter(Boolean).map(String))];
  const counts = await Report.aggregate([
    { $match: { status: 'open', reportedUserId: { $in: reported.map((id) => new mongoose.Types.ObjectId(id)) } } },
    { $group: { _id: '$reportedUserId', n: { $sum: 1 } } },
  ]);
  const openAgainst = new Map(counts.map((c) => [String(c._id), c.n]));
  return { reports: list.map((r) => summaryDto(r, users, openAgainst)), total, page: n, pageSize: PAGE };
};

const NOT_FOUND = () => new MessagingError(404, 'Report not found.', 'NOT_FOUND');

const loadReport = async (id) => {
  if (!isId(String(id))) throw NOT_FOUND();
  const r = await Report.findById(id).lean();
  if (!r) throw NOT_FOUND();
  return r;
};

const getReport = async (id) => {
  const r = await loadReport(id);
  const users = await usersById([r.reporterId, r.reportedUserId, ...r.evidence.map((e) => e.senderId)]);
  const openAgainst = new Map();
  if (r.reportedUserId) {
    openAgainst.set(String(r.reportedUserId), await Report.countDocuments({ status: 'open', reportedUserId: r.reportedUserId }));
  }
  return {
    report: {
      ...summaryDto(r, users, openAgainst),
      evidence: r.evidence.map((e, i) => ({
        index: i,
        seq: e.seq,
        sender: personDto(users.get(String(e.senderId)), e.senderId),
        type: e.type,
        text: e.text,
        createdAt: e.createdAt,
        // The storage key stays on the server; staff fetch the file by index.
        attachment: e.attachment
          ? { kind: e.attachment.kind, mime: e.attachment.mime, size: e.attachment.size, name: e.attachment.name, durationMs: e.attachment.durationMs }
          : null,
      })),
    },
  };
};

// The file of one piece of evidence: { path, mime, name }.
const evidenceFile = async (id, index) => {
  const r = await loadReport(id);
  const i = Number.parseInt(index, 10);
  const e = Number.isInteger(i) ? r.evidence[i] : null;
  if (!e?.attachment?.storageKey) throw new MessagingError(404, 'File not found.', 'NOT_FOUND');
  return { path: storage.pathFor(e.attachment.storageKey), mime: e.attachment.mime, name: e.attachment.name };
};

const close = async (id, staffName, status, resolution) => {
  const r = await Report.findOneAndUpdate(
    { _id: id, status: 'open' },
    { $set: { status, resolvedAt: new Date(), resolvedBy: staffName, resolution } },
    { new: true }
  ).lean();
  if (!r) {
    await loadReport(id);
    throw new MessagingError(409, 'This report has already been closed.', 'CLOSED');
  }
  return r;
};

const dismissReport = async (id, staffName, note) => {
  const before = await loadReport(id);
  const r = await close(before._id, staffName, 'dismissed', { action: 'dismissed', note: cleanNote(note) });
  return { before, report: r };
};

// Suspends sending for days (7 or 30), or with no end date (0).
const SUSPEND_DAYS = [7, 30, 0];
const suspendFromReport = async (id, staffName, days, note) => {
  if (!SUSPEND_DAYS.includes(days)) throw new MessagingError(400, 'days must be 7, 30 or 0 (no end date).', 'BAD_INPUT');
  const before = await loadReport(id);
  if (!before.reportedUserId) throw new MessagingError(400, 'A group report has no one person to suspend.', 'BAD_INPUT');
  if (before.status !== 'open') throw new MessagingError(409, 'This report has already been closed.', 'CLOSED');
  const until = days ? new Date(Date.now() + days * DAY_MS) : new Date(Date.UTC(service.FOREVER_YEAR, 11, 31));
  const r = await close(before._id, staffName, 'actioned', { action: 'suspended', until, note: cleanNote(note) });
  await AppUser.updateOne({ _id: before.reportedUserId }, { $set: { messagingSuspendedUntil: until } });
  return { before, report: r, userId: String(before.reportedUserId), until };
};

const liftSuspension = async (userId) => {
  if (!isId(String(userId))) throw new MessagingError(404, 'User not found.', 'NOT_FOUND');
  const u = await AppUser.findById(userId, { messagingSuspendedUntil: 1 }).lean();
  if (!u) throw new MessagingError(404, 'User not found.', 'NOT_FOUND');
  await AppUser.updateOne({ _id: userId }, { $unset: { messagingSuspendedUntil: 1 } });
  return { before: u.messagingSuspendedUntil || null };
};

// Deletes closed reports older than the retention period, and any file kept
// only for them. Returns how many reports were deleted.
const purgeClosedReports = async (now = Date.now()) => {
  const cutoff = new Date(now - Report.RETENTION_DAYS * DAY_MS);
  const old = await Report.find({ status: { $ne: 'open' }, resolvedAt: { $lt: cutoff } }, { evidence: 1 }).lean();
  if (!old.length) return 0;
  await Report.deleteMany({ _id: { $in: old.map((r) => r._id) } });
  const keys = new Set(old.flatMap((r) => r.evidence.map((e) => e.attachment?.storageKey).filter(Boolean)));
  for (const key of keys) {
    if (await Attachment.exists({ storageKey: key })) continue;
    if (await Story.exists({ 'file.storageKey': key })) continue;
    if (await Report.exists({ 'evidence.attachment.storageKey': key })) continue;
    storage.remove(key);
  }
  return old.length;
};

const startReportPurgeJob = (intervalMs = DAY_MS) => {
  const tick = () => purgeClosedReports().catch((err) => console.error('Report purge failed:', err.name));
  const timer = setInterval(tick, intervalMs);
  timer.unref();
  setTimeout(tick, 60 * 1000).unref();
  return timer;
};

module.exports = {
  createReport,
  createStoryReport,
  listReports,
  getReport,
  evidenceFile,
  dismissReport,
  suspendFromReport,
  liftSuspension,
  purgeClosedReports,
  startReportPurgeJob,
  SUSPEND_DAYS,
};
