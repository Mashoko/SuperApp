const mongoose = require('mongoose');
const { KYC_STATUSES } = require('../kyc/schedule');

const kycSchema = new mongoose.Schema(
  {
    status: { type: String, enum: KYC_STATUSES, default: 'NOT_STARTED' },
    cycle: { type: Number, min: 0, default: 0 },
    cycleStartedAt: { type: Date },
    startedAt: { type: Date },
    submittedAt: { type: Date },
    verifiedAt: { type: Date },
    reviewedBy: { type: String, trim: true },
    rejectionReason: { type: String, trim: true },
    correctionNotes: { type: String, trim: true },
    restrictedAt: { type: Date },
    lastReminderAt: { type: Date },
    lastReminderStage: { type: String, default: null },
    exemption: {
      until: { type: Date },
      reason: { type: String, trim: true },
      grantedBy: { type: String, trim: true },
    },
    lastUpdatedAt: { type: Date },
  },
  { _id: false }
);

const appUserSchema = new mongoose.Schema(
  {
    sipUsername: { type: String, required: true, unique: true, trim: true },
    displayName: { type: String, trim: true, maxlength: 80 },
    lastSessionAt: { type: Date },
    // When the user's last messaging connection closed.
    lastSeenAt: { type: Date },
    // Messages privacy (see messaging/privacy.js). Missing values mean the defaults.
    messagingPrivacy: {
      lastSeen: { type: String, enum: ['everyone', 'chats', 'nobody'] },
      readReceipts: { type: Boolean },
      groupAdd: { type: String, enum: ['everyone', 'chats'] },
    },
    // People this user blocked in Messages.
    messagingBlocked: { type: [mongoose.Schema.Types.ObjectId], default: undefined },
    // Who sees the stories this user posts (see messaging/stories.js). Both
    // lists are kept, so switching between the two does not lose one.
    messagingStoryAudience: {
      mode: { type: String, enum: ['chats', 'except', 'only'] },
      except: { type: [mongoose.Schema.Types.ObjectId], default: undefined },
      only: { type: [mongoose.Schema.Types.ObjectId], default: undefined },
    },
    // Set by staff acting on a report: until then this user can read Messages
    // but not send. Year 9999 means no end date.
    messagingSuspendedUntil: { type: Date },
    kyc: { type: kycSchema, default: () => ({}) },
  },
  { timestamps: true }
);

// KYC admin stats, lists and the reminder job filter on status.
appUserSchema.index({ 'kyc.status': 1 });

module.exports = mongoose.model('AppUser', appUserSchema);
