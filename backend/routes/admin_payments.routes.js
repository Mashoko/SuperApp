// Payments and refunds for staff, limited to the staff member's branches.
//   /api/admin/payments : list, detail and refund requests
//   /api/admin/refunds  : the refund queue, approve, reject, withdraw and record as sent
// Refunds are manual (Paynow's API has no refund call); the rules are in lib/refunds.js.
const express = require('express');
const mongoose = require('mongoose');
const Payment = require('../models/payment.model');
const Order = require('../models/order.model');
const Refund = require('../models/refund.model');
const Shop = require('../models/shop.model');
const { requirePermission, requireAnyPermission } = require('../middleware/auth.middleware');
const { scopeFilter, inScope, branchOf } = require('../rbac/branch_scope');
const { audited } = require('../audit/audit');
const refunds = require('../lib/refunds');

const escapeRegex = (s) => s.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
const PAGE_SIZE = 50;

const parseDay = (value, endOfDay) => {
  if (typeof value !== 'string' || !/^\d{4}-\d{2}-\d{2}$/.test(value)) return null;
  const d = new Date(`${value}T00:00:00.000Z`);
  if (Number.isNaN(d.getTime())) return null;
  if (endOfDay) d.setUTCDate(d.getUTCDate() + 1);
  return d;
};

const branchNames = async () => {
  const branches = await Shop.find().select('name isAvailable isHeadOffice').sort({ isHeadOffice: -1, name: 1 }).lean();
  return { branches, names: new Map(branches.map((b) => [String(b._id), b.name])) };
};

const branchFilter = (req, res, headOffice) => {
  const value = req.query.branch;
  if (typeof value !== 'string' || !value) return {};
  if (!mongoose.isValidObjectId(value) || !inScope(req.user.branchScope, value)) {
    res.status(404).json({ message: 'Branch not found.' });
    return null;
  }
  const id = new mongoose.Types.ObjectId(value);
  return String(id) === String(headOffice._id) ? { $or: [{ branchId: id }, { branchId: null }] } : { branchId: id };
};

const dateFilter = (req, res) => {
  const from = parseDay(req.query.from, false);
  const to = parseDay(req.query.to, true);
  if (req.query.from && !from) {
    res.status(400).json({ message: 'Enter the start date as YYYY-MM-DD.' });
    return null;
  }
  if (req.query.to && !to) {
    res.status(400).json({ message: 'Enter the end date as YYYY-MM-DD.' });
    return null;
  }
  return from || to ? { createdAt: { ...(from ? { $gte: from } : {}), ...(to ? { $lt: to } : {}) } } : {};
};

const allOf = (parts) => {
  const list = parts.filter((f) => Object.keys(f).length);
  return list.length ? { $and: list } : {};
};

const money = (cents) => Math.round(cents) / 100;

const refundView = (r, names, headOfficeId) => {
  const branchId = branchOf(r, headOfficeId);
  return {
    _id: String(r._id),
    paymentId: String(r.paymentId),
    paymentReference: r.paymentReference,
    orderNumber: r.orderNumber,
    customer: r.customer,
    branchId,
    branchName: names.get(branchId) || null,
    amount: money(r.amountCents),
    currency: r.currency,
    status: r.status,
    reason: r.reason,
    requestedBy: r.requestedByName,
    requestedById: String(r.requestedBy),
    requestedAt: r.createdAt,
    reviewedBy: r.reviewedByName || null,
    reviewedAt: r.reviewedAt || null,
    reviewNote: r.reviewNote || null,
    sentBy: r.sentByName || null,
    sentAt: r.sentAt || null,
    sentVia: r.sentVia || null,
    sentReference: r.sentReference || null,
    sentNote: r.sentNote || null,
    customerNotified: r.customerNotified ?? null,
    withdrawnAt: r.withdrawnAt || null,
  };
};

// What this person can do with a refund, for the panel's buttons.
const refundActions = (r, req) => {
  const can = (p) => req.user.permissions.has(p);
  const own = String(r.requestedBy) === String(req.staff._id);
  return {
    approve: r.status === 'pending_approval' && can('payments.refund.approve') && !own,
    reject: r.status === 'pending_approval' && can('payments.refund.approve') && !own,
    withdraw: (r.status === 'pending_approval' && own) || (r.status === 'approved' && can('payments.refund.approve')),
    markSent: r.status === 'approved' && can('payments.refund.approve'),
    ownRequest: own,
  };
};

const sendRefundError = (res, err) => {
  if (err instanceof refunds.RefundError) return res.status(err.status).json({ message: err.message });
  throw err;
};

// --- Payments ---------------------------------------------------------------------------
const payments = express.Router();

const paymentSummary = (p, names, headOfficeId) => {
  const branchId = branchOf(p, headOfficeId);
  return {
    _id: String(p._id),
    reference: p.reference,
    orderNumber: p.order_id || null,
    customer: p.user_id,
    method: p.method,
    amount: p.amount,
    currency: p.currency,
    status: p.status,
    refunded: money(p.refunded_cents || 0),
    refundOpen: !!p.refund_open,
    branchId,
    branchName: names.get(branchId) || null,
    paidAt: p.paid_at || null,
    createdAt: p.createdAt,
  };
};

const loadScopedPayment = async (req, res) => {
  if (!mongoose.isValidObjectId(req.params.id)) {
    res.status(404).json({ message: 'Payment not found.' });
    return null;
  }
  const [payment, headOffice] = await Promise.all([Payment.findById(req.params.id).lean(), Shop.headOffice()]);
  if (!payment || !inScope(req.user.branchScope, branchOf(payment, headOffice._id))) {
    res.status(404).json({ message: 'Payment not found.' });
    return null;
  }
  return { payment, headOffice };
};

// GET / : ?q= reference, customer number, order number or Paynow reference; ?status=,
// ?method=, ?branch=, ?from=, ?to=, ?page=
payments.get('/', requirePermission('payments.view'), async (req, res, next) => {
  try {
    const headOffice = await Shop.headOffice();
    const base = [scopeFilter(req.user.branchScope, headOffice._id)];
    const branch = branchFilter(req, res, headOffice);
    if (!branch) return;
    base.push(branch);
    const dates = dateFilter(req, res);
    if (!dates) return;
    base.push(dates);
    const q = typeof req.query.q === 'string' ? req.query.q.trim().slice(0, 80) : '';
    if (q) {
      const re = new RegExp(escapeRegex(q), 'i');
      base.push({ $or: [{ reference: re }, { user_id: re }, { order_id: re }, { paynow_reference: re }] });
    }
    const method = typeof req.query.method === 'string' ? req.query.method : '';
    if (method && !Payment.METHODS.includes(method)) return res.status(400).json({ message: 'Unknown payment method.' });
    if (method) base.push({ method });
    const status = typeof req.query.status === 'string' ? req.query.status : '';
    if (status && !Payment.PAYMENT_STATUSES.includes(status) && status !== 'refunded') return res.status(400).json({ message: 'Unknown status.' });
    const statusFilter = status === 'refunded' ? { refunded_cents: { $gt: 0 } } : status ? { status } : {};
    const filter = allOf([...base, statusFilter]);
    const page = Math.max(1, Math.min(1000, parseInt(req.query.page, 10) || 1));

    const [list, total, grouped, refundedCount, { branches, names }] = await Promise.all([
      Payment.find(filter)
        .select('reference order_id user_id method amount currency status refunded_cents refund_open branchId paid_at createdAt')
        .sort({ createdAt: -1 })
        .skip((page - 1) * PAGE_SIZE)
        .limit(PAGE_SIZE)
        .lean(),
      Payment.countDocuments(filter),
      Payment.aggregate([{ $match: allOf(base) }, { $group: { _id: '$status', n: { $sum: 1 } } }]),
      Payment.countDocuments(allOf([...base, { refunded_cents: { $gt: 0 } }])),
      branchNames(),
    ]);
    const counts = Object.fromEntries(Payment.PAYMENT_STATUSES.map((s) => [s, 0]));
    for (const g of grouped) if (g._id in counts) counts[g._id] = g.n;
    counts.refunded = refundedCount;

    res.set('Cache-Control', 'no-store');
    res.json({
      payments: list.map((p) => paymentSummary(p, names, headOffice._id)),
      total,
      page,
      pageSize: PAGE_SIZE,
      counts,
      statuses: [...Payment.PAYMENT_STATUSES, 'refunded'],
      methods: Payment.METHODS,
      branches: branches.filter((b) => inScope(req.user.branchScope, b._id)).map((b) => ({ id: String(b._id), name: b.name })),
    });
  } catch (err) {
    next(err);
  }
});

const paymentDetail = async (payment, req, headOffice) => {
  const [{ names }, order, list] = await Promise.all([
    branchNames(),
    payment.order_id ? Order.findOne({ order_id: payment.order_id }).select('order_id status refund_status').lean() : null,
    Refund.find({ paymentId: payment._id }).sort({ createdAt: -1 }).lean(),
  ]);
  const can = (p) => req.user.permissions.has(p);
  const refundable = refunds.refundableCents(payment);
  return {
    ...paymentSummary(payment, names, headOffice._id),
    paidFrom: payment.phone || null,
    paynowReference: payment.paynow_reference || null,
    subtotal: payment.subtotal,
    discountCode: payment.discount_code || null,
    discountAmount: payment.discount_amount || 0,
    items: (payment.items || []).map((i) => ({ name: i.product?.name || 'Product', quantity: i.quantity, total: i.total })),
    failureReason: payment.failure_reason || null,
    expiresAt: payment.expires_at,
    events: (payment.events || []).map((e) => ({ at: e.at, source: e.source, status: e.status || null, note: e.note || null })),
    order: order ? { _id: String(order._id), orderNumber: order.order_id, status: order.status, refundStatus: order.refund_status || null } : null,
    refundable: money(refundable),
    refunds: list.map((r) => ({ ...refundView(r, names, headOffice._id), actions: refundActions(r, req) })),
    canRequestRefund: can('payments.refund.initiate') && payment.status === 'paid' && !payment.refund_open && refundable > 0,
  };
};

// GET /:id : one payment with its Paynow history, order and refunds.
payments.get('/:id', requirePermission('payments.view'), async (req, res, next) => {
  try {
    const found = await loadScopedPayment(req, res);
    if (!found) return;
    res.set('Cache-Control', 'no-store');
    res.json(await paymentDetail(found.payment, req, found.headOffice));
  } catch (err) {
    next(err);
  }
});

// POST /:id/refunds { amount, reason } : ask for a refund. It waits for another approver.
payments.post('/:id/refunds', requirePermission('payments.refund.initiate'), async (req, res, next) => {
  try {
    const found = await loadScopedPayment(req, res);
    if (!found) return;
    let refund;
    try {
      refund = await refunds.request(found.payment, { amount: req.body?.amount, reason: req.body?.reason, actor: req.staff });
    } catch (err) {
      return sendRefundError(res, err);
    }
    if (!(await audited(req, res, {
      action: 'REFUND_REQUESTED',
      resourceType: 'payment',
      resourceId: found.payment._id,
      branchId: refund.branchId,
      after: { refundId: String(refund._id), amount: money(refund.amountCents), status: refund.status },
      reason: refund.reason,
    }))) return;
    const payment = await Payment.findById(found.payment._id).lean();
    res.status(201).json(await paymentDetail(payment, req, found.headOffice));
  } catch (err) {
    next(err);
  }
});

// --- Refunds -------------------------------------------------------------------------------
const refundRouter = express.Router();

// GET / : ?status= (default: open ones), ?branch=, ?page=
refundRouter.get('/', requirePermission('payments.view'), async (req, res, next) => {
  try {
    const headOffice = await Shop.headOffice();
    const base = [scopeFilter(req.user.branchScope, headOffice._id)];
    const branch = branchFilter(req, res, headOffice);
    if (!branch) return;
    base.push(branch);
    const status = typeof req.query.status === 'string' ? req.query.status : 'open';
    if (status !== 'open' && status !== 'all' && !Refund.REFUND_STATUSES.includes(status)) return res.status(400).json({ message: 'Unknown status.' });
    const statusFilter = status === 'open' ? { status: { $in: Refund.OPEN_STATUSES } } : status === 'all' ? {} : { status };
    const filter = allOf([...base, statusFilter]);
    const page = Math.max(1, Math.min(1000, parseInt(req.query.page, 10) || 1));
    const [list, total, grouped, { names }] = await Promise.all([
      Refund.find(filter).sort({ createdAt: -1 }).skip((page - 1) * PAGE_SIZE).limit(PAGE_SIZE).lean(),
      Refund.countDocuments(filter),
      Refund.aggregate([{ $match: allOf(base) }, { $group: { _id: '$status', n: { $sum: 1 } } }]),
      branchNames(),
    ]);
    const counts = Object.fromEntries(Refund.REFUND_STATUSES.map((s) => [s, 0]));
    for (const g of grouped) if (g._id in counts) counts[g._id] = g.n;
    res.set('Cache-Control', 'no-store');
    res.json({
      refunds: list.map((r) => ({ ...refundView(r, names, headOffice._id), actions: refundActions(r, req) })),
      total,
      page,
      pageSize: PAGE_SIZE,
      counts,
      sentVia: refunds.SENT_VIA,
    });
  } catch (err) {
    next(err);
  }
});

const loadScopedRefund = async (req, res) => {
  if (!mongoose.isValidObjectId(req.params.id)) {
    res.status(404).json({ message: 'Refund not found.' });
    return null;
  }
  const [refund, headOffice] = await Promise.all([Refund.findById(req.params.id).lean(), Shop.headOffice()]);
  if (!refund || !inScope(req.user.branchScope, branchOf(refund, headOffice._id))) {
    res.status(404).json({ message: 'Refund not found.' });
    return null;
  }
  return { refund, headOffice };
};

// One route per step. Each loads the refund in scope, applies the rule, audits, answers.
const step = (permission, action, run) =>
  refundRouter.post(`/:id/${action.path}`, requireAnyPermission(...permission), async (req, res, next) => {
    try {
      const found = await loadScopedRefund(req, res);
      if (!found) return;
      let result;
      try {
        result = await run(found.refund, req);
      } catch (err) {
        return sendRefundError(res, err);
      }
      const refund = result.refund || result;
      if (!(await audited(req, res, {
        action: action.audit,
        resourceType: 'refund',
        resourceId: refund._id,
        branchId: refund.branchId,
        before: { status: found.refund.status },
        after: {
          status: refund.status,
          amount: money(refund.amountCents),
          paymentReference: refund.paymentReference,
          ...(refund.sentReference ? { sentVia: refund.sentVia, sentReference: refund.sentReference, customerNotified: refund.customerNotified } : {}),
        },
        reason: refund.reviewNote || refund.sentNote || undefined,
      }))) return;
      const { names } = await branchNames();
      res.json({ ...refundView(refund, names, found.headOffice._id), actions: refundActions(refund, req) });
    } catch (err) {
      next(err);
    }
  });

step(['payments.refund.approve'], { path: 'approve', audit: 'REFUND_APPROVED' }, (r, req) => refunds.approve(r, { actor: req.staff, note: req.body?.note }));
step(['payments.refund.approve'], { path: 'reject', audit: 'REFUND_REJECTED' }, (r, req) => refunds.reject(r, { actor: req.staff, note: req.body?.note }));
step(['payments.refund.initiate', 'payments.refund.approve'], { path: 'withdraw', audit: 'REFUND_WITHDRAWN' }, (r, req) =>
  refunds.withdraw(r, { actor: req.staff, note: req.body?.note, canApprove: req.user.permissions.has('payments.refund.approve') })
);
step(['payments.refund.approve'], { path: 'sent', audit: 'REFUND_SENT' }, (r, req) =>
  refunds.markSent(r, { actor: req.staff, via: req.body?.via, reference: req.body?.reference, note: req.body?.note })
);

module.exports = { payments, refunds: refundRouter };
