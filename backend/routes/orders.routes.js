// Orders for staff: list, detail and status changes, limited to the staff member's branches.
// Every status change goes through lib/order_flow.js and is written to the audit log.
// Staff see the customer's number and delivery address only: never KYC or account data.
const express = require('express');
const mongoose = require('mongoose');
const Order = require('../models/order.model');
const Payment = require('../models/payment.model');
const Shop = require('../models/shop.model');
const { requirePermission } = require('../middleware/auth.middleware');
const { scopeFilter, inScope, branchOf } = require('../rbac/branch_scope');
const { audited } = require('../audit/audit');
const flow = require('../lib/order_flow');

const router = express.Router();
const escapeRegex = (s) => s.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
const PAGE_SIZE = 50;

const parseDay = (value, endOfDay) => {
  if (typeof value !== 'string' || !/^\d{4}-\d{2}-\d{2}$/.test(value)) return null;
  const d = new Date(`${value}T00:00:00.000Z`);
  if (Number.isNaN(d.getTime())) return null;
  if (endOfDay) d.setUTCDate(d.getUTCDate() + 1);
  return d;
};

const itemView = (i) => ({
  name: i.product?.name || 'Product',
  productId: i.product?._id ? String(i.product._id) : i.product?.product_id ? String(i.product.product_id) : null,
  unit: i.product?.unit || null,
  price: i.product?.discountPrice ?? i.product?.price ?? null,
  quantity: i.quantity,
  total: i.total,
});

const summaryView = (o, names, headOfficeId) => {
  const branchId = branchOf(o, headOfficeId);
  return {
    _id: String(o._id),
    orderId: o.order_id,
    customer: o.user_id,
    status: o.status,
    paymentStatus: o.payment_status,
    total: o.total_amount,
    itemCount: (o.items || []).reduce((n, i) => n + (i.quantity || 0), 0),
    branchId,
    branchName: names.get(branchId) || null,
    refundStatus: o.refund_status || null,
    hasShortages: !!o.stock_shortages?.length,
    createdAt: o.createdAt,
  };
};

const branchNames = async () => {
  const branches = await Shop.find().select('name isAvailable isHeadOffice').sort({ isHeadOffice: -1, name: 1 }).lean();
  return { branches, names: new Map(branches.map((b) => [String(b._id), b.name])) };
};

// Loads an order the caller may see, or answers 404. Out-of-scope orders look missing.
const loadScopedOrder = async (req, res) => {
  if (!mongoose.isValidObjectId(req.params.id)) {
    res.status(404).json({ message: 'Order not found.' });
    return null;
  }
  const [order, headOffice] = await Promise.all([Order.findById(req.params.id).lean(), Shop.headOffice()]);
  if (!order || !inScope(req.user.branchScope, branchOf(order, headOffice._id))) {
    res.status(404).json({ message: 'Order not found.' });
    return null;
  }
  return { order, headOffice };
};

// GET / : orders in this person's branches. ?q= order number or customer number,
// ?status=, ?branch=, ?from=YYYY-MM-DD, ?to=YYYY-MM-DD, ?page=
router.get('/', requirePermission('orders.view'), async (req, res, next) => {
  try {
    const scope = req.user.branchScope;
    const headOffice = await Shop.headOffice();
    const base = [scopeFilter(scope, headOffice._id)];
    if (typeof req.query.branch === 'string' && req.query.branch) {
      if (!mongoose.isValidObjectId(req.query.branch) || !inScope(scope, req.query.branch)) return res.status(404).json({ message: 'Branch not found.' });
      const id = new mongoose.Types.ObjectId(req.query.branch);
      base.push(String(id) === String(headOffice._id) ? { $or: [{ branchId: id }, { branchId: null }] } : { branchId: id });
    }
    const q = typeof req.query.q === 'string' ? req.query.q.trim().slice(0, 80) : '';
    if (q) {
      const re = new RegExp(escapeRegex(q), 'i');
      base.push({ $or: [{ order_id: re }, { user_id: re }] });
    }
    const from = parseDay(req.query.from, false);
    const to = parseDay(req.query.to, true);
    if (req.query.from && !from) return res.status(400).json({ message: 'Enter the start date as YYYY-MM-DD.' });
    if (req.query.to && !to) return res.status(400).json({ message: 'Enter the end date as YYYY-MM-DD.' });
    if (from || to) base.push({ createdAt: { ...(from ? { $gte: from } : {}), ...(to ? { $lt: to } : {}) } });

    const status = typeof req.query.status === 'string' ? req.query.status : '';
    if (status && !flow.STATUSES.includes(status)) return res.status(400).json({ message: 'Unknown status.' });
    const clean = (parts) => {
      const list = parts.filter((f) => Object.keys(f).length);
      return list.length ? { $and: list } : {};
    };
    const filter = clean(status ? [...base, { status }] : base);
    const page = Math.max(1, Math.min(1000, parseInt(req.query.page, 10) || 1));

    const [orders, total, grouped, { branches, names }] = await Promise.all([
      Order.find(filter)
        .select('order_id user_id status payment_status total_amount items.quantity branchId refund_status stock_shortages createdAt')
        .sort({ createdAt: -1 })
        .skip((page - 1) * PAGE_SIZE)
        .limit(PAGE_SIZE)
        .lean(),
      Order.countDocuments(filter),
      Order.aggregate([{ $match: clean(base) }, { $group: { _id: '$status', n: { $sum: 1 } } }]),
      branchNames(),
    ]);
    const counts = Object.fromEntries(flow.STATUSES.map((s) => [s, 0]));
    for (const g of grouped) if (g._id in counts) counts[g._id] = g.n;

    res.set('Cache-Control', 'no-store');
    res.json({
      orders: orders.map((o) => summaryView(o, names, headOffice._id)),
      total,
      page,
      pageSize: PAGE_SIZE,
      counts,
      statuses: flow.STATUSES,
      branches: branches.filter((b) => inScope(scope, b._id)).map((b) => ({ id: String(b._id), name: b.name, isActive: b.isAvailable !== false })),
    });
  } catch (err) {
    next(err);
  }
});

const detailView = async (order, req, headOffice) => {
  const { names } = await branchNames();
  const payment = order.payment_reference
    ? await Payment.findOne({ reference: order.payment_reference }).select('_id reference status method amount currency paid_at').lean()
    : null;
  return {
    ...summaryView(order, names, headOffice._id),
    items: (order.items || []).map(itemView),
    shippingAddress: order.shipping_address || '',
    discountCode: order.discount_code || null,
    discountAmount: order.discount_amount || 0,
    payment: payment
      ? { id: String(payment._id), reference: payment.reference, status: payment.status, method: payment.method, amount: payment.amount, currency: payment.currency || null, paidAt: payment.paid_at || null }
      : null,
    cancelReason: order.cancel_reason || null,
    cancelledAt: order.cancelled_at || null,
    stockReturned: !!order.stock_returned,
    shortages: (order.stock_shortages || []).map((s) => ({ productId: String(s.productId), quantity: s.quantity })),
    history: (order.status_history || []).map((h) => ({ from: h.from, to: h.to, at: h.at, by: h.actorName || null, note: h.note || null })),
    actions: flow.allowedActions(order, req.user.permissions),
  };
};

// GET /:id : one order with items, payment, history and what this person can do next.
router.get('/:id', requirePermission('orders.view'), async (req, res, next) => {
  try {
    const found = await loadScopedOrder(req, res);
    if (!found) return;
    res.set('Cache-Control', 'no-store');
    res.json(await detailView(found.order, req, found.headOffice));
  } catch (err) {
    next(err);
  }
});

const sendFlowError = (res, err) => {
  if (err instanceof flow.OrderFlowError) return res.status(err.status).json({ message: err.message });
  throw err;
};

// Shared by this router and the older PATCH /api/orders/:id/status.
const applyStatus = async (req, res, order, to, note) => {
  let result;
  try {
    result = await flow.changeStatus(order, to, { actor: req.staff, permissions: req.user.permissions, note });
  } catch (err) {
    sendFlowError(res, err);
    return null;
  }
  const ok = await audited(req, res, {
    action: 'ORDER_STATUS_CHANGED',
    resourceType: 'order',
    resourceId: order._id,
    branchId: order.branchId,
    before: { status: result.from },
    after: { status: result.order.status },
    reason: typeof note === 'string' && note.trim() ? note.trim() : undefined,
  });
  return ok ? result.order : null;
};

// POST /:id/status { to, note } : one step forward, or one step back with a reason.
router.post('/:id/status', requirePermission('orders.status.update'), async (req, res, next) => {
  try {
    const found = await loadScopedOrder(req, res);
    if (!found) return;
    const to = typeof req.body?.to === 'string' ? req.body.to : '';
    const updated = await applyStatus(req, res, found.order, to, req.body?.note);
    if (!updated) return;
    res.json(await detailView(updated, req, found.headOffice));
  } catch (err) {
    next(err);
  }
});

// Shared by this router and the older PATCH route.
const applyCancel = async (req, res, order, reason) => {
  let result;
  try {
    result = await flow.cancel(order, { actor: req.staff, reason });
  } catch (err) {
    sendFlowError(res, err);
    return null;
  }
  const ok = await audited(req, res, {
    action: 'ORDER_CANCELLED',
    resourceType: 'order',
    resourceId: order._id,
    branchId: order.branchId,
    before: { status: result.from },
    after: {
      status: 'cancelled',
      refundStatus: result.order.refund_status || null,
      stockReturned: result.returned.map((l) => ({ productId: String(l.productId), quantity: l.quantity })),
    },
    reason: result.order.cancel_reason,
  });
  return ok ? result.order : null;
};

// POST /:id/cancel { reason } : before it ships. Paid orders get stock back and a refund due.
router.post('/:id/cancel', requirePermission('orders.cancel'), async (req, res, next) => {
  try {
    const found = await loadScopedOrder(req, res);
    if (!found) return;
    const updated = await applyCancel(req, res, found.order, req.body?.reason);
    if (!updated) return;
    res.json(await detailView(updated, req, found.headOffice));
  } catch (err) {
    next(err);
  }
});

module.exports = router;
module.exports.loadScopedOrder = loadScopedOrder;
module.exports.applyStatus = applyStatus;
module.exports.applyCancel = applyCancel;
