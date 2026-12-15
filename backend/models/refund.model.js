const mongoose = require('mongoose');

// A refund of a paid shop payment. Paynow's API has no refund call, so the money is sent
// back by hand (Paynow dashboard, EcoCash or OneMoney) and recorded here:
//
//   pending_approval -> approved -> sent
//                    -> rejected
//                    -> withdrawn
//
// Only "sent" means the customer has the money back, and only once someone with approval
// rights records the reference of the refund they sent. Rules live in lib/refunds.js.
const REFUND_STATUSES = ['pending_approval', 'approved', 'rejected', 'withdrawn', 'sent'];
const OPEN_STATUSES = ['pending_approval', 'approved'];

const refundSchema = new mongoose.Schema(
  {
    paymentId: { type: mongoose.Schema.Types.ObjectId, ref: 'Payment', required: true, index: true },
    paymentReference: { type: String, required: true },
    orderNumber: { type: String, default: null },
    customer: { type: String, required: true },
    branchId: { type: mongoose.Schema.Types.ObjectId, ref: 'Shop', default: null },
    amountCents: { type: Number, required: true, min: 1 },
    currency: { type: String, default: 'USD' },
    status: { type: String, enum: REFUND_STATUSES, default: 'pending_approval', index: true },
    reason: { type: String, required: true, maxlength: 500 },

    requestedBy: { type: mongoose.Schema.Types.ObjectId, ref: 'User', required: true },
    requestedByName: { type: String, default: null },

    reviewedBy: { type: mongoose.Schema.Types.ObjectId, ref: 'User' },
    reviewedByName: { type: String },
    reviewedAt: { type: Date },
    reviewNote: { type: String, maxlength: 500 },

    sentBy: { type: mongoose.Schema.Types.ObjectId, ref: 'User' },
    sentByName: { type: String },
    sentAt: { type: Date },
    sentVia: { type: String, enum: ['paynow', 'ecocash', 'onemoney', 'bank', 'cash', 'other'] },
    sentReference: { type: String, maxlength: 100 },
    sentNote: { type: String, maxlength: 500 },
    customerNotified: { type: Boolean },

    withdrawnAt: { type: Date },
  },
  { timestamps: true }
);

refundSchema.index({ branchId: 1, status: 1, createdAt: -1 });

module.exports = mongoose.model('Refund', refundSchema);
module.exports.REFUND_STATUSES = REFUND_STATUSES;
module.exports.OPEN_STATUSES = OPEN_STATUSES;
