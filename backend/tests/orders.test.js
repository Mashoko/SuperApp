// Phase 6: order status rules, cancellation, branch scope and the staff orders API.
const request = require('supertest');
const mongoose = require('mongoose');
const { MongoMemoryServer } = require('mongodb-memory-server');
const { createStaff } = require('./helpers/staff');
const { createAppUserWithToken } = require('./helpers/app_user');

const POLL = (ref) => `https://www.paynow.co.zw/Interface/CheckPayment/?guid=${ref}`;

let mongoServer;
let app;
let client;
let Product;
let Shop;
let Movement;
let Payment;
let Order;
let Cart;
let AuditLog;

const bearer = (t) => ({ Authorization: `Bearer ${t}` });

beforeAll(async () => {
  mongoServer = await MongoMemoryServer.create();
  process.env.MONGO_URI = mongoServer.getUri();
  app = require('../index');
  client = require('../payments/paynow.client');
  Product = require('../models/product.model');
  Shop = require('../models/shop.model');
  Movement = require('../models/inventory_movement.model');
  Payment = require('../models/payment.model');
  Order = require('../models/order.model');
  Cart = require('../models/cart.model');
  AuditLog = require('../audit/audit_log.model');
  await new Promise((resolve) => {
    if (mongoose.connection.readyState === 1) return resolve();
    mongoose.connection.once('open', resolve);
  });
  await Payment.init();
  await Shop.syncIndexes();
});

let pollMock;
beforeEach(() => {
  jest.spyOn(client, 'isConfigured').mockReturnValue(true);
  jest.spyOn(client, 'initiate').mockImplementation(async ({ reference }) => ({ pollUrl: POLL(reference), instructions: 'Dial *151#', paynowReference: 'PN-1' }));
  pollMock = jest.spyOn(client, 'poll').mockResolvedValue({ status: 'sent' });
});

afterEach(async () => {
  jest.restoreAllMocks();
  const names = ['users', 'appusers', 'products', 'inventorymovements', 'payments', 'orders', 'carts', 'auditlogs', 'shops'];
  await Promise.all(names.map((n) => mongoose.connection.collection(n).deleteMany({})));
});

afterAll(async () => {
  await mongoose.disconnect();
  await mongoServer.stop();
});

let seq = 0;
const makeOrder = (extra = {}) => {
  seq += 1;
  return Order.create({
    order_id: `order_test_${seq}`,
    user_id: `+2637740000${String(seq).padStart(2, '0')}`,
    items: [{ product: { _id: new mongoose.Types.ObjectId(), name: 'Phone', price: 5 }, quantity: 2, total: 10 }],
    total_amount: 10,
    payment_status: 'paid',
    status: 'confirmed',
    ...extra,
  });
};
const move = (token, id, to, note) => request(app).post(`/api/admin/orders/${id}/status`).set(bearer(token)).send({ to, ...(note ? { note } : {}) });
const cancel = (token, id, reason) => request(app).post(`/api/admin/orders/${id}/cancel`).set(bearer(token)).send(reason === undefined ? {} : { reason });
const stockOf = async (id) => (await Product.findById(id).lean()).stock;

// A real paid order made through checkout, so its stock was held and kept.
const paidOrder = async (product, quantity) => {
  seq += 1;
  const { appUser, token } = await createAppUserWithToken({ sipUsername: `+26377420${String(seq).padStart(4, '0')}` });
  await Cart.create({ userId: appUser.sipUsername, items: [{ productId: product._id, quantity }] });
  const res = await request(app).post('/api/payments/shop/checkout').set(bearer(token)).send({ method: 'ecocash', phone: '0770000000' });
  expect(res.status).toBe(201);
  const { reference } = res.body.payment;
  pollMock.mockResolvedValue({ status: 'paid', amount: (product.price * quantity).toFixed(2), reference });
  await request(app).get(`/api/payments/${reference}`).set(bearer(token));
  return Order.findOne({ payment_reference: reference }).lean();
};

describe('status steps', () => {
  test('fulfilment moves an order forward one step at a time to delivered', async () => {
    const worker = await createStaff('orders_fulfilment');
    const order = await makeOrder();
    for (const to of ['processing', 'shipped', 'delivered']) {
      const res = await move(worker.token, order._id, to);
      expect(res.status).toBe(200);
      expect(res.body.status).toBe(to);
    }
    const saved = await Order.findById(order._id).lean();
    expect(saved.status_history.map((h) => `${h.from}>${h.to}`)).toEqual(['confirmed>processing', 'processing>shipped', 'shipped>delivered']);
    expect(saved.status_history.every((h) => String(h.actorId) === String(worker.user._id) && h.at)).toBe(true);
    expect(await AuditLog.countDocuments({ action: 'ORDER_STATUS_CHANGED', resourceId: order._id })).toBe(3);
  });

  test('no skipping steps, even for the owner', async () => {
    const owner = await createStaff('owner');
    const order = await makeOrder();
    const res = await move(owner.token, order._id, 'delivered');
    expect(res.status).toBe(409);
    expect(res.body.message).toMatch(/can only move to processing/);
    expect((await move(owner.token, order._id, 'shipped')).status).toBe(409);
    expect((await Order.findById(order._id).lean()).status).toBe('confirmed');
  });

  test('an unpaid order cannot be confirmed', async () => {
    const owner = await createStaff('owner');
    const order = await makeOrder({ status: 'pending', payment_status: 'pending' });
    const res = await move(owner.token, order._id, 'confirmed');
    expect(res.status).toBe(409);
    expect(res.body.message).toMatch(/not been paid/);
    const detail = await request(app).get(`/api/admin/orders/${order._id}`).set(bearer(owner.token));
    expect(detail.body.actions.next).toBeNull();
  });

  test('fulfilment cannot move an order back; a manager can, with a reason', async () => {
    const worker = await createStaff('orders_fulfilment');
    const manager = await createStaff('shop_manager');
    const order = await makeOrder({ status: 'shipped' });
    expect((await move(worker.token, order._id, 'processing', 'wrong parcel')).status).toBe(403);
    const noReason = await move(manager.token, order._id, 'processing');
    expect(noReason.status).toBe(400);
    const res = await move(manager.token, order._id, 'processing', 'Courier returned it');
    expect(res.status).toBe(200);
    expect(res.body.history.at(-1)).toMatchObject({ from: 'shipped', to: 'processing', note: 'Courier returned it' });
    const entry = await AuditLog.findOne({ action: 'ORDER_STATUS_CHANGED' }).lean();
    expect(entry.reason).toBe('Courier returned it');
  });

  test('cancelled and delivered are final for forward moves', async () => {
    const owner = await createStaff('owner');
    const done = await makeOrder({ status: 'cancelled' });
    expect((await move(owner.token, done._id, 'confirmed')).status).toBe(409);
    expect((await move(owner.token, done._id, 'cancelled')).status).toBe(400);
  });

  test('two people pressing the same button: only one change lands', async () => {
    const a = await createStaff('orders_fulfilment');
    const b = await createStaff('orders_fulfilment');
    const order = await makeOrder();
    const results = await Promise.all([move(a.token, order._id, 'processing'), move(b.token, order._id, 'processing')]);
    expect(results.map((r) => r.status).sort()).toEqual([200, 409]);
    expect((await Order.findById(order._id).lean()).status_history).toHaveLength(1);
  });

  test('roles without orders.status.update are refused, and no token is 401', async () => {
    const order = await makeOrder();
    const editor = await createStaff('catalogue_editor');
    expect((await move(editor.token, order._id, 'processing')).status).toBe(403);
    expect((await request(app).post(`/api/admin/orders/${order._id}/status`).send({ to: 'processing' })).status).toBe(401);
    expect((await request(app).get('/api/admin/orders')).status).toBe(401);
  });
});

describe('cancelling', () => {
  test('needs orders.cancel and a reason', async () => {
    const worker = await createStaff('orders_fulfilment');
    const manager = await createStaff('shop_manager');
    const order = await makeOrder({ payment_status: 'pending', status: 'pending' });
    expect((await cancel(worker.token, order._id, 'x')).status).toBe(403);
    expect((await cancel(manager.token, order._id)).status).toBe(400);
    const res = await cancel(manager.token, order._id, 'Customer asked');
    expect(res.status).toBe(200);
    expect(res.body).toMatchObject({ status: 'cancelled', cancelReason: 'Customer asked', refundStatus: null });
    expect(await AuditLog.countDocuments({ action: 'ORDER_CANCELLED' })).toBe(1);
  });

  test('shipped and delivered orders cannot be cancelled', async () => {
    const owner = await createStaff('owner');
    for (const status of ['shipped', 'delivered']) {
      const order = await makeOrder({ status });
      const res = await cancel(owner.token, order._id, 'too late');
      expect(res.status).toBe(409);
    }
  });

  test('a paid order returns its stock once and marks a refund due', async () => {
    const owner = await createStaff('owner');
    const p = await Product.create({ name: 'Phone', price: 5, stock: 5, status: 'published' });
    const order = await paidOrder(p, 2);
    expect(order.status).toBe('confirmed');
    expect(await stockOf(p._id)).toBe(3);

    const res = await cancel(owner.token, order._id, 'Out of delivery area');
    expect(res.status).toBe(200);
    expect(res.body).toMatchObject({ status: 'cancelled', refundStatus: 'due', stockReturned: true });
    expect(await stockOf(p._id)).toBe(5);
    const back = await Movement.findOne({ type: 'order_cancelled' }).lean();
    expect(back).toMatchObject({ change: 2, reference: order.order_id, reason: 'Out of delivery area', actorName: expect.any(String) });

    expect((await cancel(owner.token, order._id, 'again')).status).toBe(409);
    expect(await stockOf(p._id)).toBe(5);
    const entry = await AuditLog.findOne({ action: 'ORDER_CANCELLED' }).lean();
    expect(entry.after).toMatchObject({ refundStatus: 'due', stockReturned: [{ productId: String(p._id), quantity: 2 }] });
  });

  test('stock that was never taken (shortage) is not returned', async () => {
    const owner = await createStaff('owner');
    const p = await Product.create({ name: 'Phone', price: 5, stock: 0, status: 'published' });
    await Payment.create({
      reference: 'ref-short',
      user_id: '+263774000999',
      purpose: 'shop_order',
      method: 'ecocash',
      amount: 10,
      subtotal: 10,
      items: [],
      expires_at: new Date(),
      status: 'paid',
      poll_url: POLL('ref-short'),
      stock_lines: [{ productId: p._id, quantity: 2 }],
      stock_released: true,
      stock_retaken: true,
    });
    const order = await makeOrder({ payment_reference: 'ref-short', stock_shortages: [{ productId: p._id, quantity: 2, available: 0 }] });
    expect((await cancel(owner.token, order._id, 'No stock')).status).toBe(200);
    expect(await stockOf(p._id)).toBe(0);
    expect(await Movement.countDocuments({ type: 'order_cancelled' })).toBe(0);
  });

  test('the old PATCH route follows the same rules', async () => {
    const worker = await createStaff('orders_fulfilment');
    const manager = await createStaff('shop_manager');
    const order = await makeOrder();
    const url = `/api/orders/${order._id}/status`;
    expect((await request(app).patch(url).set(bearer(worker.token)).send({ status: 'delivered' })).status).toBe(409);
    const ok = await request(app).patch(url).set(bearer(worker.token)).send({ status: 'processing' });
    expect(ok.status).toBe(200);
    expect(ok.body.status).toBe('processing');
    expect(ok.body.status_history).toBeUndefined();
    expect((await request(app).patch(url).set(bearer(manager.token)).send({ status: 'cancelled' })).status).toBe(400);
    expect((await request(app).patch(url).set(bearer(manager.token)).send({ status: 'cancelled', reason: 'Duplicate' })).status).toBe(200);
  });
});

describe('orders list and detail', () => {
  test('search, filter and counts, limited to the staff member\'s branches', async () => {
    const headOffice = await Shop.headOffice();
    const a = await Shop.create({ name: 'Avondale', location: 'Harare' });
    const b = await Shop.create({ name: 'Bulawayo', location: 'Bulawayo' });
    await makeOrder({ order_id: 'order_alpha', user_id: '+263771111111', branchId: a._id });
    await makeOrder({ order_id: 'order_beta', user_id: '+263772222222', branchId: a._id, status: 'shipped' });
    await makeOrder({ order_id: 'order_gamma', user_id: '+263773333333', branchId: b._id });
    await makeOrder({ order_id: 'order_head', user_id: '+263774444444' });

    const owner = await createStaff('owner');
    const all = await request(app).get('/api/admin/orders').set(bearer(owner.token));
    expect(all.status).toBe(200);
    expect(all.body.total).toBe(4);
    expect(all.body.counts).toMatchObject({ confirmed: 3, shipped: 1 });
    expect(all.body.orders.find((o) => o.orderId === 'order_head').branchName).toBe(headOffice.name);

    const worker = await createStaff('orders_fulfilment', { allBranches: false, assignedBranches: [a._id] });
    const mine = await request(app).get('/api/admin/orders').set(bearer(worker.token));
    expect(mine.body.orders.map((o) => o.orderId).sort()).toEqual(['order_alpha', 'order_beta']);
    expect(mine.body.branches.map((x) => x.name)).toEqual(['Avondale']);

    const byCustomer = await request(app).get('/api/admin/orders?q=2222').set(bearer(worker.token));
    expect(byCustomer.body.orders.map((o) => o.orderId)).toEqual(['order_beta']);
    const byNumber = await request(app).get('/api/admin/orders?q=alpha').set(bearer(worker.token));
    expect(byNumber.body.orders.map((o) => o.orderId)).toEqual(['order_alpha']);
    const byStatus = await request(app).get('/api/admin/orders?status=shipped').set(bearer(owner.token));
    expect(byStatus.body.orders.map((o) => o.orderId)).toEqual(['order_beta']);
    const byBranch = await request(app).get(`/api/admin/orders?branch=${b._id}`).set(bearer(owner.token));
    expect(byBranch.body.orders.map((o) => o.orderId)).toEqual(['order_gamma']);
    expect((await request(app).get(`/api/admin/orders?branch=${b._id}`).set(bearer(worker.token))).status).toBe(404);
    expect((await request(app).get('/api/admin/orders?q=gamma').set(bearer(worker.token))).body.total).toBe(0);

    const gamma = await Order.findOne({ order_id: 'order_gamma' }).lean();
    expect((await request(app).get(`/api/admin/orders/${gamma._id}`).set(bearer(worker.token))).status).toBe(404);
    expect((await move(worker.token, gamma._id, 'processing')).status).toBe(404);
  });

  test('date filter uses whole days', async () => {
    const owner = await createStaff('owner');
    const old = await makeOrder();
    await Order.collection.updateOne({ _id: old._id }, { $set: { createdAt: new Date('2026-11-01T10:00:00Z') } });
    await makeOrder();
    const res = await request(app).get('/api/admin/orders?from=2026-11-01&to=2026-11-01').set(bearer(owner.token));
    expect(res.body.orders.map((o) => o._id)).toEqual([String(old._id)]);
    expect((await request(app).get('/api/admin/orders?from=yesterday').set(bearer(owner.token))).status).toBe(400);
  });

  test('detail shows items, address, payment and history, and nothing from the customer account', async () => {
    const owner = await createStaff('owner');
    const p = await Product.create({ name: 'Desk phone', price: 5, stock: 5, status: 'published' });
    const order = await paidOrder(p, 1);
    await Order.updateOne({ _id: order._id }, { shipping_address: '12 Main St' });
    const res = await request(app).get(`/api/admin/orders/${order._id}`).set(bearer(owner.token));
    expect(res.status).toBe(200);
    expect(res.body).toMatchObject({ orderId: order.order_id, shippingAddress: '12 Main St', paymentStatus: 'paid' });
    expect(res.body.items[0]).toMatchObject({ name: 'Desk phone', quantity: 1 });
    expect(res.body.payment).toMatchObject({ reference: order.payment_reference, status: 'paid', method: 'ecocash' });
    expect(res.body.actions).toEqual({ next: 'processing', back: null, cancel: true });
    const text = JSON.stringify(res.body);
    expect(text).not.toMatch(/kyc|poll_url|nationalId|password/i);
  });

  test('the app still sees its orders, without staff-only fields', async () => {
    const owner = await createStaff('owner');
    const { appUser, token } = await createAppUserWithToken({ sipUsername: '+263774555555' });
    const order = await makeOrder({ user_id: appUser.sipUsername });
    await move(owner.token, order._id, 'processing');
    const res = await request(app).get('/api/orders').set(bearer(token));
    expect(res.status).toBe(200);
    expect(res.body[0]).toMatchObject({ order_id: order.order_id, status: 'processing', payment_status: 'paid', total_amount: 10 });
    expect(res.body[0].created_at).toBeTruthy();
    expect(res.body[0].status_history).toBeUndefined();
  });
});
