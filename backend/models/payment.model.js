const mongoose = require('mongoose');

// One payment attempt through Paynow. The order is created from items/amount only after
// Paynow confirms payment, so an abandoned attempt never shows up as an order.
//
// status: created (saved, Paynow not called yet) -> sent (prompt or page live) ->
//   paid | failed | cancelled | expired.
// A late "paid" from Paynow is honoured from any status except an amount mismatch.

const PAYMENT_STATUSES = ['created', 'sent', 'paid', 'failed', 'cancelled', 'expired'];
const ACTIVE_STATUSES = ['created', 'sent'];
const METHODS = ['ecocash', 'onemoney', 'card'];

const eventSchema = new mongoose.Schema(
  {
    at: { type: Date, default: Date.now },
    source: { type: String, enum: ['init', 'poll', 'callback', 'expiry', 'job'], required: true },
    status: { type: String },
    note: { type: String },
  },
  { _id: false }
);

const itemSchema = new mongoose.Schema(
  {
    product: { type: Object, required: true },
    quantity: { type: Number, required: true },
    total: { type: Number, required: true },
  },
  { _id: false }
);

const paymentSchema = new mongoose.Schema(
  {
    reference: { type: String, required: true, unique: true },
    user_id: { type: String, required: true },
    purpose: { type: String, enum: ['shop_order'], required: true },
    method: { type: String, enum: METHODS, required: true },
    // Local form 07XXXXXXXX; only for EcoCash and OneMoney. Never returned to the app.
    phone: { type: String },
    amount: { type: Number, required: true, min: 0.01 },
    currency: { type: String, enum: ['USD'], default: 'USD' },

    items: { type: [itemSchema], default: [] },
    subtotal: { type: Number, required: true },
    discount_code: { type: String, default: null },
    discount_amount: { type: Number, default: 0 },
    shipping_address: { type: String, default: '' },

    status: { type: String, enum: PAYMENT_STATUSES, default: 'created' },
    // true while created or sent; a partial unique index allows one per user and purpose.
    active: { type: Boolean },
    failure_reason: { type: String },

    poll_url: { type: String },
    redirect_url: { type: String },
    instructions: { type: String },
    paynow_reference: { type: String },

    expires_at: { type: Date, required: true },
    paid_at: { type: Date },
    fulfilled_at: { type: Date },
    voucher_counted: { type: Boolean, default: false },
    // Stock held for this checkout (lib/stock.js): the lines taken, whether they were given
    // back (payment ended unpaid), and whether a late payment took them again.
    stock_lines: {
      type: [new mongoose.Schema({ productId: { type: mongoose.Schema.Types.ObjectId, required: true }, quantity: { type: Number, required: true } }, { _id: false })],
      default: undefined,
    },
    stock_released: { type: Boolean },
    stock_retaken: { type: Boolean },
    order_id: { type: String },
    // Branch the order goes to (lib/order_branch.js), set at checkout. Missing means head office.
    branchId: { type: mongoose.Schema.Types.ObjectId, ref: 'Shop' },

    // Refunds (models/refund.model.js), in cents so totals never drift. refund_held_cents is
    // what open and sent refunds add up to; it can never pass the amount paid. refund_open
    // allows one open request at a time. refunded_cents counts refunds actually sent.
    refund_held_cents: { type: Number, default: 0 },
    refund_open: { type: Boolean },
    refunded_cents: { type: Number, default: 0 },

    events: { type: [eventSchema], default: [] },
  },
  { timestamps: true }
);

paymentSchema.index({ user_id: 1, createdAt: -1 });
paymentSchema.index({ status: 1, expires_at: 1 });
paymentSchema.index({ branchId: 1, createdAt: -1 });
paymentSchema.index(
  { user_id: 1, purpose: 1 },
  { unique: true, partialFilterExpression: { active: true }, name: 'one_active_payment_per_user' }
);

const Payment = mongoose.model('Payment', paymentSchema);

module.exports = Payment;
module.exports.PAYMENT_STATUSES = PAYMENT_STATUSES;
module.exports.ACTIVE_STATUSES = ACTIVE_STATUSES;
module.exports.METHODS = METHODS;
