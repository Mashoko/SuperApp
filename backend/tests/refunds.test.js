// Phase 7: payments for staff and the manual refund workflow.
const request = require('supertest');
const mongoose = require('mongoose');
const { MongoMemoryServer } = require('mongodb-memory-server');
const { createStaff } = require('./helpers/staff');
const { createAppUserWithToken } = require('./helpers/app_user');

let mongoServer;
let app;
let Payment;
let Order;
let Refund;
let Shop;
let AuditLog;
let Notification;

const bearer = (t) => ({ Authorization: `Bearer ${t}` });

beforeAll(async () => {
  mongoServer = await MongoMemoryServer.create();
  process.env.MONGO_URI = mongoServer.getUri();
  app = require('../index');
  Payment = require('../models/payment.model');
  Order = require('../models/order.model');
  Refund = require('../models/refund.model');
  Shop = require('../models/shop.model');
  AuditLog = require('../audit/audit_log.model');
  Notification = require('../kyc/models/notification.model');
  await new Promise((resolve) => {
    if (mongoose.connection.readyState === 1) return resolve();
    mongoose.connection.once('open', resolve);
  });
  await Payment.init();
  await Shop.syncIndexes();
});

afterEach(async () => {
  const names = ['users', 'appusers', 'payments', 'orders', 'refunds', 'auditlogs', 'shops', 'notifications'];
  await Promise.all(names.map((n) => mongoose.connection.collection(n).deleteMany({})));
});

afterAll(async () => {
  await mongoose.disconnect();
  await mongoServer.stop();
});

let seq = 0;
const paidPayment = async (extra = {}) => {
  seq += 1;
  const reference = `SA-${String(seq).padStart(16, '0')}`;
  const amount = extra.amount ?? 30;
  const payment = await Payment.create({
    reference,
    user_id: extra.user_id || `+26377450${String(seq).padStart(4, '0')}`,
    purpose: 'shop_order',
    method: 'ecocash',
    phone: '0771234567',
    amount,
    subtotal: amount,
    items: [{ product: { name: 'Phone' }, quantity: 1, total: amount }],
    status: 'paid',
    paid_at: new Date(),
    expires_at: new Date(),
    order_id: `order_${reference}`,
    poll_url: 'https://www.paynow.co.zw/Interface/CheckPayment/?guid=secret-guid',
    ...extra,
  });
  await Order.create({
    order_id: `order_${reference}`,
    user_id: payment.user_id,
    items: [{ product: { name: 'Phone' }, quantity: 1, total: amount }],
    total_amount: amount,
    payment_reference: reference,
    payment_status: 'paid',
    status: 'cancelled',
    refund_status: 'due',
    branchId: extra.branchId,
  });
  return payment;
};

const ask = (token, paymentId, body) => request(app).post(`/api/admin/payments/${paymentId}/refunds`).set(bearer(token)).send(body);
const act = (token, refundId, what, body = {}) => request(app).post(`/api/admin/refunds/${refundId}/${what}`).set(bearer(token)).send(body);
const latestRefund = async () => Refund.findOne().sort({ createdAt: -1 }).lean();

describe('refund workflow', () => {
  test('request, approve by someone else, record as sent: only then refunded, customer told', async () => {
    const { appUser } = await createAppUserWithToken({ sipUsername: '+263774501111' });
    const manager = await createStaff('shop_manager');
    const owner = await createStaff('owner');
    const payment = await paidPayment({ user_id: appUser.sipUsername });

    const asked = await ask(manager.token, payment._id, { amount: '30.00', reason: 'Order cancelled, customer moved' });
    expect(asked.status).toBe(201);
    expect(asked.body.refunds[0]).toMatchObject({ status: 'pending_approval', amount: 30, requestedBy: expect.any(String) });
    expect(asked.body.refunded).toBe(0);
    const refund = await latestRefund();

    // Not refunded yet: nothing counted, customer not told, order still "due".
    expect((await Payment.findById(payment._id).lean()).refunded_cents).toBe(0);
    expect(await Notification.countDocuments()).toBe(0);

    const self = await act(manager.token, refund._id, 'approve');
    expect(self.status).toBe(403);
    expect(self.body.message).toMatch(/own refund request/);

    const approved = await act(owner.token, refund._id, 'approve', { note: 'Checked the order' });
    expect(approved.status).toBe(200);
    expect(approved.body.status).toBe('approved');
    expect((await Payment.findById(payment._id).lean()).refunded_cents).toBe(0);

    expect((await act(owner.token, refund._id, 'sent', { via: 'ecocash' })).status).toBe(400);
    const sent = await act(owner.token, refund._id, 'sent', { via: 'ecocash', reference: 'MP231210.1234.A56789' });
    expect(sent.status).toBe(200);
    expect(sent.body).toMatchObject({ status: 'sent', sentReference: 'MP231210.1234.A56789', customerNotified: true });

    const after = await Payment.findById(payment._id).lean();
    expect(after).toMatchObject({ status: 'paid', refunded_cents: 3000, refund_open: false });
    const order = await Order.findOne({ order_id: payment.order_id }).lean();
    expect(order).toMatchObject({ refund_status: 'refunded', payment_status: 'paid' });
    const note = await Notification.findOne({ appUserId: appUser._id }).lean();
    expect(note).toMatchObject({ kind: 'REFUND_SENT', title: 'Refund sent' });
    expect(note.body).toContain('US$30.00');
    expect(note.body).toContain(payment.reference);

    const actions = (await AuditLog.find().sort({ timestamp: 1 }).lean()).map((a) => a.action);
    expect(actions).toEqual(['REFUND_REQUESTED', 'REFUND_APPROVED', 'REFUND_SENT']);

    // Sent twice? No.
    expect((await act(owner.token, refund._id, 'sent', { via: 'ecocash', reference: 'again' })).status).toBe(409);
  });

  test('partial refunds never add up to more than was paid', async () => {
    const manager = await createStaff('shop_manager');
    const owner = await createStaff('owner');
    const payment = await paidPayment({ amount: 30 });

    expect((await ask(manager.token, payment._id, { amount: '30.01', reason: 'x' })).status).toBe(409);
    expect((await ask(manager.token, payment._id, { amount: '10', reason: 'One item damaged' })).status).toBe(201);
    const second = await ask(manager.token, payment._id, { amount: '5', reason: 'Another' });
    expect(second.status).toBe(409);
    expect(second.body.message).toMatch(/already has a refund in progress/);

    const first = await latestRefund();
    await act(owner.token, first._id, 'approve');
    await act(owner.token, first._id, 'sent', { via: 'paynow', reference: 'PN-REF-1' });
    expect((await Order.findOne({ order_id: payment.order_id }).lean()).refund_status).toBe('partly_refunded');

    const over = await ask(manager.token, payment._id, { amount: '20.01', reason: 'Rest' });
    expect(over.status).toBe(409);
    expect(over.body.message).toMatch(/Only \$20\.00 is left/);
    expect((await ask(manager.token, payment._id, { amount: '20', reason: 'Rest of the order' })).status).toBe(201);
    const rest = await latestRefund();
    await act(owner.token, rest._id, 'approve');
    await act(owner.token, rest._id, 'sent', { via: 'paynow', reference: 'PN-REF-2' });
    const full = await request(app).get(`/api/admin/payments/${payment._id}`).set(bearer(owner.token));
    expect(full.body).toMatchObject({ refunded: 30, refundable: 0, canRequestRefund: false });
    expect((await ask(owner.token, payment._id, { amount: '0.01', reason: 'x' })).body.message).toMatch(/refunded in full/);
  });

  test('two requests at the same moment: only one holds the money', async () => {
    const manager = await createStaff('shop_manager');
    const owner = await createStaff('owner');
    const payment = await paidPayment({ amount: 30 });
    const results = await Promise.all([
      ask(manager.token, payment._id, { amount: '30', reason: 'a' }),
      ask(owner.token, payment._id, { amount: '30', reason: 'b' }),
    ]);
    expect(results.map((r) => r.status).sort()).toEqual([201, 409]);
    expect(await Refund.countDocuments()).toBe(1);
    expect((await Payment.findById(payment._id).lean()).refund_held_cents).toBe(3000);
  });

  test('rejecting or withdrawing frees the amount again', async () => {
    const manager = await createStaff('shop_manager');
    const owner = await createStaff('owner');
    const payment = await paidPayment({ amount: 30 });
    await ask(manager.token, payment._id, { amount: '30', reason: 'Wrong order' });
    let refund = await latestRefund();
    expect((await act(owner.token, refund._id, 'reject')).status).toBe(400);
    expect((await act(manager.token, refund._id, 'reject', { note: 'x' })).status).toBe(403);
    const rejected = await act(owner.token, refund._id, 'reject', { note: 'Customer collected the order' });
    expect(rejected.body.status).toBe('rejected');
    expect((await Payment.findById(payment._id).lean()).refund_held_cents).toBe(0);
    expect((await act(owner.token, refund._id, 'approve')).status).toBe(409);

    await ask(manager.token, payment._id, { amount: '30', reason: 'Try again' });
    refund = await latestRefund();
    const withdrawn = await act(manager.token, refund._id, 'withdraw');
    expect(withdrawn.body.status).toBe('withdrawn');
    expect((await Payment.findById(payment._id).lean())).toMatchObject({ refund_held_cents: 0, refund_open: false });
    expect(await AuditLog.countDocuments({ action: { $in: ['REFUND_REJECTED', 'REFUND_WITHDRAWN'] } })).toBe(2);

    // Someone else's pending request: an approver rejects it, they cannot withdraw it.
    await ask(manager.token, payment._id, { amount: '30', reason: 'Third try' });
    refund = await latestRefund();
    expect((await act(owner.token, refund._id, 'withdraw', { note: 'x' })).status).toBe(403);
    // Approved but not sent yet: an approver can withdraw it, with a reason.
    await act(owner.token, refund._id, 'approve');
    expect((await act(manager.token, refund._id, 'withdraw')).status).toBe(400);
    const pulled = await act(manager.token, refund._id, 'withdraw', { note: 'Customer collected the order after all' });
    expect(pulled.body.status).toBe('withdrawn');
    expect((await Payment.findById(payment._id).lean())).toMatchObject({ refund_held_cents: 0, refunded_cents: 0, refund_open: false });
  });

  test('only paid payments, valid amounts and a reason', async () => {
    const manager = await createStaff('shop_manager');
    const failed = await paidPayment({ status: 'failed' });
    expect((await ask(manager.token, failed._id, { amount: '1', reason: 'x' })).status).toBe(409);
    const paid = await paidPayment();
    for (const amount of ['', 'abc', '-5', '0', '1.234', 1e9]) {
      expect((await ask(manager.token, paid._id, { amount, reason: 'x' })).status).toBe(400);
    }
    expect((await ask(manager.token, paid._id, { amount: '5' })).status).toBe(400);
  });
});

describe('access', () => {
  test('fulfilment and marketing cannot see payments or refund; no token is 401', async () => {
    const payment = await paidPayment();
    for (const role of ['orders_fulfilment', 'marketing', 'catalogue_editor']) {
      const { token } = await createStaff(role);
      expect((await request(app).get('/api/admin/payments').set(bearer(token))).status).toBe(403);
      expect((await ask(token, payment._id, { amount: '1', reason: 'x' })).status).toBe(403);
    }
    expect((await request(app).get('/api/admin/payments')).status).toBe(401);
    expect((await request(app).get('/api/admin/refunds')).status).toBe(401);
    expect((await request(app).post('/api/admin/refunds/000000000000000000000000/sent').send({})).status).toBe(401);
  });

  test('branch staff see only their branch payments and refunds', async () => {
    const a = await Shop.create({ name: 'Avondale', location: 'Harare' });
    const b = await Shop.create({ name: 'Bulawayo', location: 'Bulawayo' });
    const mine = await paidPayment({ branchId: a._id });
    const other = await paidPayment({ branchId: b._id });
    const manager = await createStaff('shop_manager', { allBranches: false, assignedBranches: [a._id] });
    const list = await request(app).get('/api/admin/payments').set(bearer(manager.token));
    expect(list.body.payments.map((p) => p.reference)).toEqual([mine.reference]);
    expect((await request(app).get(`/api/admin/payments/${other._id}`).set(bearer(manager.token))).status).toBe(404);
    expect((await ask(manager.token, other._id, { amount: '1', reason: 'x' })).status).toBe(404);

    const owner = await createStaff('owner');
    await ask(owner.token, other._id, { amount: '1', reason: 'x' });
    const refund = await latestRefund();
    expect((await act(manager.token, refund._id, 'approve')).status).toBe(404);
    expect((await request(app).get('/api/admin/refunds').set(bearer(manager.token))).body.total).toBe(0);
  });

  test('payment detail leaves out Paynow poll links and app-only data', async () => {
    const owner = await createStaff('owner');
    const payment = await paidPayment();
    const res = await request(app).get(`/api/admin/payments/${payment._id}`).set(bearer(owner.token));
    expect(res.status).toBe(200);
    expect(res.body).toMatchObject({ reference: payment.reference, paidFrom: '0771234567', order: { orderNumber: payment.order_id, refundStatus: 'due' } });
    expect(JSON.stringify(res.body)).not.toMatch(/secret-guid|poll_url|redirect_url/);
  });

  test('search and filters', async () => {
    const owner = await createStaff('owner');
    const p1 = await paidPayment({ user_id: '+263779998877' });
    await paidPayment({ status: 'failed' });
    const byCustomer = await request(app).get('/api/admin/payments?q=9998877').set(bearer(owner.token));
    expect(byCustomer.body.payments.map((p) => p.reference)).toEqual([p1.reference]);
    const failed = await request(app).get('/api/admin/payments?status=failed').set(bearer(owner.token));
    expect(failed.body.total).toBe(1);
    expect(failed.body.counts).toMatchObject({ paid: 1, failed: 1 });
    expect((await request(app).get('/api/admin/payments?status=bogus').set(bearer(owner.token))).status).toBe(400);
  });

  test('the app payment view is unchanged', async () => {
    const { appUser, token } = await createAppUserWithToken({ sipUsername: '+263774502222' });
    const payment = await paidPayment({ user_id: appUser.sipUsername });
    const res = await request(app).get(`/api/payments/${payment.reference}`).set(bearer(token));
    expect(res.status).toBe(200);
    expect(Object.keys(res.body.payment || res.body)).not.toEqual(expect.arrayContaining(['refund_held_cents']));
    expect(JSON.stringify(res.body)).not.toMatch(/refund/);
  });
});
