const mongoose = require('mongoose');
const AppUser = require('../models/app_user.model');
const Conversation = require('./models/conversation.model');
const Message = require('./models/message.model');
const Attachment = require('./models/attachment.model');
const hub = require('./hub');
const storage = require('./storage');
const media = require('./media');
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

const publicUser = (u) => ({
  id: String(u._id),
  phone: u.sipUsername,
  displayName: u.displayName || null,
  online: hub.isOnline(u._id),
  lastSeenAt: u.lastSeenAt || null,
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

const messageDto = (m, attachment = null) => ({
  id: String(m._id),
  conversationId: String(m.conversationId),
  seq: m.seq,
  senderId: String(m.senderId),
  clientId: m.clientId,
  type: m.type,
  text: m.text ?? null,
  replyToSeq: m.replyToSeq ?? null,
  attachment: attachmentDto(attachment),
  createdAt: m.createdAt,
});

// messageDto for a list, loading the attachments in one query.
const messageDtos = async (messages) => {
  const ids = messages.map((m) => m.attachmentId).filter(Boolean);
  const byId = new Map();
  if (ids.length) {
    for (const a of await Attachment.find({ _id: { $in: ids } })) byId.set(String(a._id), a);
  }
  return messages.map((m) => messageDto(m, m.attachmentId ? byId.get(String(m.attachmentId)) : null));
};

const memberOf = (conv, userId) => conv.members.find((m) => String(m.userId) === String(userId));

// Conversation as one member sees it.
const conversationDto = (conv, userId, usersById) => {
  const me = memberOf(conv, userId);
  const others = conv.members.filter((m) => String(m.userId) !== String(userId));
  const peerMember = others[0];
  const peer = peerMember ? usersById.get(String(peerMember.userId)) : null;
  return {
    id: String(conv._id),
    type: conv.type,
    peer: peer ? publicUser(peer) : null,
    lastSeq: conv.lastSeq,
    lastMessage: conv.lastMessage?.seq
      ? {
          seq: conv.lastMessage.seq,
          senderId: String(conv.lastMessage.senderId),
          type: conv.lastMessage.type,
          preview: conv.lastMessage.preview,
          at: conv.lastMessage.at,
        }
      : null,
    // Own messages advance readSeq on send, so this counts only others' messages.
    unread: Math.max(0, conv.lastSeq - (me?.readSeq || 0)),
    readSeq: me?.readSeq || 0,
    peerDeliveredSeq: peerMember?.deliveredSeq || 0,
    peerReadSeq: peerMember?.readSeq || 0,
    archived: !!me?.archived,
    pinnedAt: me?.pinnedAt || null,
    mutedUntil: me?.mutedUntil || null,
    lastActivityAt: conv.lastActivityAt,
  };
};

const usersFor = async (convs) => {
  const ids = new Set();
  for (const c of convs) for (const m of c.members) ids.add(String(m.userId));
  const users = await AppUser.find({ _id: { $in: [...ids] } }, { sipUsername: 1, displayName: 1, lastSeenAt: 1 }).lean();
  return new Map(users.map((u) => [String(u._id), u]));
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
  return convs.map((c) => conversationDto(c, userId, users));
};

const getConversation = async (userId, conversationId) => {
  const conv = await loadForMember(userId, conversationId);
  const users = await usersFor([conv]);
  return conversationDto(conv, userId, users);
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
  const users = await usersFor([conv]);
  return conversationDto(conv, userId, users);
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
  const filter = { conversationId: conv._id };
  let messages;
  if (a !== null) {
    filter.seq = { $gt: a };
    messages = await Message.find(filter).sort({ seq: 1 }).limit(n);
  } else {
    if (b !== null) filter.seq = { $lt: b };
    messages = (await Message.find(filter).sort({ seq: -1 }).limit(n)).reverse();
  }
  return { messages: await messageDtos(messages), hasMore: messages.length === n };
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
const sendMessage = async (userId, conversationId, { clientId, text, replyToSeq, type = 'text', attachmentId } = {}) => {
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

  const existing = await Message.findOne({ senderId: userId, clientId });
  if (existing) {
    if (String(existing.conversationId) !== String(conv._id)) {
      throw new MessagingError(409, 'clientId already used.', 'CLIENT_ID_REUSED');
    }
    const [dto] = await messageDtos([existing]);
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
    { $inc: { lastSeq: 1 } },
    { new: true, projection: { lastSeq: 1 } }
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
    });
  } catch (err) {
    // A concurrent retry of the same send won the race. The seq allocated here
    // is left unused; clients sync by "seq greater than", so a gap is harmless.
    if (err.code === 11000) {
      const winner = await Message.findOne({ senderId: userId, clientId });
      if (winner) return { message: (await messageDtos([winner]))[0], created: false };
    }
    throw err;
  }

  // The sender has read everything up to their own message. $max keeps a later
  // concurrent update from being undone, and seq order keeps lastMessage current.
  await Conversation.updateOne(
    { _id: conv._id, $or: [{ 'lastMessage.seq': { $lt: seq } }, { lastMessage: null }] },
    {
      $set: {
        lastMessage: { seq, senderId: userId, type, preview: previewOf(type, body, attachment), at: now },
        lastActivityAt: now,
      },
    }
  );
  await Conversation.updateOne(
    { _id: conv._id },
    { $max: { 'members.$[me].readSeq': seq, 'members.$[me].deliveredSeq': seq } },
    { arrayFilters: [{ 'me.userId': new mongoose.Types.ObjectId(String(userId)) }] }
  );
  // Archived chats come back when a new message arrives.
  await Conversation.updateOne({ _id: conv._id }, { $set: { 'members.$[].archived': false } });

  const dto = messageDto(msg, attachment);
  hub.emitToUsers(conv.members.map((m) => m.userId), { type: 'message', message: dto });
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
  hub.emitToUsers(updated.members.map((m) => m.userId), event);
  return event;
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
  try {
    await loadForMember(userId, String(a.conversationId));
  } catch {
    throw new MessagingError(404, 'File not found.', 'NOT_FOUND');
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
  const users = await AppUser.find(
    { sipUsername: { $in: canonical }, _id: { $ne: userId } },
    { sipUsername: 1, displayName: 1, lastSeenAt: 1 }
  ).lean();
  return users.map(publicUser);
};

// Ids of everyone who shares a conversation with userId.
const contactIdsOf = async (userId) => {
  const convs = await Conversation.find({ 'members.userId': userId }, { 'members.userId': 1 }).lean();
  const ids = new Set();
  for (const c of convs) for (const m of c.members) if (String(m.userId) !== String(userId)) ids.add(String(m.userId));
  return [...ids];
};

module.exports = {
  MessagingError,
  isId,
  listConversations,
  getConversation,
  openDirect,
  getMessages,
  sendMessage,
  markReceipt,
  matchContacts,
  contactIdsOf,
  loadForMember,
  createAttachment,
  attachmentUrl,
};
