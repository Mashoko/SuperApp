// Order status rules. Every status change goes through here, so the steps are the same for
// every route: forward one step at a time, one step back only for people who can cancel
// orders (with a reason), and cancelling only before an order ships.
//
// Each change is a single conditional update on the order's current status, so two staff
// pressing buttons at the same time can never skip a step or apply a change twice.
const Order = require('../models/order.model');
const Payment = require('../models/payment.model');
const stock = require('./stock');

const STATUSES = ['pending', 'confirmed', 'processing', 'shipped', 'delivered', 'cancelled'];
const NEXT = { pending: 'confirmed', confirmed: 'processing', processing: 'shipped', shipped: 'delivered' };
const BACK = { processing: 'confirmed', shipped: 'processing', delivered: 'shipped' };
const CANCELLABLE = ['pending', 'confirmed', 'processing'];

class OrderFlowError extends Error {
  constructor(message, status = 409) {
    super(message);
    this.name = 'OrderFlowError';
    this.status = status;
  }
}

const isPaid = (order) => order.payment_status === 'paid';

// What this person may do with the order right now, for the admin panel's buttons.
const allowedActions = (order, permissions) => {
  const can = (p) => permissions.has(p);
  const next = NEXT[order.status];
  return {
    next: next && can('orders.status.update') && (order.status !== 'pending' || isPaid(order)) ? next : null,
    back: BACK[order.status] && can('orders.status.update') && can('orders.cancel') ? BACK[order.status] : null,
    cancel: CANCELLABLE.includes(order.status) && can('orders.cancel'),
  };
};

const historyEntry = (from, to, actor, note) => ({
  from,
  to,
  at: new Date(),
  actorId: actor?._id || null,
  actorName: actor ? actor.name || actor.username || null : null,
  ...(note ? { note } : {}),
});

const cleanNote = (note) => (typeof note === 'string' ? note.trim() : '');

// Moves an order from its current status to `to`. Returns { order, from }.
const changeStatus = async (order, to, { actor, permissions, note }) => {
  const from = order.status;
  const text = cleanNote(note);
  if (text.length > 500) throw new OrderFlowError('Keep the note under 500 characters.', 400);
  if (!STATUSES.includes(to)) throw new OrderFlowError('Unknown status.', 400);
  if (to === 'cancelled') throw new OrderFlowError('Use Cancel order to cancel.', 400);
  if (to === from) throw new OrderFlowError(`This order is already ${from}.`);

  if (NEXT[from] === to) {
    if (from === 'pending' && !isPaid(order)) throw new OrderFlowError('This order has not been paid. It cannot move on until it is.');
  } else if (BACK[from] === to) {
    if (!permissions.has('orders.cancel')) throw new OrderFlowError('Only managers can move an order back a step.', 403);
    if (!text) throw new OrderFlowError('Give a reason for moving the order back.', 400);
  } else if (from === 'cancelled' || from === 'delivered') {
    throw new OrderFlowError(from === 'cancelled' ? 'This order was cancelled.' : 'This order was already delivered.');
  } else {
    throw new OrderFlowError(`An order that is ${from} can only move to ${NEXT[from]}${BACK[from] ? ` (or back to ${BACK[from]})` : ''}.`);
  }

  const updated = await Order.findOneAndUpdate(
    { _id: order._id, status: from },
    { $set: { status: to }, $push: { status_history: historyEntry(from, to, actor, text) } },
    { new: true }
  ).lean();
  if (!updated) throw new OrderFlowError('This order was changed by someone else. Reload and try again.');
  return { order: updated, from };
};

// What stock a paid order actually holds: what its checkout held, unless that hold was
// given back and never retaken, less anything that ran short.
const heldLines = async (order) => {
  if (!order.payment_reference) return [];
  const payment = await Payment.findOne({ reference: order.payment_reference }).select('stock_lines stock_released stock_retaken').lean();
  if (!payment || !payment.stock_lines?.length) return [];
  if (payment.stock_released && !payment.stock_retaken) return [];
  const short = new Map((order.stock_shortages || []).map((s) => [String(s.productId), s.quantity]));
  return payment.stock_lines
    .map((l) => ({ productId: l.productId, quantity: l.quantity - (short.get(String(l.productId)) || 0) }))
    .filter((l) => l.quantity > 0);
};

// Cancels an order before it ships. A paid order gets its stock back and a refund marked due.
const cancel = async (order, { actor, reason }) => {
  const text = cleanNote(reason);
  if (!text) throw new OrderFlowError('Give a reason for cancelling.', 400);
  if (text.length > 500) throw new OrderFlowError('Keep the reason under 500 characters.', 400);
  if (!CANCELLABLE.includes(order.status)) {
    throw new OrderFlowError(order.status === 'cancelled' ? 'This order is already cancelled.' : `An order that is ${order.status} cannot be cancelled.`);
  }
  const paid = isPaid(order);
  const updated = await Order.findOneAndUpdate(
    { _id: order._id, status: order.status },
    {
      $set: { status: 'cancelled', cancel_reason: text, cancelled_at: new Date(), ...(paid ? { refund_status: 'due' } : {}) },
      $push: { status_history: historyEntry(order.status, 'cancelled', actor, text) },
    },
    { new: true }
  ).lean();
  if (!updated) throw new OrderFlowError('This order was changed by someone else. Reload and try again.');

  // Back on the shelf, once. Claimed first so a retry never returns stock twice.
  let returned = [];
  if (paid) {
    const claimed = await Order.findOneAndUpdate({ _id: order._id, stock_returned: { $ne: true } }, { $set: { stock_returned: true } });
    if (claimed) {
      for (const line of await heldLines(order)) {
        try {
          await stock.changeStock(line.productId, line.quantity, { type: 'order_cancelled', reason: text, actor, reference: order.order_id });
          returned.push(line);
        } catch (err) {
          // The product was deleted since: nothing to put the stock back on.
          if (!(err instanceof stock.StockError)) throw err;
        }
      }
    }
  }
  return { order: { ...updated, stock_returned: paid }, from: order.status, returned };
};

module.exports = { STATUSES, NEXT, BACK, CANCELLABLE, OrderFlowError, allowedActions, changeStatus, cancel, heldLines };
