const mongoose = require('mongoose');

// A report from an app user about a message, a person, a group or a story. Holds a
// copy of only the messages reported (evidence), so staff never need access
// to anyone's chats. Closed reports are deleted after RETENTION_DAYS.

const REASONS = ['spam', 'abuse', 'scam', 'other'];
const KINDS = ['message', 'person', 'group', 'story'];
const STATUSES = ['open', 'dismissed', 'actioned'];
const RETENTION_DAYS = 180;

const evidenceSchema = new mongoose.Schema(
  {
    seq: Number,
    senderId: mongoose.Schema.Types.ObjectId,
    type: { type: String },
    text: { type: String, default: null },
    createdAt: Date,
    // The file, kept even if the sender later deletes the message.
    attachment: {
      type: new mongoose.Schema(
        {
          kind: String,
          mime: String,
          size: Number,
          name: String,
          durationMs: Number,
          storageKey: String,
        },
        { _id: false }
      ),
      default: null,
    },
  },
  { _id: false }
);

const reportSchema = new mongoose.Schema(
  {
    reporterId: { type: mongoose.Schema.Types.ObjectId, ref: 'AppUser', required: true },
    kind: { type: String, enum: KINDS, required: true },
    conversationId: {
      type: mongoose.Schema.Types.ObjectId,
      ref: 'Conversation',
      default: null,
      required() {
        return this.kind !== 'story';
      },
    },
    // Story reports: which one. The story itself is gone after a day.
    storyId: { type: mongoose.Schema.Types.ObjectId, default: null },
    // The person reported, or who sent the reported message or story. Null for a group.
    reportedUserId: { type: mongoose.Schema.Types.ObjectId, ref: 'AppUser', default: null },
    // Message reports: which one.
    seq: { type: Number, default: null },
    groupTitle: { type: String, default: null },
    reason: { type: String, enum: REASONS, required: true },
    note: { type: String, maxlength: 500, default: null },
    evidence: { type: [evidenceSchema], default: [] },
    status: { type: String, enum: STATUSES, default: 'open' },
    resolvedAt: { type: Date, default: null },
    resolvedBy: { type: String, default: null },
    resolution: {
      type: new mongoose.Schema(
        { action: String, until: Date, note: String },
        { _id: false }
      ),
      default: null,
    },
  },
  { timestamps: true }
);

reportSchema.index({ status: 1, createdAt: -1 });
reportSchema.index({ reportedUserId: 1, createdAt: -1 });
reportSchema.index({ reporterId: 1, kind: 1, conversationId: 1, seq: 1, reportedUserId: 1, status: 1 });
reportSchema.index({ 'evidence.attachment.storageKey': 1 });
reportSchema.index({ resolvedAt: 1 });

const Report = mongoose.models.MessagingReport || mongoose.model('MessagingReport', reportSchema);
Report.REASONS = REASONS;
Report.KINDS = KINDS;
Report.STATUSES = STATUSES;
Report.RETENTION_DAYS = RETENTION_DAYS;

module.exports = Report;
