const mongoose = require('mongoose');

// A member's own latest message, kept per member (see members.lastOwn).
const ownMessageSchema = new mongoose.Schema(
  {
    seq: Number,
    type: { type: String },
    preview: String,
    at: Date,
  },
  { _id: false }
);

// Per-member state. Kept inside the conversation: direct chats have two members
// and groups are capped, so the array stays small.
const memberSchema = new mongoose.Schema(
  {
    userId: { type: mongoose.Schema.Types.ObjectId, ref: 'AppUser', required: true },
    joinedAt: { type: Date, default: Date.now },
    role: { type: String, enum: ['admin', 'member'], default: 'member' },
    // Messages up to this seq were sent before the member joined a group and
    // are never shown to them.
    fromSeq: { type: Number, default: 0, min: 0 },
    // Highest seq this member's devices have received / shown as read.
    deliveredSeq: { type: Number, default: 0, min: 0 },
    readSeq: { type: Number, default: 0, min: 0 },
    archived: { type: Boolean, default: false },
    pinnedAt: { type: Date, default: null },
    mutedUntil: { type: Date, default: null },
    // One-to-one chats: this member has sent at least one message here. Makes
    // the other person one of "people I chat with" for privacy settings.
    sent: { type: Boolean, default: false },
    // One-to-one chats: this member's latest message when the other person
    // blocked them. It is shown only to its sender, so it is kept here rather
    // than in the shared lastMessage.
    lastOwn: { type: ownMessageSchema, default: undefined },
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
    // Group events: who did what, so each phone can word it for its own user
    // ("You added Rudo") instead of showing the server's names-only preview.
    system: {
      type: {
        action: String,
        actorId: String,
        targetIds: [String],
        title: String,
      },
      default: undefined,
      _id: false,
    },
  },
  { _id: false }
);

const conversationSchema = new mongoose.Schema(
  {
    type: { type: String, enum: ['direct', 'group'], required: true },
    // Groups only.
    title: { type: String, maxlength: 64 },
    createdBy: { type: mongoose.Schema.Types.ObjectId, ref: 'AppUser' },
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

conversationSchema.statics.MAX_GROUP_MEMBERS = 256;
conversationSchema.statics.directKeyFor = (a, b) => [String(a), String(b)].sort().join(':');

module.exports = mongoose.models.Conversation || mongoose.model('Conversation', conversationSchema);
