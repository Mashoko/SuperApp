// Phase 5: stock history, adjustments, transfers, and stock held during checkout.
const request = require('supertest');
const mongoose = require('mongoose');
const { MongoMemoryServer } = require('mongodb-memory-server');
const { createStaff } = require('./helpers/staff');
const { createAppUserWithToken } = require('./helpers/app_user');

const POLL = (ref) => `https://www.paynow.co.zw/Interface/CheckPayment/?guid=${ref}`;

let mongoServer;
let app;
let client;
let service;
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
  service = require('../payments/payment.service');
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

const adjust = (token, id, body) => request(app).post(`/api/admin/inventory/${id}/adjust`).set(bearer(token)).send(body);
const transfer = (token, id, body) => request(app).post(`/api/admin/inventory/${id}/transfer`).set(bearer(token)).send(body);
const history = (token, id) => request(app).get(`/api/admin/inventory/${id}/history`).set(bearer(token));
const stockOf = async (id) => (await Product.findById(id).lean()).stock;
const sumOfHistory = async (id) => (await Movement.find({ productId: id }).lean()).reduce((n, m) => n + m.change, 0);

describe('product form and stock', () => {
  test('a new product records its opening stock', async () => {
    const manager = await createStaff('shop_manager');
    const res = await request(app).post('/api/products').set(bearer(manager.token)).send({ name: 'Phone', price: 50, stock: 7 });
    expect(res.status).toBe(201);
    const moves = await Movement.find({ productId: res.body._id }).lean();
    expect(moves).toHaveLength(1);
    expect(moves[0]).toMatchObject({ type: 'opening', change: 7, quantityBefore: 0, quantityAfter: 7 });
  });

  test('stock cannot be changed from the product form, even by a manager', async () => {
    const manager = await createStaff('shop_manager');
    const p = await Product.create({ name: 'Phone', price: 50, stock: 7, status: 'published' });
    const res = await request(app).put(`/api/products/${p._id}`).set(bearer(manager.token)).send({ stock: 20 });
    expect(res.status).toBe(400);
    expect(res.body.message).toMatch(/Inventory page/);
    expect(await stockOf(p._id)).toBe(7);
    const same = await request(app).put(`/api/products/${p._id}`).set(bearer(manager.token)).send({ name: 'Desk phone', stock: 7 });
    expect(same.status).toBe(200);
  });

  test('stock cannot go below zero or be a fraction', async () => {
    await expect(Product.create({ name: 'X', price: 1, stock: -1 })).rejects.toThrow(/negative/);
    await expect(Product.create({ name: 'X', price: 1, stock: 1.5 })).rejects.toThrow(/whole number/);
  });
});

describe('adjustments', () => {
  let product;
  beforeEach(async () => {
    product = await Product.create({ name: 'Phone', price: 50, stock: 10, status: 'published' });
  });

  test('received, damaged and a count correction, each with history and an audit entry', async () => {
    const manager = await createStaff('shop_manager');
    expect((await adjust(manager.token, product._id, { type: 'received', quantity: 5, reason: 'Delivery from supplier' })).body.product.stock).toBe(15);
    expect((await adjust(manager.token, product._id, { type: 'damaged', quantity: 2, reason: 'Cracked screens' })).body.product.stock).toBe(13);
    const corrected = await adjust(manager.token, product._id, { type: 'correction', quantity: 12, reason: 'Shelf count' });
    expect(corrected.body.product.stock).toBe(12);
    expect(corrected.body.movement).toMatchObject({ type: 'correction', change: -1, quantityBefore: 13, quantityAfter: 12, actorName: manager.user.username });

    const h = await history(manager.token, product._id);
    expect(h.body.items.map((m) => m.type)).toEqual(['correction', 'damaged', 'received']);
    expect(await AuditLog.countDocuments({ action: 'STOCK_ADJUSTED' })).toBe(3);
    const log = await AuditLog.findOne({ action: 'STOCK_ADJUSTED' }).sort({ timestamp: 1 }).lean();
    expect(log.reason).toBe('Delivery from supplier');
  });

  test('a reason is required, and quantities must be whole numbers', async () => {
    const manager = await createStaff('shop_manager');
    expect((await adjust(manager.token, product._id, { type: 'received', quantity: 5 })).status).toBe(400);
    expect((await adjust(manager.token, product._id, { type: 'received', quantity: 1.5, reason: 'x' })).status).toBe(400);
    expect((await adjust(manager.token, product._id, { type: 'received', quantity: -3, reason: 'x' })).status).toBe(400);
    expect((await adjust(manager.token, product._id, { type: 'teleported', quantity: 3, reason: 'x' })).status).toBe(400);
    expect(await stockOf(product._id)).toBe(10);
  });

  test('taking off more than there is fails and changes nothing', async () => {
    const manager = await createStaff('shop_manager');
    const res = await adjust(manager.token, product._id, { type: 'damaged', quantity: 11, reason: 'Flood' });
    expect(res.status).toBe(409);
    expect(res.body.available).toBe(10);
    expect(await stockOf(product._id)).toBe(10);
    expect(await Movement.countDocuments()).toBe(0);
  });

  test('editors and unsigned requests cannot adjust', async () => {
    const editor = await createStaff('catalogue_editor');
    expect((await adjust(editor.token, product._id, { type: 'received', quantity: 5, reason: 'x' })).status).toBe(403);
    expect((await request(app).post(`/api/admin/inventory/${product._id}/adjust`).send({ type: 'received', quantity: 5, reason: 'x' })).status).toBe(401);
    expect((await request(app).get('/api/admin/inventory')).status).toBe(401);
    expect(await stockOf(product._id)).toBe(10);
  });

  test('a manager cannot see or adjust another branch\'s stock', async () => {
    const a = await Shop.create({ name: 'Avondale', location: 'Harare' });
    const b = await Shop.create({ name: 'Bulawayo CBD', location: 'Bulawayo' });
    const inB = await Product.create({ name: 'B phone', price: 5, stock: 4, branchId: b._id });
    const managerA = await createStaff('shop_manager', { allBranches: false, assignedBranches: [a._id] });
    expect((await adjust(managerA.token, inB._id, { type: 'received', quantity: 1, reason: 'x' })).status).toBe(404);
    expect((await history(managerA.token, inB._id)).status).toBe(404);
    const list = await request(app).get('/api/admin/inventory').set(bearer(managerA.token));
    expect(list.body.products.map((p) => p.name)).toEqual([]);
  });

  test('two damaged write-offs at the same moment never take stock below zero', async () => {
    const manager = await createStaff('shop_manager');
    const results = await Promise.all(Array.from({ length: 4 }, () => adjust(manager.token, product._id, { type: 'damaged', quantity: 3, reason: 'race' })));
    expect(results.filter((r) => r.status === 200)).toHaveLength(3);
    expect(results.filter((r) => r.status === 409)).toHaveLength(1);
    expect(await stockOf(product._id)).toBe(1);
  });

  test('history adds up to the current stock', async () => {
    const manager = await createStaff('shop_manager');
    const { migrateInventory } = require('../scripts/migrate-inventory');
    await migrateInventory(mongoose.connection.db);
    await adjust(manager.token, product._id, { type: 'received', quantity: 4, reason: 'x' });
    await adjust(manager.token, product._id, { type: 'removed', quantity: 1, reason: 'Display unit' });
    expect(await sumOfHistory(product._id)).toBe(await stockOf(product._id));
  });

  test('low-stock level flags the product on the inventory list', async () => {
    const manager = await createStaff('shop_manager');
    await Product.create({ name: 'Plenty', price: 1, stock: 50, lowStockAt: 5 });
    expect((await request(app).patch(`/api/admin/inventory/${product._id}/low-stock`).set(bearer(manager.token)).send({ lowStockAt: 10 })).status).toBe(200);
    const list = await request(app).get('/api/admin/inventory?level=low').set(bearer(manager.token));
    expect(list.body.products.map((p) => p.name)).toEqual(['Phone']);
    expect(list.body.counts).toMatchObject({ total: 2, low: 1, out: 0 });
    expect((await request(app).patch(`/api/admin/inventory/${product._id}/low-stock`).set(bearer(manager.token)).send({ lowStockAt: -1 })).status).toBe(400);
  });
});

describe('transfers between branches', () => {
  let a;
  let b;
  let source;
  beforeEach(async () => {
    a = await Shop.create({ name: 'Avondale', location: 'Harare' });
    b = await Shop.create({ name: 'Bulawayo CBD', location: 'Bulawayo' });
    source = await Product.create({ name: 'Phone', price: 50, stock: 10, unit: 'each', branchId: a._id, status: 'published' });
  });

  test('to the same product listed at the other branch', async () => {
    const owner = await createStaff('owner');
    const target = await Product.create({ name: 'Phone', price: 50, stock: 2, branchId: b._id, status: 'published' });
    const res = await transfer(owner.token, source._id, { quantity: 4, reason: 'Bulawayo ran low', toProductId: String(target._id) });
    expect(res.status).toBe(200);
    expect(res.body.from.stock).toBe(6);
    expect(res.body.to).toMatchObject({ stock: 6, created: false });
    const moves = await Movement.find({ reference: res.body.transferId }).lean();
    expect(moves.map((m) => m.type).sort()).toEqual(['transfer_in', 'transfer_out']);
    expect(await AuditLog.countDocuments({ action: 'STOCK_TRANSFERRED' })).toBe(1);
  });

  test('to a branch without the product creates a copy there', async () => {
    const owner = await createStaff('owner');
    const res = await transfer(owner.token, source._id, { quantity: 3, reason: 'Opening Bulawayo shelf', toBranchId: String(b._id) });
    expect(res.status).toBe(200);
    expect(res.body.to).toMatchObject({ stock: 3, created: true, status: 'published', branchName: 'Bulawayo CBD' });
    const copy = await Product.findById(res.body.to._id).lean();
    expect(copy).toMatchObject({ name: 'Phone', price: 50, unit: 'each', stock: 3 });
    expect(String(copy.branchId)).toBe(String(b._id));
    expect(await sumOfHistory(copy._id)).toBe(3);
  });

  test('more than is in stock, the same branch, or an inactive branch is refused', async () => {
    const owner = await createStaff('owner');
    expect((await transfer(owner.token, source._id, { quantity: 11, reason: 'x', toBranchId: String(b._id) })).status).toBe(409);
    expect((await transfer(owner.token, source._id, { quantity: 1, reason: 'x', toBranchId: String(a._id) })).status).toBe(400);
    await Shop.updateOne({ _id: b._id }, { isAvailable: false });
    expect((await transfer(owner.token, source._id, { quantity: 1, reason: 'x', toBranchId: String(b._id) })).status).toBe(409);
    expect(await stockOf(source._id)).toBe(10);
    expect(await Product.countDocuments({ isDeleted: { $ne: true } })).toBe(1);
  });

  test('a manager cannot send stock to a branch outside their own', async () => {
    const managerA = await createStaff('shop_manager', { allBranches: false, assignedBranches: [a._id] });
    expect((await transfer(managerA.token, source._id, { quantity: 1, reason: 'x', toBranchId: String(b._id) })).status).toBe(404);
    expect(await stockOf(source._id)).toBe(10);
  });
});

describe('cart never holds more than is in stock', () => {
  test('adding past the stock caps the quantity and explains why', async () => {
    const { appUser, token } = await createAppUserWithToken({ sipUsername: '+263774009901' });
    const p = await Product.create({ name: 'Phone', price: 50, stock: 2, status: 'published' });
    const res = await request(app).post('/api/cart/add').set(bearer(token)).send({ productId: String(p._id), quantity: 5 });
    expect(res.status).toBe(200);
    expect(res.body.items[0].quantity).toBe(2);
    expect(res.body.notice).toBe('Only 2 of Phone in stock.');
    expect((await Cart.findOne({ userId: appUser.sipUsername })).items[0].quantity).toBe(2);
  });

  test('the app lowers a quantity by adding -1, and that still works', async () => {
    const { appUser, token } = await createAppUserWithToken({ sipUsername: '+263774009902' });
    const p = await Product.create({ name: 'Phone', price: 50, stock: 5, status: 'published' });
    await request(app).post('/api/cart/add').set(bearer(token)).send({ productId: String(p._id), quantity: 2 });
    const down = await request(app).post('/api/cart/add').set(bearer(token)).send({ productId: String(p._id), quantity: -1 });
    expect(down.status).toBe(200);
    expect(down.body.items[0].quantity).toBe(1);
    expect(down.body.notice).toBeUndefined();
    const gone = await request(app).post('/api/cart/add').set(bearer(token)).send({ productId: String(p._id), quantity: -1 });
    expect(gone.body.items).toEqual([]);
    expect((await Cart.findOne({ userId: appUser.sipUsername })).items).toHaveLength(0);
  });

  test('raising a quantity past the stock with update is capped too', async () => {
    const { token } = await createAppUserWithToken({ sipUsername: '+263774009903' });
    const p = await Product.create({ name: 'Phone', price: 50, stock: 3, status: 'published' });
    await request(app).post('/api/cart/add').set(bearer(token)).send({ productId: String(p._id), quantity: 1 });
    const res = await request(app).put('/api/cart/update').set(bearer(token)).send({ productId: String(p._id), quantity: 9 });
    expect(res.status).toBe(200);
    expect(res.body.items[0].quantity).toBe(3);
    expect(res.body.notice).toBe('Only 3 of Phone in stock.');
  });
});

describe('stock held at checkout', () => {
  let n = 0;
  const shopper = async () => {
    n += 1;
    return createAppUserWithToken({ sipUsername: `+26377410${String(n).padStart(4, '0')}` });
  };
  const fill = (userId, product, quantity) => Cart.create({ userId, items: [{ productId: product._id, quantity }] });
  const checkout = (token) => request(app).post('/api/payments/shop/checkout').set(bearer(token)).send({ method: 'ecocash', phone: '0770000000' });

  test('held when checkout starts, kept when paid', async () => {
    const p = await Product.create({ name: 'Phone', price: 5, stock: 3, status: 'published' });
    const { appUser, token } = await shopper();
    await fill(appUser.sipUsername, p, 2);
    const res = await checkout(token);
    expect(res.status).toBe(201);
    expect(await stockOf(p._id)).toBe(1);
    const reference = res.body.payment.reference;
    pollMock.mockResolvedValue({ status: 'paid', amount: '10.00', reference });
    await request(app).get(`/api/payments/${reference}`).set(bearer(token));
    expect(await stockOf(p._id)).toBe(1);
    expect(await Order.countDocuments({ payment_reference: reference })).toBe(1);
    const sale = await Movement.findOne({ type: 'sale' }).lean();
    expect(sale).toMatchObject({ change: -2, reference, actorId: null });
  });

  test('given back once when the payment fails, is cancelled or expires', async () => {
    for (const status of ['failed', 'cancelled']) {
      const p = await Product.create({ name: `Phone ${status}`, price: 5, stock: 3, status: 'published' });
      const { appUser, token } = await shopper();
      await fill(appUser.sipUsername, p, 2);
      const { reference } = (await checkout(token)).body.payment;
      pollMock.mockResolvedValue({ status, reference });
      await request(app).get(`/api/payments/${reference}`).set(bearer(token));
      await request(app).get(`/api/payments/${reference}`).set(bearer(token));
      expect(await stockOf(p._id)).toBe(3);
      expect(await Movement.countDocuments({ productId: p._id, type: 'sale_released' })).toBe(1);
    }
    const p = await Product.create({ name: 'Phone expired', price: 5, stock: 3, status: 'published' });
    const { appUser, token } = await shopper();
    await fill(appUser.sipUsername, p, 1);
    const { reference } = (await checkout(token)).body.payment;
    await Payment.updateOne({ reference }, { expires_at: new Date(Date.now() - 1000) });
    await service.runJobOnce();
    await service.runJobOnce();
    expect(await stockOf(p._id)).toBe(3);
    expect(await Movement.countDocuments({ productId: p._id, type: 'sale_released' })).toBe(1);
  });

  test('the second shopper for the last item is told before paying', async () => {
    const p = await Product.create({ name: 'Last phone', price: 5, stock: 1, status: 'published' });
    const first = await shopper();
    const second = await shopper();
    await fill(first.appUser.sipUsername, p, 1);
    await fill(second.appUser.sipUsername, p, 1);
    expect((await checkout(first.token)).status).toBe(201);
    const res = await checkout(second.token);
    expect(res.status).toBe(409);
    expect(res.body.message).toMatch(/Only 0 of Last phone in stock\. .*No charge was made\./);
    expect(client.initiate).toHaveBeenCalledTimes(1);
    expect(await stockOf(p._id)).toBe(0);
    const failed = await Payment.findOne({ user_id: second.appUser.sipUsername }).lean();
    expect(failed).toMatchObject({ status: 'failed', failure_reason: 'out_of_stock' });
    expect(failed.active).toBeUndefined();
  });

  test('a multi-item checkout that cannot hold everything gives back what it took', async () => {
    const plenty = await Product.create({ name: 'Cable', price: 1, stock: 10, status: 'published' });
    const scarce = await Product.create({ name: 'Phone', price: 5, stock: 1, status: 'published' });
    const { appUser, token } = await shopper();
    await Cart.create({ userId: appUser.sipUsername, items: [{ productId: plenty._id, quantity: 3 }, { productId: scarce._id, quantity: 2 }] });
    expect((await checkout(token)).status).toBe(409);
    expect(await stockOf(plenty._id)).toBe(10);
    expect(await stockOf(scarce._id)).toBe(1);
    expect(await sumOfHistory(plenty._id)).toBe(0);
  });

  test('a payment confirmed after it expired takes the stock again, or flags the shortage', async () => {
    const p = await Product.create({ name: 'Phone', price: 5, stock: 2, status: 'published' });
    const { appUser, token } = await shopper();
    await fill(appUser.sipUsername, p, 2);
    const { reference } = (await checkout(token)).body.payment;
    await Payment.updateOne({ reference }, { expires_at: new Date(Date.now() - 1000) });
    await service.runJobOnce();
    expect(await stockOf(p._id)).toBe(2);
    // Someone else buys one in the meantime.
    await Product.updateOne({ _id: p._id }, { $inc: { stock: -1 } });

    pollMock.mockResolvedValue({ status: 'paid', amount: '10.00', reference });
    await request(app).get(`/api/payments/${reference}`).set(bearer(token));
    const order = await Order.findOne({ payment_reference: reference }).lean();
    expect(order.status).toBe('confirmed');
    expect(order.stock_shortages).toHaveLength(1);
    expect(order.stock_shortages[0]).toMatchObject({ quantity: 2, available: 1 });
    expect(await stockOf(p._id)).toBe(1);
  });
});

describe('migration', () => {
  test('adds one opening entry per product, once', async () => {
    const { migrateInventory } = require('../scripts/migrate-inventory');
    const db = mongoose.connection.db;
    await Product.create([{ name: 'A', price: 1, stock: 10 }, { name: 'B', price: 1, stock: 0 }]);
    expect((await migrateInventory(db, { dryRun: true })).products).toBe(2);
    expect(await Movement.countDocuments()).toBe(0);
    expect((await migrateInventory(db)).products).toBe(2);
    expect((await migrateInventory(db)).products).toBe(0);
    expect(await Movement.countDocuments({ type: 'opening' })).toBe(2);
  });

  test('stops if any product has a stock that is not a whole number', async () => {
    const { migrateInventory } = require('../scripts/migrate-inventory');
    const db = mongoose.connection.db;
    await db.collection('products').insertOne({ name: 'Odd', price: 1, stock: 2.5 });
    expect((await migrateInventory(db)).blocked).toBe(1);
    expect(await Movement.countDocuments()).toBe(0);
  });

  test('history entries cannot be edited or deleted', async () => {
    const p = await Product.create({ name: 'A', price: 1, stock: 1 });
    const m = await Movement.create({ productId: p._id, type: 'received', change: 1, quantityBefore: 0, quantityAfter: 1 });
    await expect(Movement.updateOne({ _id: m._id }, { change: 100 })).rejects.toThrow(/append-only/);
    await expect(Movement.deleteOne({ _id: m._id })).rejects.toThrow(/append-only/);
  });
});
