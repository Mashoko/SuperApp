const mongoose = require('mongoose');
const AppUser = require('../models/app_user.model');
const Conversation = require('./models/conversation.model');
const Message = require('./models/message.model');
const Attachment = require('./models/attachment.model');
const hub = require('./hub');
const push = require('./push');
const storage = require('./storage');
const media = require('./media');
const privacy = require('./privacy');
const Report = require('./models/report.model');
const { canonicalUsername } = require('../lib/phone');

class MessagingError extends Error {
  constructor(status, message, code) {
    super(message);
    this.status = status;
    this.code = code;
  }
}

const NOT_FOUND = () => new MessagingError(404, 'Conversation not found.', 'NOT_FOUND');
const PAGE_MAX = 100;
const MAX_MATCH = 500;
const CLIENT_ID = /^[A-Za-z0-9_-]{8,64}$/;

const isId = (v) => typeof v === 'string' && mongoose.isValidObjectId(v) && /^[a-f0-9]{24}$/i.test(v);

// A user as others see them. Online status and last seen only when the
// privacy rules let this viewer see them (visible).
const publicUser = (u, visible) => ({
  id: String(u._id),
  phone: u.sipUsername,
  displayName: u.displayName || null,
  online: visible ? hub.isOnline(u._id) : false,
  lastSeenAt: visible ? u.lastSeenAt || null : null,
});

// File details for members of the conversation, with a fresh signed URL.
const attachmentDto = (a) => {
  if (!a) return null;
  const { url, expiresAt } = storage.signedPath(a._id);
  return {
    id: String(a._id),
    kind: a.kind,
    mime: a.mime,
    size: a.size,
    name: a.name || null,
    width: a.width ?? null,
    height: a.height ?? null,
    durationMs: a.durationMs ?? null,
    url,
    urlExpiresAt: expiresAt,
  };
};

const hiddenFrom = (m, viewerId) => !!viewerId && (m.hiddenFor || []).some((id) => String(id) === String(viewerId));

// A message as viewerId sees it. One they deleted for themselves is only a
// stub, so paging and seq order still work but nothing of it is shown.
const messageDto = (m, attachment = null, viewerId = null) => {
  const base = { id: String(m._id), conversationId: String(m.conversationId), seq: m.seq, rev: m.rev || 0 };
  if (hiddenFrom(m, viewerId)) return { ...base, hidden: true };
  const deleted = !!m.deletedAt;
  return {
    ...base,
    senderId: String(m.senderId),
    clientId: m.clientId,
    type: m.type,
    text: deleted ? null : m.text ?? null,
    replyToSeq: m.replyToSeq ?? null,
    attachment: deleted ? null : attachmentDto(attachment),
    forwarded: !!m.forwarded,
    story: m.story && !deleted ? { id: String(m.story.id), type: m.story.type, reaction: !!m.story.reaction } : null,
    editedAt: deleted ? null : m.editedAt || null,
    deleted,
    reactions: deleted ? [] : (m.reactions || []).map((r) => ({ userId: String(r.userId), emoji: r.emoji })),
    system: m.system
      ? {
          action: m.system.action,
          actorId: m.system.actorId ? String(m.system.actorId) : null,
          targetIds: (m.system.targetIds || []).map(String),
          title: m.system.title ?? null,
        }
      : null,
    createdAt: m.createdAt,
  };
};

// messageDto for a list, loading the attachments in one query.
const messageDtos = async (messages, viewerId = null) => {
  const ids = messages.map((m) => m.attachmentId).filter(Boolean);
  const byId = new Map();
  if (ids.length) {
    for (const a of await Attachment.find({ _id: { $in: ids } })) byId.set(String(a._id), a);
  }
  return messages.map((m) => messageDto(m, m.attachmentId ? byId.get(String(m.attachmentId)) : null, viewerId));
};

const memberOf = (conv, userId) => conv.members.find((m) => String(m.userId) === String(userId));

// Conversation as one member sees it.
const fromSeqOf = (conv, userId) => memberOf(conv, userId)?.fromSeq || 0;

// conv as userId sees it. view is privacy.viewFor(userId, usersById).
const conversationDto = (conv, userId, usersById, view) => {
  const me = memberOf(conv, userId);
  const others = conv.members.filter((m) => String(m.userId) !== String(userId));
  const group = conv.type === 'group';
  const peerMember = group ? null : others[0];
  const peer = peerMember ? usersById.get(String(peerMember.userId)) : null;
  // In a group a message counts as delivered (or read) once every other member has it.
  const minOf = (key) => (others.length ? Math.min(...others.map((m) => m[key] || 0)) : 0);
  // A message this user sent after being blocked is theirs alone to see.
  const own = me?.lastOwn?.seq > (conv.lastMessage?.seq || 0) ? me.lastOwn : null;
  // Blue ticks need both people to share read receipts. Read never shows
  // past delivered, so a chat marked read on the server side never shows as
  // read to someone it was not delivered to.
  // Ticks in a one-to-one chat never go past the last message both people can
  // see: messages sent to someone who blocked the sender stay at one tick.
  const shared = conv.lastMessage?.seq || 0;
  const peerDelivered = peerMember ? Math.min(peerMember.deliveredSeq || 0, shared) : 0;
  const peerRead =
    peerMember && view.reads(peerMember.userId) ? Math.min(peerMember.readSeq || 0, peerDelivered) : 0;
  return {
    id: String(conv._id),
    type: conv.type,
    title: group ? conv.title : null,
    myRole: group ? me?.role || 'member' : null,
    members: group
      ? conv.members.map((m) => {
          const u = usersById.get(String(m.userId));
          return {
            ...(u
              ? publicUser(u, view.presence(m.userId))
              : { id: String(m.userId), phone: '', displayName: null, online: false, lastSeenAt: null }),
            role: m.role || 'member',
            deliveredSeq: m.deliveredSeq || 0,
            readSeq: m.readSeq || 0,
          };
        })
      : undefined,
    peer: peer ? publicUser(peer, view.presence(peer._id)) : null,
    // One-to-one chats: this user blocked the other person.
    blocked: peerMember ? view.blockedByMe(peerMember.userId) : false,
    lastSeq: conv.lastSeq,
    lastRev: conv.lastRev || 0,
    lastMessage: own
      ? { seq: own.seq, senderId: String(userId), type: own.type, preview: own.preview, at: own.at }
      : conv.lastMessage?.seq
      ? {
          seq: conv.lastMessage.seq,
          senderId: String(conv.lastMessage.senderId),
          type: conv.lastMessage.type,
          preview: conv.lastMessage.preview,
          at: conv.lastMessage.at,
          ...(conv.lastMessage.system?.action
            ? {
                system: {
                  action: conv.lastMessage.system.action,
                  actorId: conv.lastMessage.system.actorId || null,
                  targetIds: conv.lastMessage.system.targetIds || [],
                  title: conv.lastMessage.system.title || null,
                },
              }
            : {}),
        }
      : null,
    // Own messages advance readSeq on send, so this counts only others' messages.
    unread: Math.max(0, conv.lastSeq - (me?.readSeq || 0)),
    readSeq: me?.readSeq || 0,
    peerDeliveredSeq: group ? minOf('deliveredSeq') : peerDelivered,
    peerReadSeq: group ? minOf('readSeq') : peerRead,
    archived: !!me?.archived,
    pinnedAt: me?.pinnedAt || null,
    mutedUntil: me?.mutedUntil || null,
    lastActivityAt: own && own.at > conv.lastActivityAt ? own.at : conv.lastActivityAt,
  };
};

const usersFor = async (convs) => {
  const ids = new Set();
  for (const c of convs) for (const m of c.members) ids.add(String(m.userId));
  return privacy.loadUsers([...ids]);
};

// conv as userId sees it, privacy rules applied.
const dtoFor = async (conv, userId, users = null) => {
  const all = users || (await usersFor([conv]));
  return conversationDto(conv, userId, all, await privacy.viewFor(userId, all));
};

// The conversation, only when userId is a member. Anything else is "not found",
// so a caller cannot tell a conversation they are not in from one that does not exist.
const loadForMember = async (userId, conversationId) => {
  if (!isId(conversationId)) throw NOT_FOUND();
  const conv = await Conversation.findOne({ _id: conversationId, 'members.userId': userId });
  if (!conv) throw NOT_FOUND();
  return conv;
};

const listConversations = async (userId) => {
  const convs = await Conversation.find({ 'members.userId': userId }).sort({ lastActivityAt: -1 }).limit(500);
  const users = await usersFor(convs);
  const view = await privacy.viewFor(userId, users);
  return convs.map((c) => conversationDto(c, userId, users, view));
};

const getConversation = async (userId, conversationId) => {
  const conv = await loadForMember(userId, conversationId);
  return dtoFor(conv, userId);
};

// Finds or creates the direct conversation between userId and the user with this phone number.
const openDirect = async (userId, phone) => {
  if (typeof phone !== 'string' || !phone.trim() || phone.length > 32) {
    throw new MessagingError(400, 'A phone number is required.', 'BAD_INPUT');
  }
  const peer = await AppUser.findOne({ sipUsername: canonicalUsername(phone) });
  if (!peer) throw new MessagingError(404, 'No one with that number uses the app yet.', 'USER_NOT_FOUND');
  if (String(peer._id) === String(userId)) {
    throw new MessagingError(400, 'You cannot start a chat with yourself.', 'SELF');
  }
  const directKey = Conversation.directKeyFor(userId, peer._id);
  let conv = await Conversation.findOne({ directKey });
  if (!conv) {
    try {
      conv = await Conversation.create({
        type: 'direct',
        directKey,
        members: [{ userId }, { userId: peer._id }],
      });
    } catch (err) {
      // Both people opened the chat at the same moment: use the one that won.
      if (err.code !== 11000) throw err;
      conv = await Conversation.findOne({ directKey });
    }
  }
  return dtoFor(conv, userId);
};

const parseSeq = (v) => {
  if (v === undefined || v === null || v === '') return null;
  const n = Number(v);
  if (!Number.isInteger(n) || n < 0) throw new MessagingError(400, 'Invalid seq.', 'BAD_INPUT');
  return n;
};

// Newest page by default; `before` pages back, `after` syncs forward (oldest first).
const getMessages = async (userId, conversationId, { before, after, limit } = {}) => {
  const conv = await loadForMember(userId, conversationId);
  const b = parseSeq(before);
  const a = parseSeq(after);
  let n = parseSeq(limit) ?? 50;
  n = Math.min(Math.max(n, 1), PAGE_MAX);
  const from = fromSeqOf(conv, userId);
  const filter = { conversationId: conv._id };
  let messages;
  if (a !== null) {
    filter.seq = { $gt: Math.max(a, from) };
    messages = await Message.find(filter).sort({ seq: 1 }).limit(n);
  } else {
    filter.seq = { $gt: from };
    if (b !== null) filter.seq.$lt = b;
    messages = (await Message.find(filter).sort({ seq: -1 }).limit(n)).reverse();
  }
  // rev is read before the query, so a device that stores it never skips a change.
  return { messages: await messageDtos(messages, userId), hasMore: messages.length === n, rev: conv.lastRev || 0 };
};

// Messages changed (edited, deleted, reacted to, hidden) after rev `since`,
// oldest change first. Devices apply them to messages they already hold.
const getChanges = async (userId, conversationId, { since, limit } = {}) => {
  const conv = await loadForMember(userId, conversationId);
  const from = parseSeq(since) ?? 0;
  let n = parseSeq(limit) ?? 200;
  n = Math.min(Math.max(n, 1), 500);
  const messages = await Message.find({ conversationId: conv._id, rev: { $gt: from }, seq: { $gt: fromSeqOf(conv, userId) } })
    .sort({ rev: 1 })
    .limit(n);
  const hasMore = messages.length === n;
  const rev = hasMore ? messages[messages.length - 1].rev : Math.max(conv.lastRev || 0, from);
  return { messages: await messageDtos(messages, userId), hasMore, rev };
};

const clip = (text) => (text.length > 120 ? `${text.slice(0, 119)}…` : text);
const MEDIA_LABEL = { image: 'Photo', video: 'Video', voice: 'Voice message' };

// Conversation-list preview: the text, or a label for a file with its caption.
const previewOf = (type, text, attachment) => {
  const caption = text && text.trim() ? text.trim() : '';
  if (type === 'text') return clip(caption);
  if (type === 'file') return clip(caption ? `${attachment?.name || 'File'}: ${caption}` : attachment?.name || 'File');
  return clip(caption ? `${MEDIA_LABEL[type]}: ${caption}` : MEDIA_LABEL[type]);
};

const MESSAGE_TYPES = ['text', 'image', 'video', 'voice', 'file'];

// Stores a message (text, or a file with an optional caption) and sends it to
// every member's open sockets. Idempotent on (sender, clientId).
// Returns { message, created }.
// `internal` holds server-set fields (forwarded, story) that clients cannot send.
const FOREVER_YEAR = 9999;
const DATE_FORMAT = new Intl.DateTimeFormat('en-GB', { day: 'numeric', month: 'short', year: 'numeric', timeZone: 'Africa/Harare' });

// Staff can suspend a reported user's sending. Reading stays open.
const assertCanSend = async (userId) => {
  const u = await AppUser.findById(userId, { messagingSuspendedUntil: 1 }).lean();
  const until = u?.messagingSuspendedUntil;
  if (!until || until <= new Date()) return;
  throw new MessagingError(
    403,
    until.getUTCFullYear() >= FOREVER_YEAR
      ? 'Your Messages account is suspended. You can still read your chats.'
      : `Your Messages account is suspended until ${DATE_FORMAT.format(until)}. You can still read your chats.`,
    'SUSPENDED'
  );
};

const sendMessage = async (userId, conversationId, { clientId, text, replyToSeq, type = 'text', attachmentId } = {}, internal = {}) => {
  if (typeof clientId !== 'string' || !CLIENT_ID.test(clientId)) {
    throw new MessagingError(400, 'Invalid clientId.', 'BAD_INPUT');
  }
  if (!MESSAGE_TYPES.includes(type)) throw new MessagingError(400, 'Unknown message type.', 'BAD_INPUT');
  if (text !== undefined && text !== null && typeof text !== 'string') {
    throw new MessagingError(400, 'Message text must be text.', 'BAD_INPUT');
  }
  const body = typeof text === 'string' ? text : '';
  if (type === 'text' && !body.trim()) {
    throw new MessagingError(400, 'Message text is required.', 'BAD_INPUT');
  }
  if (body.length > Message.MAX_TEXT) {
    throw new MessagingError(400, `Messages can be at most ${Message.MAX_TEXT} characters.`, 'TOO_LONG');
  }
  if (type !== 'text' && !isId(attachmentId)) {
    throw new MessagingError(400, 'attachmentId is required for files.', 'BAD_INPUT');
  }
  const reply = parseSeq(replyToSeq);
  const conv = await loadForMember(userId, conversationId);
  await assertCanSend(userId);
  // One-to-one chats: you cannot message someone you blocked, and a message to
  // someone who blocked you reaches only your own devices (one tick, never
  // delivered), so they are not told.
  const peerId = conv.type === 'direct' ? conv.members.find((m) => String(m.userId) !== String(userId))?.userId : null;
  let hiddenFrom = null;
  if (peerId) {
    const pair = await privacy.loadUsers([userId, peerId]);
    const peerUser = pair.get(String(peerId));
    if (privacy.hasBlocked(pair.get(String(userId)), peerId)) {
      throw new MessagingError(403, `Unblock ${nameOf(peerUser)} to send a message.`, 'BLOCKED');
    }
    if (privacy.hasBlocked(peerUser, userId)) hiddenFrom = peerId;
  }

  const existing = await Message.findOne({ senderId: userId, clientId });
  if (existing) {
    if (String(existing.conversationId) !== String(conv._id)) {
      throw new MessagingError(409, 'clientId already used.', 'CLIENT_ID_REUSED');
    }
    const [dto] = await messageDtos([existing], userId);
    return { message: dto, created: false };
  }
  if (reply !== null && (reply < 1 || reply > conv.lastSeq)) {
    throw new MessagingError(400, 'The message being replied to does not exist.', 'BAD_INPUT');
  }

  // The file must be the sender's own upload to this conversation, of the
  // matching kind, and not already used by another message.
  let attachment = null;
  if (type !== 'text') {
    attachment = await Attachment.findOneAndUpdate(
      {
        _id: attachmentId,
        uploaderId: userId,
        conversationId: conv._id,
        kind: type,
        $or: [{ claimedBy: null }, { claimedBy: clientId }],
      },
      { $set: { claimedBy: clientId } },
      { new: true }
    );
    if (!attachment) throw new MessagingError(400, 'That file cannot be sent in this chat.', 'BAD_ATTACHMENT');
  }

  const now = new Date();
  // Atomic seq allocation keeps order consistent under concurrent sends.
  const updated = await Conversation.findOneAndUpdate(
    { _id: conv._id, 'members.userId': userId },
    { $inc: { lastSeq: 1, lastRev: 1 } },
    { new: true, projection: { lastSeq: 1, lastRev: 1 } }
  );
  if (!updated) throw NOT_FOUND();
  const seq = updated.lastSeq;

  let msg;
  try {
    msg = await Message.create({
      conversationId: conv._id,
      seq,
      senderId: userId,
      clientId,
      type,
      text: body.trim() ? body : null,
      replyToSeq: reply,
      attachmentId: attachment ? attachment._id : null,
      forwarded: internal.forwarded === true,
      story: internal.story,
      hiddenFor: hiddenFrom ? [hiddenFrom] : [],
      rev: updated.lastRev,
    });
  } catch (err) {
    // A concurrent retry of the same send won the race. The seq allocated here
    // is left unused; clients sync by "seq greater than", so a gap is harmless.
    if (err.code === 11000) {
      const winner = await Message.findOne({ senderId: userId, clientId });
      if (winner) return { message: (await messageDtos([winner], userId))[0], created: false };
    }
    throw err;
  }

  const preview = internal.story?.reaction ? `Reacted ${body} to a story` : previewOf(type, body, attachment);
  const meFilter = { 'me.userId': new mongoose.Types.ObjectId(String(userId)) };
  if (hiddenFrom) {
    // Only the sender sees it: the chat's shared last message, activity time
    // and unread count stay as they were for the person who blocked them.
    // Their readSeq moves past it so it never counts as unread; read never
    // shows past delivered (see conversationDto), so no blue ticks result.
    await Conversation.updateOne(
      { _id: conv._id },
      {
        $set: { 'members.$[me].lastOwn': { seq, type, preview, at: now }, 'members.$[me].sent': true },
        $max: { 'members.$[me].readSeq': seq, 'members.$[me].deliveredSeq': seq, 'members.$[peer].readSeq': seq },
      },
      { arrayFilters: [meFilter, { 'peer.userId': hiddenFrom }] }
    );
    const dto = messageDto(msg, attachment);
    hub.emitToUser(userId, { type: 'message', message: dto });
    return { message: dto, created: true };
  }

  // The sender has read everything up to their own message. $max keeps a later
  // concurrent update from being undone, and seq order keeps lastMessage current.
  await Conversation.updateOne(
    { _id: conv._id, $or: [{ 'lastMessage.seq': { $lt: seq } }, { lastMessage: null }] },
    { $set: { lastMessage: { seq, senderId: userId, type, preview, at: now }, lastActivityAt: now } }
  );
  await Conversation.updateOne(
    { _id: conv._id },
    {
      $max: { 'members.$[me].readSeq': seq, 'members.$[me].deliveredSeq': seq },
      ...(peerId ? { $set: { 'members.$[me].sent': true } } : {}),
    },
    { arrayFilters: [meFilter] }
  );
  // Archived chats come back when a new message arrives.
  await Conversation.updateOne({ _id: conv._id }, { $set: { 'members.$[].archived': false } });

  const dto = messageDto(msg, attachment);
  hub.emitToUsers(conv.members.map((m) => m.userId), { type: 'message', message: dto });
  push.notifyMessage(conv, msg);
  return { message: dto, created: true };
};

// Records that userId's devices received (or read) everything up to seq.
// Never moves backwards. Read implies delivered.
const markReceipt = async (userId, conversationId, kind, seq) => {
  if (kind !== 'delivered' && kind !== 'read') throw new MessagingError(400, 'Invalid receipt.', 'BAD_INPUT');
  const n = parseSeq(seq);
  if (n === null) throw new MessagingError(400, 'seq is required.', 'BAD_INPUT');
  const conv = await loadForMember(userId, conversationId);
  const upTo = Math.min(n, conv.lastSeq);
  const inc = { 'members.$[me].deliveredSeq': upTo };
  if (kind === 'read') inc['members.$[me].readSeq'] = upTo;
  const updated = await Conversation.findOneAndUpdate(
    { _id: conv._id },
    { $max: inc },
    { new: true, arrayFilters: [{ 'me.userId': new mongoose.Types.ObjectId(String(userId)) }] }
  );
  const me = memberOf(updated, userId);
  const event = {
    type: 'receipt',
    conversationId: String(conv._id),
    userId: String(userId),
    deliveredSeq: me.deliveredSeq,
    readSeq: me.readSeq,
  };
  if (conv.type === 'direct') {
    // The other person sees "read" only when both share read receipts.
    const peer = updated.members.find((m) => String(m.userId) !== String(userId));
    hub.emitToUser(userId, event);
    if (peer) {
      const users = await privacy.loadUsers([userId, peer.userId]);
      const view = await privacy.viewFor(userId, users);
      if (!view.blocked(peer.userId)) {
        hub.emitToUser(peer.userId, view.reads(peer.userId) ? event : { ...event, readSeq: 0 });
      }
    }
    return event;
  }
  hub.emitToUsers(updated.members.map((m) => m.userId), event);
  return event;
};

// ---- actions on messages: edit, delete, hide, react, forward

const EDIT_WINDOW_MS = 15 * 60 * 1000;
const DELETE_WINDOW_MS = 48 * 60 * 60 * 1000;
const MAX_FORWARD = 5;
const DELETED_PREVIEW = 'This message was deleted';
const MSG_NOT_FOUND = () => new MessagingError(404, 'Message not found.', 'NOT_FOUND');

const nextRev = async (convId) => {
  const c = await Conversation.findOneAndUpdate({ _id: convId }, { $inc: { lastRev: 1 } }, { new: true, projection: { lastRev: 1 } });
  return c.lastRev;
};

// The message at seq, if userId is a member and has not deleted it for themselves.
const loadMessage = async (userId, conversationId, seq) => {
  const conv = await loadForMember(userId, conversationId);
  const n = parseSeq(seq);
  if (n === null || n < 1 || n <= fromSeqOf(conv, userId)) throw MSG_NOT_FOUND();
  const msg = await Message.findOne({ conversationId: conv._id, seq: n });
  if (!msg || hiddenFrom(msg, userId)) throw MSG_NOT_FOUND();
  return { conv, msg };
};

// One-to-one chats where either person blocked the other take no edits or
// reactions: they would reach the person who blocked.
const assertNotBlocked = async (conv, userId) => {
  if (conv.type !== 'direct') return;
  const peer = conv.members.find((m) => String(m.userId) !== String(userId));
  if (!peer) return;
  const users = await privacy.loadUsers([userId, peer.userId]);
  if (privacy.hasBlocked(users.get(String(userId)), peer.userId) || privacy.hasBlocked(users.get(String(peer.userId)), userId)) {
    throw new MessagingError(403, "You can't do that in this chat.", 'BLOCKED');
  }
};

// Sends the changed message to each member as they see it.
const emitUpdate = (conv, msg, attachment, onlyUserId = null) => {
  const ids = onlyUserId ? [onlyUserId] : conv.members.map((m) => m.userId);
  for (const id of new Set(ids.map(String))) hub.emitToUser(id, { type: 'update', message: messageDto(msg, attachment, id) });
};

const setPreviewIfLast = async (conv, seq, preview) => {
  await Conversation.updateOne({ _id: conv._id, 'lastMessage.seq': seq }, { $set: { 'lastMessage.preview': preview } });
};

// Edits the text (or caption) of one's own message, within 15 minutes of sending.
const NOT_CHANGEABLE = () => new MessagingError(400, 'This message cannot be changed.', 'BAD_INPUT');

const editMessage = async (userId, conversationId, seq, text) => {
  const { conv, msg } = await loadMessage(userId, conversationId, seq);
  if (msg.type === 'system' || msg.story?.reaction) throw NOT_CHANGEABLE();
  if (String(msg.senderId) !== String(userId)) throw new MessagingError(403, 'You can only edit your own messages.', 'FORBIDDEN');
  await assertNotBlocked(conv, userId);
  if (msg.deletedAt) throw new MessagingError(400, 'This message was deleted.', 'DELETED');
  if (Date.now() - msg.createdAt.getTime() > EDIT_WINDOW_MS) {
    throw new MessagingError(403, 'Messages can only be edited for 15 minutes after sending.', 'EDIT_WINDOW');
  }
  if (typeof text !== 'string') throw new MessagingError(400, 'Message text must be text.', 'BAD_INPUT');
  if (text.length > Message.MAX_TEXT) {
    throw new MessagingError(400, `Messages can be at most ${Message.MAX_TEXT} characters.`, 'TOO_LONG');
  }
  if (msg.type === 'text' && !text.trim()) throw new MessagingError(400, 'Message text is required.', 'BAD_INPUT');
  const body = text.trim() ? text : null;
  const attachment = msg.attachmentId ? await Attachment.findById(msg.attachmentId) : null;
  if ((msg.text ?? null) === body) return messageDto(msg, attachment, userId);
  const rev = await nextRev(conv._id);
  const updated = await Message.findOneAndUpdate(
    { _id: msg._id, deletedAt: null },
    { $set: { text: body, editedAt: new Date(), rev } },
    { new: true }
  );
  if (!updated) throw new MessagingError(400, 'This message was deleted.', 'DELETED');
  await setPreviewIfLast(conv, updated.seq, previewOf(updated.type, body || '', attachment));
  emitUpdate(conv, updated, attachment);
  return messageDto(updated, attachment, userId);
};

// Removes a stored file once no attachment record points at it any more
// (forwarded copies share the bytes).
// A file is erased once no message uses it and no report keeps it as evidence.
const releaseAttachment = async (attachmentId) => {
  const a = await Attachment.findByIdAndDelete(attachmentId);
  if (!a) return;
  if (await Attachment.exists({ storageKey: a.storageKey })) return;
  if (await Report.exists({ 'evidence.attachment.storageKey': a.storageKey })) return;
  storage.remove(a.storageKey);
};

// "Delete for everyone": the sender erases the text and file of their message,
// within 48 hours. A tombstone keeps its seq.
const deleteForEveryone = async (userId, conversationId, seq) => {
  const { conv, msg } = await loadMessage(userId, conversationId, seq);
  if (msg.type === 'system') throw NOT_CHANGEABLE();
  if (String(msg.senderId) !== String(userId)) {
    throw new MessagingError(403, 'You can only delete your own messages for everyone.', 'FORBIDDEN');
  }
  if (msg.deletedAt) return messageDto(msg, null, userId);
  if (Date.now() - msg.createdAt.getTime() > DELETE_WINDOW_MS) {
    throw new MessagingError(403, 'Messages can only be deleted for everyone within 48 hours.', 'DELETE_WINDOW');
  }
  const rev = await nextRev(conv._id);
  const updated = await Message.findOneAndUpdate(
    { _id: msg._id, deletedAt: null },
    { $set: { deletedAt: new Date(), text: null, attachmentId: null, editedAt: null, rev }, $unset: { reactions: 1 } },
    { new: true }
  );
  if (!updated) return messageDto(await Message.findById(msg._id), null, userId);
  if (msg.attachmentId) await releaseAttachment(msg.attachmentId);
  await setPreviewIfLast(conv, updated.seq, DELETED_PREVIEW);
  emitUpdate(conv, updated, null);
  return messageDto(updated, null, userId);
};

// "Delete for me": hides the message from userId's devices only.
const hideMessage = async (userId, conversationId, seq) => {
  const { conv, msg } = await loadMessage(userId, conversationId, seq);
  const rev = await nextRev(conv._id);
  const updated = await Message.findOneAndUpdate(
    { _id: msg._id },
    { $addToSet: { hiddenFor: new mongoose.Types.ObjectId(String(userId)) }, $set: { rev } },
    { new: true }
  );
  emitUpdate(conv, updated, null, userId);
  return messageDto(updated, null, userId);
};

// Exactly one emoji: a flag, a keycap, or a pictograph with optional skin tone
// or variation selector, joined by ZWJ into one sequence (family, profession).
const PICTO = '\\p{Extended_Pictographic}(?:\\p{Emoji_Modifier}|\\ufe0f)?';
const EMOJI = new RegExp(`^(?:\\p{Regional_Indicator}{2}|[0-9#*]\\ufe0f?\\u20e3|${PICTO}(?:\\u200d${PICTO})*)$`, 'u');

// Sets userId's reaction on a message (one each); an empty emoji removes it.
const isEmoji = (v) => typeof v === 'string' && v.length <= 16 && EMOJI.test(v);

const reactToMessage = async (userId, conversationId, seq, emoji) => {
  const clear = emoji === null || emoji === undefined || emoji === '';
  if (!clear && !isEmoji(emoji)) {
    throw new MessagingError(400, 'A reaction must be a single emoji.', 'BAD_INPUT');
  }
  const { conv, msg } = await loadMessage(userId, conversationId, seq);
  if (msg.type === 'system') throw NOT_CHANGEABLE();
  if (msg.deletedAt) throw new MessagingError(400, 'This message was deleted.', 'DELETED');
  await assertNotBlocked(conv, userId);
  const me = new mongoose.Types.ObjectId(String(userId));
  const rev = await nextRev(conv._id);
  await Message.updateOne({ _id: msg._id }, { $pull: { reactions: { userId: me } } });
  const update = clear ? { $set: { rev } } : { $push: { reactions: { userId: me, emoji, at: new Date() } }, $set: { rev } };
  const updated = await Message.findOneAndUpdate({ _id: msg._id, deletedAt: null }, update, { new: true });
  if (!updated) throw new MessagingError(400, 'This message was deleted.', 'DELETED');
  const attachment = updated.attachmentId ? await Attachment.findById(updated.attachmentId) : null;
  emitUpdate(conv, updated, attachment);
  return messageDto(updated, attachment, userId);
};

// Sends a copy of a message to up to 5 chats the user is in. Files are not
// uploaded again: each target gets its own attachment record (so access stays
// per chat) that shares the stored bytes. Idempotent per target clientId.
const forwardMessage = async (userId, conversationId, seq, targets) => {
  if (!Array.isArray(targets) || targets.length < 1 || targets.length > MAX_FORWARD) {
    throw new MessagingError(400, `Forward to between 1 and ${MAX_FORWARD} chats.`, 'BAD_INPUT');
  }
  for (const t of targets) {
    if (!t || !isId(t.conversationId) || typeof t.clientId !== 'string' || !CLIENT_ID.test(t.clientId)) {
      throw new MessagingError(400, 'Each target needs a conversationId and clientId.', 'BAD_INPUT');
    }
  }
  if (new Set(targets.map((t) => t.conversationId)).size !== targets.length) {
    throw new MessagingError(400, 'Each chat can be chosen once.', 'BAD_INPUT');
  }
  const { msg } = await loadMessage(userId, conversationId, seq);
  if (msg.type === 'system') throw NOT_CHANGEABLE();
  if (msg.deletedAt) throw new MessagingError(400, 'This message was deleted.', 'DELETED');
  const source = msg.attachmentId ? await Attachment.findById(msg.attachmentId) : null;
  if (msg.type !== 'text' && !source) throw new MessagingError(400, 'This file is no longer available.', 'BAD_ATTACHMENT');
  // Check every target before sending anything.
  for (const t of targets) await loadForMember(userId, t.conversationId);

  const results = [];
  for (const t of targets) {
    const existing = await Message.findOne({ senderId: userId, clientId: t.clientId });
    if (existing) {
      if (String(existing.conversationId) !== t.conversationId) {
        throw new MessagingError(409, 'clientId already used.', 'CLIENT_ID_REUSED');
      }
      results.push((await messageDtos([existing], userId))[0]);
      continue;
    }
    let attachmentId;
    if (source) {
      const copy = await Attachment.create({
        conversationId: t.conversationId,
        uploaderId: userId,
        kind: source.kind,
        mime: source.mime,
        size: source.size,
        name: source.name,
        width: source.width,
        height: source.height,
        durationMs: source.durationMs,
        storageKey: source.storageKey,
      });
      attachmentId = String(copy._id);
    }
    const { message } = await sendMessage(
      userId,
      t.conversationId,
      { clientId: t.clientId, text: msg.text, type: msg.type, attachmentId },
      { forwarded: true }
    );
    results.push(message);
  }
  return results;
};

// ---- per-member chat settings: pin, archive, mute

const MAX_PINNED = 3;
const MUTE_FOREVER = new Date('9999-12-31T00:00:00Z');

const updateSettings = async (userId, conversationId, { pinned, archived, mutedUntil } = {}) => {
  const conv = await loadForMember(userId, conversationId);
  const set = {};
  if (pinned !== undefined) {
    if (typeof pinned !== 'boolean') throw new MessagingError(400, 'pinned must be true or false.', 'BAD_INPUT');
    if (pinned && !memberOf(conv, userId).pinnedAt) {
      const count = await Conversation.countDocuments({
        _id: { $ne: conv._id },
        members: { $elemMatch: { userId: new mongoose.Types.ObjectId(String(userId)), pinnedAt: { $ne: null } } },
      });
      if (count >= MAX_PINNED) throw new MessagingError(400, `You can pin up to ${MAX_PINNED} chats.`, 'PIN_LIMIT');
      set['members.$[me].pinnedAt'] = new Date();
    } else if (!pinned) {
      set['members.$[me].pinnedAt'] = null;
    }
  }
  if (archived !== undefined) {
    if (typeof archived !== 'boolean') throw new MessagingError(400, 'archived must be true or false.', 'BAD_INPUT');
    set['members.$[me].archived'] = archived;
  }
  if (mutedUntil !== undefined) {
    let until = null;
    if (mutedUntil === 'always') until = MUTE_FOREVER;
    else if (mutedUntil !== null) {
      until = new Date(mutedUntil);
      if (typeof mutedUntil !== 'string' || Number.isNaN(until.getTime()) || until.getTime() <= Date.now()) {
        throw new MessagingError(400, 'mutedUntil must be a future time, "always" or null.', 'BAD_INPUT');
      }
    }
    set['members.$[me].mutedUntil'] = until;
  }
  const updated = Object.keys(set).length
    ? await Conversation.findOneAndUpdate(
        { _id: conv._id },
        { $set: set },
        { new: true, arrayFilters: [{ 'me.userId': new mongoose.Types.ObjectId(String(userId)) }] }
      )
    : conv;
  const dto = await dtoFor(updated, userId);
  hub.emitToUser(userId, { type: 'conversation', conversation: dto });
  return dto;
};

// ---- search

const escapeRegex = (s) => s.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');

// Messages containing q in the chats userId belongs to, newest first.
const searchMessages = async (userId, q) => {
  const query = typeof q === 'string' ? q.trim() : '';
  if (query.length < 2 || query.length > 64) {
    throw new MessagingError(400, 'Search for 2 to 64 characters.', 'BAD_INPUT');
  }
  const convs = await Conversation.find({ 'members.userId': userId }, { _id: 1, members: 1 }).limit(500).lean();
  if (!convs.length) return [];
  const messages = await Message.find({
    $or: convs.map((c) => ({ conversationId: c._id, seq: { $gt: fromSeqOf(c, userId) } })),
    type: { $ne: 'system' },
    deletedAt: null,
    hiddenFor: { $ne: new mongoose.Types.ObjectId(String(userId)) },
    text: { $regex: escapeRegex(query), $options: 'i' },
  })
    .sort({ createdAt: -1 })
    .limit(40);
  return messageDtos(messages, userId);
};

// ---- groups

const nameOf = (u) => (u ? u.displayName || u.sipUsername : 'Someone');

const quoted = (t) => `"${t}"`;

// The chat-list wording of a group event, with names as they are now.
const systemPreview = (system, usersById) => {
  const actor = nameOf(usersById.get(String(system.actorId)));
  const names = (system.targetIds || []).map((id) => nameOf(usersById.get(String(id)))).join(', ');
  switch (system.action) {
    case 'created':
      return clip(`${actor} created the group ${quoted(system.title)}`);
    case 'added':
      return clip(`${actor} added ${names}`);
    case 'removed':
      return clip(`${actor} removed ${names}`);
    case 'left':
      return clip(`${actor} left`);
    case 'renamed':
      return clip(`${actor} renamed the group to ${quoted(system.title)}`);
    case 'promoted':
      return clip(`${actor} made ${names} an admin`);
    case 'demoted':
      return clip(`${actor} removed ${names} as admin`);
    default:
      return 'Group updated';
  }
};

const emitConversation = async (conv, userIds) => {
  const users = await usersFor([conv]);
  for (const id of new Set(userIds.map(String))) {
    if (memberOf(conv, id)) hub.emitToUser(id, { type: 'conversation', conversation: await dtoFor(conv, id, users) });
  }
};

// Posts a group event as a message from actorId, to everyone in the group now.
const postSystem = async (convId, actorId, system) => {
  const updated = await Conversation.findOneAndUpdate(
    { _id: convId },
    { $inc: { lastSeq: 1, lastRev: 1 } },
    { new: true, projection: { lastSeq: 1, lastRev: 1 } }
  );
  const seq = updated.lastSeq;
  const msg = await Message.create({
    conversationId: convId,
    seq,
    senderId: actorId,
    clientId: `sys-${require('crypto').randomBytes(12).toString('hex')}`,
    type: 'system',
    system,
    rev: updated.lastRev,
  });
  const ids = [system.actorId, ...(system.targetIds || [])].filter(Boolean).map(String);
  const users = await AppUser.find({ _id: { $in: ids } }, { sipUsername: 1, displayName: 1 }).lean();
  const usersById = new Map(users.map((u) => [String(u._id), u]));
  const now = new Date();
  await Conversation.updateOne(
    { _id: convId, $or: [{ 'lastMessage.seq': { $lt: seq } }, { lastMessage: null }] },
    {
      $set: {
        lastMessage: {
          seq,
          senderId: actorId,
          type: 'system',
          preview: systemPreview(system, usersById),
          at: now,
          system: {
            action: system.action,
            actorId: system.actorId ? String(system.actorId) : undefined,
            targetIds: (system.targetIds || []).map(String),
            title: system.title || undefined,
          },
        },
        lastActivityAt: now,
      },
    }
  );
  // The actor has seen their own event.
  await Conversation.updateOne(
    { _id: convId },
    { $max: { 'members.$[me].readSeq': seq, 'members.$[me].deliveredSeq': seq } },
    { arrayFilters: [{ 'me.userId': new mongoose.Types.ObjectId(String(actorId)) }] }
  );
  const conv = await Conversation.findById(convId);
  hub.emitToUsers(conv.members.map((m) => m.userId), { type: 'message', message: messageDto(msg) });
  return conv;
};

const cleanTitle = (title) => {
  const t = typeof title === 'string' ? title.trim().replace(/\s+/g, ' ') : '';
  if (!t || t.length > 64) throw new MessagingError(400, 'A group name needs 1 to 64 characters.', 'BAD_INPUT');
  return t;
};

// App users for these phone numbers (not the caller). Every number must belong to one.
const usersForPhones = async (userId, phones) => {
  if (!Array.isArray(phones) || phones.length < 1 || phones.length > Conversation.MAX_GROUP_MEMBERS) {
    throw new MessagingError(400, 'Choose at least one person.', 'BAD_INPUT');
  }
  const canonical = [
    ...new Set(phones.filter((p) => typeof p === 'string' && p.length <= 32).map(canonicalUsername)),
  ];
  const users = await AppUser.find({ sipUsername: { $in: canonical } }, privacy.USER_FIELDS).lean();
  const found = users.filter((u) => String(u._id) !== String(userId));
  const missing = canonical.filter((p) => !users.some((u) => u.sipUsername === p));
  if (missing.length) {
    throw new MessagingError(
      404,
      missing.length === 1 ? `${missing[0]} does not use the app yet.` : `${missing.length} of these numbers do not use the app yet.`,
      'USER_NOT_FOUND'
    );
  }
  if (!found.length) throw new MessagingError(400, 'Choose at least one other person.', 'BAD_INPUT');
  return found;
};

// Each person's "Who can add me to groups" setting, and blocks either way.
// Refuses the whole request, naming who cannot be added.
const assertCanAdd = async (userId, users) => {
  const adder = await AppUser.findById(userId, privacy.USER_FIELDS).lean();
  const needTies = users.some((u) => privacy.settingsOf(u).groupAdd === 'chats');
  const ties = needTies ? await privacy.directTies(userId) : new Map();
  const refused = users.filter((u) => {
    if (privacy.hasBlocked(u, userId) || privacy.hasBlocked(adder, u._id)) return true;
    return !privacy.shares(privacy.settingsOf(u).groupAdd, ties.get(String(u._id))?.theirs);
  });
  if (!refused.length) return;
  throw new MessagingError(
    403,
    refused.length === 1
      ? `${nameOf(refused[0])} can't be added. Message them first.`
      : `${refused.length} people can't be added: ${refused.map(nameOf).join(', ')}. Message them first.`,
    'CANT_ADD'
  );
};

const loadGroup = async (userId, conversationId, { admin = false } = {}) => {
  const conv = await loadForMember(userId, conversationId);
  if (conv.type !== 'group') throw new MessagingError(400, 'This is not a group.', 'NOT_GROUP');
  if (admin && memberOf(conv, userId).role !== 'admin') {
    throw new MessagingError(403, 'Only group admins can do that.', 'NOT_ADMIN');
  }
  return conv;
};

const createGroup = async (userId, { title, phones } = {}) => {
  const name = cleanTitle(title);
  await assertCanSend(userId);
  const users = await usersForPhones(userId, phones);
  await assertCanAdd(userId, users);
  if (users.length + 1 > Conversation.MAX_GROUP_MEMBERS) {
    throw new MessagingError(400, `Groups can have up to ${Conversation.MAX_GROUP_MEMBERS} people.`, 'TOO_MANY');
  }
  const conv = await Conversation.create({
    type: 'group',
    title: name,
    createdBy: userId,
    members: [{ userId, role: 'admin' }, ...users.map((u) => ({ userId: u._id }))],
  });
  const fresh = await postSystem(conv._id, userId, { action: 'created', actorId: userId, title: name });
  await emitConversation(fresh, fresh.members.map((m) => m.userId));
  return dtoFor(fresh, userId);
};

const renameGroup = async (userId, conversationId, title) => {
  const conv = await loadGroup(userId, conversationId, { admin: true });
  const name = cleanTitle(title);
  if (name === conv.title) return getConversation(userId, conversationId);
  await Conversation.updateOne({ _id: conv._id }, { $set: { title: name } });
  const fresh = await postSystem(conv._id, userId, { action: 'renamed', actorId: userId, title: name });
  await emitConversation(fresh, fresh.members.map((m) => m.userId));
  return await dtoFor(fresh, userId);
};

// New members see only what is sent from now on.
const addMembers = async (userId, conversationId, phones) => {
  const conv = await loadGroup(userId, conversationId, { admin: true });
  const users = (await usersForPhones(userId, phones)).filter((u) => !memberOf(conv, u._id));
  if (!users.length) throw new MessagingError(400, 'Everyone chosen is already in the group.', 'BAD_INPUT');
  await assertCanAdd(userId, users);
  if (conv.members.length + users.length > Conversation.MAX_GROUP_MEMBERS) {
    throw new MessagingError(400, `Groups can have up to ${Conversation.MAX_GROUP_MEMBERS} people.`, 'TOO_MANY');
  }
  const current = await Conversation.findById(conv._id, { lastSeq: 1 });
  const from = current.lastSeq;
  const ids = users.map((u) => u._id);
  const pushed = await Conversation.updateOne(
    { _id: conv._id, 'members.userId': { $nin: ids } },
    { $push: { members: { $each: ids.map((id) => ({ userId: id, fromSeq: from, deliveredSeq: from, readSeq: from })) } } }
  );
  if (!pushed.modifiedCount) throw new MessagingError(409, 'The group changed. Try again.', 'CONFLICT');
  const fresh = await postSystem(conv._id, userId, { action: 'added', actorId: userId, targetIds: ids });
  await emitConversation(fresh, fresh.members.map((m) => m.userId));
  return await dtoFor(fresh, userId);
};

// An admin removes someone, or anyone leaves (targetId is themselves). The
// person removed keeps what is on their phone; the server gives them nothing more.
const removeMember = async (userId, conversationId, targetId) => {
  const leaving = String(targetId) === String(userId);
  const conv = await loadGroup(userId, conversationId, { admin: !leaving });
  if (!isId(String(targetId)) || !memberOf(conv, targetId)) {
    throw new MessagingError(404, 'That person is not in this group.', 'NOT_FOUND');
  }
  const target = new mongoose.Types.ObjectId(String(targetId));
  // Posted while the person is still a member, so their phone gets the line
  // too ("Rudo removed you") before it is told they are out.
  await postSystem(
    conv._id,
    userId,
    leaving ? { action: 'left', actorId: userId } : { action: 'removed', actorId: userId, targetIds: [target] }
  );
  await Conversation.updateOne({ _id: conv._id }, { $pull: { members: { userId: target } } });
  let fresh = await Conversation.findById(conv._id);
  // A group always keeps an admin: the longest-standing member takes over.
  if (fresh.members.length && !fresh.members.some((m) => m.role === 'admin')) {
    await Conversation.updateOne(
      { _id: conv._id },
      { $set: { 'members.$[first].role': 'admin' } },
      { arrayFilters: [{ 'first.userId': fresh.members[0].userId }] }
    );
  }
  fresh = await Conversation.findById(conv._id);
  await emitConversation(fresh, fresh.members.map((m) => m.userId));
  hub.emitToUser(targetId, { type: 'removed', conversationId: String(conv._id) });
  return leaving ? null : await dtoFor(fresh, userId);
};

const setRole = async (userId, conversationId, targetId, role) => {
  if (role !== 'admin' && role !== 'member') throw new MessagingError(400, 'role must be admin or member.', 'BAD_INPUT');
  const conv = await loadGroup(userId, conversationId, { admin: true });
  const member = isId(String(targetId)) ? memberOf(conv, targetId) : null;
  if (!member) throw new MessagingError(404, 'That person is not in this group.', 'NOT_FOUND');
  if (member.role === role) return await dtoFor(conv, userId);
  if (role === 'member' && conv.members.filter((m) => m.role === 'admin').length === 1) {
    throw new MessagingError(400, 'A group needs at least one admin.', 'LAST_ADMIN');
  }
  const target = new mongoose.Types.ObjectId(String(targetId));
  await Conversation.updateOne({ _id: conv._id }, { $set: { 'members.$[t].role': role } }, { arrayFilters: [{ 't.userId': target }] });
  const fresh = await postSystem(conv._id, userId, {
    action: role === 'admin' ? 'promoted' : 'demoted',
    actorId: userId,
    targetIds: [target],
  });
  await emitConversation(fresh, fresh.members.map((m) => m.userId));
  return await dtoFor(fresh, userId);
};

// Checks an uploaded file (already on disk at tmpPath), strips its metadata
// and stores it for this conversation. Removes tmpPath in every case.
const createAttachment = async (userId, conversationId, kind, tmpPath, originalName) => {
  const fs = require('fs');
  try {
    const conv = await loadForMember(userId, conversationId);
    let info;
    try {
      info = media.prepare(kind, tmpPath, originalName);
    } catch (err) {
      if (err instanceof media.MediaError) throw new MessagingError(err.status, err.message, err.code);
      throw err;
    }
    const storageKey = storage.store(tmpPath);
    const a = await Attachment.create({
      conversationId: conv._id,
      uploaderId: userId,
      kind,
      mime: info.mime,
      size: info.size,
      name: kind === 'file' ? media.safeName(originalName) : null,
      width: info.width,
      height: info.height,
      durationMs: info.durationMs,
      storageKey,
    });
    return attachmentDto(a);
  } finally {
    fs.rm(tmpPath, { force: true }, () => {});
  }
};

// A fresh signed URL, for members of the file's conversation only.
const attachmentUrl = async (userId, attachmentId) => {
  if (!isId(attachmentId)) throw new MessagingError(404, 'File not found.', 'NOT_FOUND');
  const a = await Attachment.findById(attachmentId);
  if (!a) throw new MessagingError(404, 'File not found.', 'NOT_FOUND');
  let conv;
  try {
    conv = await loadForMember(userId, String(a.conversationId));
  } catch {
    throw new MessagingError(404, 'File not found.', 'NOT_FOUND');
  }
  // A member who joined a group later cannot fetch files sent before they joined.
  const from = fromSeqOf(conv, userId);
  if (from > 0 && String(a.uploaderId) !== String(userId)) {
    const msg = await Message.findOne({ conversationId: conv._id, attachmentId: a._id }, { seq: 1 });
    if (!msg || msg.seq <= from) throw new MessagingError(404, 'File not found.', 'NOT_FOUND');
  }
  return attachmentDto(a);
};

// Which of these phone numbers belong to app users. Used to show "on the app"
// contacts; returns only public profile fields.
const matchContacts = async (userId, phones) => {
  if (!Array.isArray(phones)) throw new MessagingError(400, 'phones must be a list.', 'BAD_INPUT');
  if (phones.length > MAX_MATCH) {
    throw new MessagingError(400, `Send at most ${MAX_MATCH} numbers at a time.`, 'TOO_MANY');
  }
  const canonical = [
    ...new Set(
      phones
        .filter((p) => typeof p === 'string' && p.length <= 32)
        .map(canonicalUsername)
        .filter((p) => /^\+\d{7,15}$/.test(p))
    ),
  ];
  if (canonical.length === 0) return [];
  const users = await AppUser.find({ sipUsername: { $in: canonical }, _id: { $ne: userId } }, privacy.USER_FIELDS).lean();
  const view = await privacy.viewFor(userId, new Map(users.map((u) => [String(u._id), u])));
  return users.map((u) => publicUser(u, view.presence(u._id)));
};

// Ids of everyone who shares a conversation with userId.
const contactIdsOf = async (userId) => {
  const convs = await Conversation.find({ 'members.userId': userId }, { 'members.userId': 1 }).lean();
  const ids = new Set();
  for (const c of convs) for (const m of c.members) if (String(m.userId) !== String(userId)) ids.add(String(m.userId));
  return [...ids];
};

// ---- privacy settings and blocking

const privacyDto = (u, blockedUsers) => ({
  settings: privacy.settingsOf(u),
  blocked: blockedUsers.map((b) => publicUser(b, false)),
});

const getPrivacy = async (userId) => {
  const u = await AppUser.findById(userId, privacy.USER_FIELDS).lean();
  const blocked = await AppUser.find({ _id: { $in: u?.messagingBlocked || [] } }, privacy.USER_FIELDS).lean();
  return privacyDto(u, blocked);
};

// Online/offline events for everyone userId shares a chat with, each told
// only what the privacy rules let them see (offline and no last seen otherwise).
const presenceEventsFor = async (userId, onlyIds = null) => {
  const ids = onlyIds || (await contactIdsOf(userId));
  if (!ids.length) return [];
  const users = await privacy.loadUsers([userId, ...ids]);
  const view = await privacy.viewFor(userId, users);
  const me = users.get(String(userId));
  return ids.map((id) => {
    const visible = view.presence(id);
    return {
      to: id,
      visible,
      event: {
        type: 'presence',
        userId: String(userId),
        online: visible ? hub.isOnline(userId) : false,
        lastSeenAt: visible ? me?.lastSeenAt || null : null,
      },
    };
  });
};

// Tells both people what they can now see of each other.
const refreshPresencePair = async (a, b) => {
  for (const [from, to] of [[a, b], [b, a]]) {
    for (const { event } of await presenceEventsFor(from, [String(to)])) hub.emitToUser(to, event);
  }
};

const updatePrivacy = async (userId, body = {}) => {
  const set = {};
  if (body.lastSeen !== undefined) {
    if (!privacy.LAST_SEEN.includes(body.lastSeen)) throw new MessagingError(400, 'lastSeen must be everyone, chats or nobody.', 'BAD_INPUT');
    set['messagingPrivacy.lastSeen'] = body.lastSeen;
  }
  if (body.readReceipts !== undefined) {
    if (typeof body.readReceipts !== 'boolean') throw new MessagingError(400, 'readReceipts must be true or false.', 'BAD_INPUT');
    set['messagingPrivacy.readReceipts'] = body.readReceipts;
  }
  if (body.groupAdd !== undefined) {
    if (!privacy.GROUP_ADD.includes(body.groupAdd)) throw new MessagingError(400, 'groupAdd must be everyone or chats.', 'BAD_INPUT');
    set['messagingPrivacy.groupAdd'] = body.groupAdd;
  }
  if (!Object.keys(set).length) throw new MessagingError(400, 'Nothing to change.', 'BAD_INPUT');
  await AppUser.updateOne({ _id: userId }, { $set: set });
  if (set['messagingPrivacy.lastSeen'] !== undefined) {
    // Everyone this user chats with learns at once what they may now see.
    for (const { to, event } of await presenceEventsFor(userId)) hub.emitToUser(to, event);
  }
  return getPrivacy(userId);
};

// The one-to-one chat between two people, if there is one.
const directBetween = (a, b) => Conversation.findOne({ directKey: Conversation.directKeyFor(a, b) });

const setBlocked = async (userId, targetId, block) => {
  if (!isId(String(targetId))) throw new MessagingError(404, 'User not found.', 'USER_NOT_FOUND');
  if (String(targetId) === String(userId)) throw new MessagingError(400, 'You cannot block yourself.', 'SELF');
  const target = await AppUser.exists({ _id: targetId });
  if (!target) throw new MessagingError(404, 'User not found.', 'USER_NOT_FOUND');
  const tid = new mongoose.Types.ObjectId(String(targetId));
  if (block) {
    const r = await AppUser.updateOne(
      { _id: userId, [`messagingBlocked.${privacy.MAX_BLOCKED - 1}`]: { $exists: false } },
      { $addToSet: { messagingBlocked: tid } }
    );
    if (!r.matchedCount) throw new MessagingError(400, `You can block up to ${privacy.MAX_BLOCKED} people.`, 'TOO_MANY');
  } else {
    await AppUser.updateOne({ _id: userId }, { $pull: { messagingBlocked: tid } });
  }
  await refreshPresencePair(userId, targetId);
  // The blocker's own devices update the chat (composer, menu).
  const conv = await directBetween(userId, targetId);
  if (conv) hub.emitToUser(userId, { type: 'conversation', conversation: await dtoFor(conv, userId) });
  // Stories appear or disappear on both sides.
  hub.emitToUsers([userId, targetId], { type: 'stories' });
  return getPrivacy(userId);
};

// Of recipientIds, those who should see userId typing: nobody on either side
// of a block.
const typingRecipients = async (userId, recipientIds) => {
  if (!recipientIds.length) return [];
  const users = await privacy.loadUsers([userId, ...recipientIds]);
  const me = users.get(String(userId));
  return recipientIds.filter((id) => !privacy.hasBlocked(me, id) && !privacy.hasBlocked(users.get(String(id)), userId));
};

module.exports = {
  MessagingError,
  CLIENT_ID,
  isEmoji,
  assertCanSend,
  loadMessage,
  loadForMember,
  fromSeqOf,
  memberOf,
  hiddenFrom,
  nameOf,
  FOREVER_YEAR,
  getPrivacy,
  updatePrivacy,
  setBlocked,
  presenceEventsFor,
  typingRecipients,
  isId,
  listConversations,
  getConversation,
  openDirect,
  getMessages,
  getChanges,
  sendMessage,
  editMessage,
  deleteForEveryone,
  hideMessage,
  reactToMessage,
  forwardMessage,
  updateSettings,
  searchMessages,
  createGroup,
  renameGroup,
  addMembers,
  removeMember,
  setRole,
  markReceipt,
  matchContacts,
  contactIdsOf,
  loadForMember,
  createAttachment,
  attachmentUrl,
};
