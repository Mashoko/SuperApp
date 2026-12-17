const mongoose = require('mongoose');

// Per-member state. Kept inside the conversation: direct chats have two members
// and groups are capped, so the array stays small.
const memberSchema = new mongoose.Schema(
  {
    userId: { type: mongoose.Schema.Types.ObjectId, ref: 'AppUser', required: true },
    joinedAt: { type: Date, default: Date.now },
    // Highest seq this member's devices have received / shown as read.
    deliveredSeq: { type: Number, default: 0, min: 0 },
    readSeq: { type: Number, default: 0, min: 0 },
    archived: { type: Boolean, default: false },
    pinnedAt: { type: Date, default: null },
    mutedUntil: { type: Date, default: null },
  },
  { _id: false }
);

const lastMessageSchema = new mongoose.Schema(
  {
    seq: Number,
    senderId: mongoose.Schema.Types.ObjectId,
    type: String,
    preview: String,
    at: Date,
  },
  { _id: false }
);

const conversationSchema = new mongoose.Schema(
  {
    type: { type: String, enum: ['direct'], required: true },
    // For direct chats: the two member ids, sorted and joined. Unique, so two
    // people can only ever have one direct conversation.
    directKey: { type: String },
    members: { type: [memberSchema], required: true },
    // Last seq handed out. Messages get lastSeq + 1, allocated atomically.
    lastSeq: { type: Number, default: 0, min: 0 },
    // Last change counter handed out (see Message.rev).
    lastRev: { type: Number, default: 0, min: 0 },
    lastMessage: { type: lastMessageSchema, default: null },
    lastActivityAt: { type: Date, default: Date.now },
  },
  { timestamps: true }
);

conversationSchema.index({ directKey: 1 }, { unique: true, partialFilterExpression: { directKey: { $type: 'string' } } });
conversationSchema.index({ 'members.userId': 1, lastActivityAt: -1 });

conversationSchema.statics.directKeyFor = (a, b) => [String(a), String(b)].sort().join(':');

module.exports = mongoose.models.Conversation || mongoose.model('Conversation', conversationSchema);
