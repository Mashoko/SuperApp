const mongoose = require('mongoose');

// A phone that can be woken with a push when its user has a new message.
// The token comes from Firebase Cloud Messaging on that phone.
const deviceSchema = new mongoose.Schema(
  {
    userId: { type: mongoose.Schema.Types.ObjectId, ref: 'AppUser', required: true, index: true },
    token: { type: String, required: true, unique: true, maxlength: 4096 },
    platform: { type: String, enum: ['android', 'ios'], required: true },
    lastUsedAt: { type: Date, default: Date.now },
  },
  { timestamps: true }
);

module.exports = mongoose.models.MessagingDevice || mongoose.model('MessagingDevice', deviceSchema);
