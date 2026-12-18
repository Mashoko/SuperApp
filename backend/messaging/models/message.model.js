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
    type: { type: String, enum: ['text', 'image', 'video', 'voice', 'file', 'system'], default: 'text' },
    // Group events (type "system"): who did what to whom.
    system: {
      type: new mongoose.Schema(
        {
          action: { type: String, enum: ['created', 'added', 'removed', 'left', 'renamed', 'promoted', 'demoted'] },
          actorId: mongoose.Schema.Types.ObjectId,
          targetIds: [mongoose.Schema.Types.ObjectId],
          title: String,
        },
        { _id: false }
      ),
      default: undefined,
    },
    // The message text, or the caption of a photo, video or file.
    text: { type: String, maxlength: MAX_TEXT },
    attachmentId: { type: mongoose.Schema.Types.ObjectId, ref: 'Attachment', default: null },
    replyToSeq: { type: Number, default: null },
    // A reply or reaction to a story. Holds nothing of the story's content,
    // which is gone after a day.
    story: {
      type: new mongoose.Schema(
        { id: mongoose.Schema.Types.ObjectId, type: { type: String }, reaction: Boolean },
        { _id: false }
      ),
      default: undefined,
    },
    forwarded: { type: Boolean, default: false },
    editedAt: { type: Date, default: null },
    // "Delete for everyone": text and file are erased, a tombstone stays so
    // seq order and reply quotes still line up.
    deletedAt: { type: Date, default: null },
    // "Delete for me": members who no longer see this message.
    hiddenFor: { type: [mongoose.Schema.Types.ObjectId], default: undefined },
    reactions: {
      type: [
        new mongoose.Schema(
          { userId: { type: mongoose.Schema.Types.ObjectId, required: true }, emoji: { type: String, required: true }, at: Date },
          { _id: false }
        ),
      ],
      default: undefined,
    },
    // Conversation-wide change counter at the last change to this message
    // (create, edit, delete, reaction). Devices catch up with "rev greater than".
    rev: { type: Number, default: 0 },
  },
  { timestamps: true }
);

messageSchema.index({ conversationId: 1, seq: 1 }, { unique: true });
messageSchema.index({ senderId: 1, clientId: 1 }, { unique: true });
messageSchema.index({ conversationId: 1, rev: 1 });

messageSchema.statics.MAX_TEXT = MAX_TEXT;

module.exports = mongoose.models.Message || mongoose.model('Message', messageSchema);
