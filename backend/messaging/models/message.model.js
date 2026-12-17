const mongoose = require('mongoose');

const MAX_TEXT = 4096;

const messageSchema = new mongoose.Schema(
  {
    conversationId: { type: mongoose.Schema.Types.ObjectId, ref: 'Conversation', required: true },
    // Position in the conversation, 1-based and increasing. Clients order and
    // sync by seq, never by timestamps.
    seq: { type: Number, required: true, min: 1 },
    senderId: { type: mongoose.Schema.Types.ObjectId, ref: 'AppUser', required: true },
    // Id the sending device made. A retried send with the same id returns the
    // stored message instead of creating a second one.
    clientId: { type: String, required: true, maxlength: 64 },
    type: { type: String, enum: ['text', 'image', 'video', 'voice', 'file'], default: 'text' },
    // The message text, or the caption of a photo, video or file.
    text: { type: String, maxlength: MAX_TEXT },
    attachmentId: { type: mongoose.Schema.Types.ObjectId, ref: 'Attachment', default: null },
    replyToSeq: { type: Number, default: null },
  },
  { timestamps: true }
);

messageSchema.index({ conversationId: 1, seq: 1 }, { unique: true });
messageSchema.index({ senderId: 1, clientId: 1 }, { unique: true });

messageSchema.statics.MAX_TEXT = MAX_TEXT;

module.exports = mongoose.models.Message || mongoose.model('Message', messageSchema);
