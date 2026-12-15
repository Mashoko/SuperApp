// Refund rules. Paynow's API cannot send refunds, so this records a manual process:
// someone requests a refund, a different person approves or rejects it, and after the money
// has been sent back outside the system an approver records it as sent with its reference.
//
// No double refunds: requesting a refund holds its amount on the payment in one conditional
// update, which fails if another request is open or the total would pass the amount paid.
// Every later step is a conditional update on the refund's current status, so two people
// pressing the same button never both succeed.
const Payment = require('../models/payment.model');
const Order = require('../models/order.model');
const Refund = require('../models/refund.model');
const AppUser = require('../models/app_user.model');
const notifications = require('../kyc/notifications');

class RefundError extends Error {
  constructor(message, status = 409) {
    super(message);
    this.name = 'RefundError';
    this.status = status;
  }
}

const SENT_VIA = ['paynow', 'ecocash', 'onemoney', 'bank', 'cash', 'other'];

const centsOf = (amount) => Math.round(Number(amount) * 100);
const dollars = (cents) => `$${(cents / 100).toFixed(2)}`;

// "12.50", 12.5 -> 1250. Up to two decimals, above zero.
const parseAmount = (value) => {
  const text = typeof value === 'number' ? String(value) : typeof value === 'string' ? value.trim() : '';
  if (!/^\d{1,7}(\.\d{1,2})?$/.test(text)) throw new RefundError('Enter the amount in dollars, for example 12.50.', 400);
  const cents = Math.round(Number(text) * 100);
  if (cents < 1) throw new RefundError('Enter an amount above zero.', 400);
  return cents;
};

const cleanText = (value, { required, label, max = 500 }) => {
  const text = typeof value === 'string' ? value.trim() : '';
  if (required && !text) throw new RefundError(`Give ${label}.`, 400);
  if (text.length > max) throw new RefundError(`Keep ${label} under ${max} characters.`, 400);
  return text;
};

const actorName = (actor) => (actor ? actor.name || actor.username || null : null);

// What can still be refunded on a payment, in cents (open requests count as taken).
const refundableCents = (payment) => (payment.status === 'paid' ? Math.max(0, centsOf(payment.amount) - (payment.refund_held_cents || 0)) : 0);

const releaseHold = (refund) =>
  Payment.updateOne({ _id: refund.paymentId }, { $inc: { refund_held_cents: -refund.amountCents }, $set: { refund_open: false } });

// 1. Request: holds the amount on the payment, then records the request.
const request = async (payment, { amount, reason, actor }) => {
  const cents = parseAmount(amount);
  const why = cleanText(reason, { required: true, label: 'a reason' });
  if (payment.status !== 'paid') throw new RefundError('Only paid payments can be refunded.');

  const held = await Payment.findOneAndUpdate(
    {
      _id: payment._id,
      status: 'paid',
      refund_open: { $ne: true },
      $expr: { $lte: [{ $add: [{ $ifNull: ['$refund_held_cents', 0] }, cents] }, { $round: [{ $multiply: ['$amount', 100] }, 0] }] },
    },
    { $set: { refund_open: true }, $inc: { refund_held_cents: cents } },
    { new: true }
  ).lean();
  if (!held) {
    const now = await Payment.findById(payment._id).lean();
    if (now?.refund_open) throw new RefundError('This payment already has a refund in progress. Finish or withdraw that one first.');
    const left = now ? refundableCents(now) : 0;
    throw new RefundError(left > 0 ? `Only ${dollars(left)} is left to refund on this payment.` : 'This payment has been refunded in full.');
  }

  try {
    return await Refund.create({
      paymentId: payment._id,
      paymentReference: payment.reference,
      orderNumber: payment.order_id || null,
      customer: payment.user_id,
      branchId: payment.branchId || null,
      amountCents: cents,
      currency: payment.currency || 'USD',
      reason: why,
      requestedBy: actor._id,
      requestedByName: actorName(actor),
    });
  } catch (err) {
    await Payment.updateOne({ _id: payment._id }, { $inc: { refund_held_cents: -cents }, $set: { refund_open: false } });
    throw err;
  }
};

const moved = async (refund, from, set) => {
  const updated = await Refund.findOneAndUpdate({ _id: refund._id, status: { $in: from } }, { $set: set }, { new: true }).lean();
  if (!updated) {
    const now = await Refund.findById(refund._id).select('status').lean();
    throw new RefundError(now ? `This refund is already ${now.status.replace('_', ' ')}. Reload to see the latest.` : 'Refund not found.', now ? 409 : 404);
  }
  return updated;
};

// 2a. Approve: never by the person who asked.
const approve = async (refund, { actor, note }) => {
  const text = cleanText(note, { required: false, label: 'the note' });
  if (String(refund.requestedBy) === String(actor._id)) throw new RefundError('You cannot approve your own refund request. Another approver has to.', 403);
  return moved(refund, ['pending_approval'], {
    status: 'approved',
    reviewedBy: actor._id,
    reviewedByName: actorName(actor),
    reviewedAt: new Date(),
    ...(text ? { reviewNote: text } : {}),
  });
};

// 2b. Reject: with a reason; the held amount is freed.
const reject = async (refund, { actor, note }) => {
  const text = cleanText(note, { required: true, label: 'a reason for rejecting' });
  if (String(refund.requestedBy) === String(actor._id)) throw new RefundError('This is your own request. Withdraw it instead.', 403);
  const updated = await moved(refund, ['pending_approval'], {
    status: 'rejected',
    reviewedBy: actor._id,
    reviewedByName: actorName(actor),
    reviewedAt: new Date(),
    reviewNote: text,
  });
  await releaseHold(updated);
  return updated;
};

// Withdraw: the requester while it waits for approval; an approver once approved but not
// sent (for example the customer collected the goods after all). Others reject instead.
const withdraw = async (refund, { actor, note, canApprove }) => {
  const own = String(refund.requestedBy) === String(actor._id);
  if (refund.status === 'pending_approval' && !own) throw new RefundError('Only the person who asked can withdraw it while it waits. Reject it instead.', 403);
  const from = [...(own ? ['pending_approval'] : []), ...(canApprove ? ['approved'] : [])];
  if (!from.length) throw new RefundError('Only the person who asked, or an approver, can withdraw this refund.', 403);
  const text = cleanText(note, { required: !own || refund.status === 'approved', label: 'a reason for withdrawing' });
  const updated = await moved(refund, from, { status: 'withdrawn', withdrawnAt: new Date(), ...(text ? { reviewNote: text } : {}) });
  await releaseHold(updated);
  return updated;
};

// 3. Sent: an approver records the refund they sent outside the system, with its reference.
// Only now does the payment count it as refunded and the customer hear about it.
const markSent = async (refund, { actor, via, reference, note }) => {
  if (!SENT_VIA.includes(via)) throw new RefundError('Choose how the refund was sent.', 400);
  const ref = cleanText(reference, { required: true, label: 'the reference of the refund you sent', max: 100 });
  const text = cleanText(note, { required: false, label: 'the note' });
  const updated = await moved(refund, ['approved'], {
    status: 'sent',
    sentBy: actor._id,
    sentByName: actorName(actor),
    sentAt: new Date(),
    sentVia: via,
    sentReference: ref,
    ...(text ? { sentNote: text } : {}),
  });

  const payment = await Payment.findOneAndUpdate(
    { _id: updated.paymentId },
    { $inc: { refunded_cents: updated.amountCents }, $set: { refund_open: false } },
    { new: true }
  ).lean();
  let order = null;
  if (payment?.order_id) {
    const full = payment.refunded_cents >= centsOf(payment.amount);
    order = await Order.findOneAndUpdate({ order_id: payment.order_id }, { $set: { refund_status: full ? 'refunded' : 'partly_refunded' } }, { new: true }).lean();
  }

  // Tell the customer in the app. A failure here is reported, never undoes the refund.
  let notified = false;
  try {
    const appUser = await AppUser.findOne({ sipUsername: updated.customer }).select('_id').lean();
    if (appUser) {
      await notifications.notify(appUser._id, 'REFUND_SENT', {
        amount: updated.amountCents / 100,
        order: String(updated.orderNumber || updated.paymentReference).replace(/^order_/, ''),
      });
      notified = true;
    }
  } catch (err) {
    console.error('Refund notification failed:', err?.name);
  }
  await Refund.updateOne({ _id: updated._id }, { $set: { customerNotified: notified } });
  return { refund: { ...updated, customerNotified: notified }, payment, order };
};

module.exports = { RefundError, SENT_VIA, parseAmount, refundableCents, centsOf, request, approve, reject, withdraw, markSent };
