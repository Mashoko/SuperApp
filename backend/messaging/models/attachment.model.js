const mongoose = require('mongoose');

// A file uploaded to a conversation. The bytes live in private storage under
// storageKey; they are only reachable through a signed, expiring URL that is
// issued to members of the conversation.
const attachmentSchema = new mongoose.Schema(
  {
    conversationId: { type: mongoose.Schema.Types.ObjectId, ref: 'Conversation', required: true },
    uploaderId: { type: mongoose.Schema.Types.ObjectId, ref: 'AppUser', required: true },
    kind: { type: String, enum: ['image', 'video', 'voice', 'file'], required: true },
    mime: { type: String, required: true },
    size: { type: Number, required: true, min: 1 },
    name: { type: String, maxlength: 128 },
    width: { type: Number, default: null },
    height: { type: Number, default: null },
    durationMs: { type: Number, default: null },
    storageKey: { type: String, required: true },
    // clientId of the message that uses this file. Set once, so a file can
    // belong to one message only (retries of that message reuse it).
    claimedBy: { type: String, default: null },
  },
  { timestamps: true }
);

attachmentSchema.index({ uploaderId: 1, createdAt: -1 });
attachmentSchema.index({ conversationId: 1, kind: 1, createdAt: -1 });

module.exports = mongoose.models.Attachment || mongoose.model('Attachment', attachmentSchema);
