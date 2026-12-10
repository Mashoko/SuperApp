const request = require('supertest');
const mongoose = require('mongoose');
const { MongoMemoryServer } = require('mongodb-memory-server');
const { createStaff } = require('./helpers/staff');

let mongoServer;
let app;
let Shop;
let Product;
let Order;
let User;
let AuditLog;

const bearer = (t) => ({ Authorization: `Bearer ${t}` });

beforeAll(async () => {
  mongoServer = await MongoMemoryServer.create();
  process.env.MONGO_URI = mongoServer.getUri();
  app = require('../index');
  await new Promise((resolve) => {
    if (mongoose.connection.readyState === 1) return resolve();
    mongoose.connection.once('open', resolve);
  });
  Shop = require('../models/shop.model');
  Product = require('../models/product.model');
  Order = require('../models/order.model');
  User = require('../models/user.model');
  AuditLog = require('../audit/audit_log.model');
  await Shop.syncIndexes();
});

afterAll(async () => {
  await mongoose.disconnect();
  await mongoServer.stop();
});

afterEach(async () => {
  await Promise.all(['users', 'products', 'auditlogs', 'orders', 'shops'].map((n) => mongoose.connection.collection(n).deleteMany({})));
});

// Head office plus two branches, an owner, and a manager limited to branch A.
const setup = async () => {
  const headOffice = await Shop.headOffice();
  const a = await Shop.create({ name: 'Avondale', location: 'Harare' });
  const b = await Shop.create({ name: 'Bulawayo CBD', location: 'Bulawayo' });
  const owner = await createStaff('owner', { allBranches: false });
  const managerA = await createStaff('shop_manager', { allBranches: false, assignedBranches: [a._id] });
  return { headOffice, a, b, owner, managerA };
};

const productBody = (extra = {}) => ({ name: 'Kettle', price: 20, stock: 5, category: 'Home', ...extra });

describe('head office', () => {
  test('is created once, even when asked for at the same time', async () => {
    const results = await Promise.all([Shop.headOffice(), Shop.headOffice(), Shop.headOffice()]);
    expect(new Set(results.map((r) => String(r._id))).size).toBe(1);
    expect(await Shop.countDocuments({ isHeadOffice: true })).toBe(1);
  });

  test('cannot be deactivated or deleted', async () => {
    const { headOffice, owner } = await setup();
    const off = await request(app).post(`/api/admin/branches/${headOffice._id}/deactivate`).set(bearer(owner.token)).send({});
    expect(off.status).toBe(409);
    const del = await request(app).delete(`/api/admin/branches/${headOffice._id}`).set(bearer(owner.token));
    expect(del.status).toBe(409);
  });
});

describe('branches API', () => {
  test('needs a staff sign-in and the right permission', async () => {
    await setup();
    expect((await request(app).get('/api/admin/branches')).status).toBe(401);
    const editor = await createStaff('catalogue_editor');
    expect((await request(app).get('/api/admin/branches').set(bearer(editor.token))).status).toBe(403);
    const manager = await createStaff('shop_manager');
    expect((await request(app).post('/api/admin/branches').set(bearer(manager.token)).send({ name: 'X', location: 'Y' })).status).toBe(403);
  });

  test('owner creates, edits, deactivates and reactivates a branch, all logged', async () => {
    const { owner } = await setup();
    const created = await request(app).post('/api/admin/branches').set(bearer(owner.token)).send({ name: 'Mutare', location: 'Herbert Chitepo St', code: 'mut-01', phone: '020 000 0000' });
    expect(created.status).toBe(201);
    expect(created.body).toMatchObject({ name: 'Mutare', code: 'MUT-01', isActive: true, isHeadOffice: false });
    const id = created.body.id;

    const dup = await request(app).post('/api/admin/branches').set(bearer(owner.token)).send({ name: 'Other', location: 'Z', code: 'MUT-01' });
    expect(dup.status).toBe(409);

    const edited = await request(app).patch(`/api/admin/branches/${id}`).set(bearer(owner.token)).send({ manager: 'T. Moyo' });
    expect(edited.status).toBe(200);
    expect(edited.body.manager).toBe('T. Moyo');

    expect((await request(app).post(`/api/admin/branches/${id}/deactivate`).set(bearer(owner.token)).send({ reason: 'Closed for renovation' })).body.isActive).toBe(false);
    expect((await request(app).post(`/api/admin/branches/${id}/activate`).set(bearer(owner.token)).send({})).body.isActive).toBe(true);

    const actions = (await AuditLog.find({ resourceType: 'branch', resourceId: id }).lean()).map((e) => e.action).sort();
    expect(actions).toEqual(['BRANCH_ACTIVATED', 'BRANCH_CREATED', 'BRANCH_DEACTIVATED', 'BRANCH_UPDATED']);
  });

  test('rejects missing names and bad codes', async () => {
    const { owner } = await setup();
    expect((await request(app).post('/api/admin/branches').set(bearer(owner.token)).send({ location: 'X' })).status).toBe(400);
    expect((await request(app).post('/api/admin/branches').set(bearer(owner.token)).send({ name: 'X', location: 'Y', code: 'a b!' })).status).toBe(400);
  });

  test('a manager sees and edits only their own branch', async () => {
    const { a, b, managerA } = await setup();
    const list = await request(app).get('/api/admin/branches').set(bearer(managerA.token));
    expect(list.status).toBe(200);
    expect(list.body.items.map((i) => i.name)).toEqual(['Avondale']);
    expect((await request(app).patch(`/api/admin/branches/${a._id}`).set(bearer(managerA.token)).send({ phone: '1' })).status).toBe(200);
    expect((await request(app).patch(`/api/admin/branches/${b._id}`).set(bearer(managerA.token)).send({ phone: '1' })).status).toBe(404);
  });

  test('a branch with products cannot be deleted, an empty one can', async () => {
    const { a, b, owner } = await setup();
    await Product.create({ name: 'P', price: 1, branchId: a._id });
    const blocked = await request(app).delete(`/api/admin/branches/${a._id}`).set(bearer(owner.token));
    expect(blocked.status).toBe(409);
    expect(blocked.body.products).toBe(1);
    expect((await request(app).delete(`/api/admin/branches/${b._id}`).set(bearer(owner.token))).status).toBe(200);
  });

  test('the public shop list shows only active branches and no staff details', async () => {
    const { b, owner } = await setup();
    await request(app).patch(`/api/admin/branches/${b._id}`).set(bearer(owner.token)).send({ manager: 'Private Name', phone: '0771234567' });
    await request(app).post(`/api/admin/branches/${b._id}/deactivate`).set(bearer(owner.token)).send({});
    const res = await request(app).get('/api/shops');
    expect(res.status).toBe(200);
    expect(res.body.map((s) => s.name)).toEqual(['Head office', 'Avondale']);
    expect(JSON.stringify(res.body)).not.toMatch(/Private Name|0771234567/);
    expect(res.body.every((s) => s.phone === undefined && s.manager === undefined)).toBe(true);
  });

  test('the old shop write routes are gone', async () => {
    const { owner } = await setup();
    expect((await request(app).post('/api/shops').set(bearer(owner.token)).send({ name: 'X', location: 'Y' })).status).toBe(404);
  });
});

describe('products are limited to the staff member\'s branches', () => {
  test('owner products default to the head office', async () => {
    const { headOffice, owner } = await setup();
    const res = await request(app).post('/api/products').set(bearer(owner.token)).send(productBody());
    expect(res.status).toBe(201);
    expect(String(res.body.branchId)).toBe(String(headOffice._id));
  });

  test('a one-branch manager adds to their branch, and cannot add elsewhere', async () => {
    const { a, b, managerA } = await setup();
    const ok = await request(app).post('/api/products').set(bearer(managerA.token)).send(productBody());
    expect(ok.status).toBe(201);
    expect(String(ok.body.branchId)).toBe(String(a._id));
    const other = await request(app).post('/api/products').set(bearer(managerA.token)).send(productBody({ branchId: String(b._id) }));
    expect(other.status).toBe(403);
  });

  test('someone with no branches cannot add products', async () => {
    await setup();
    const loose = await createStaff('shop_manager', { allBranches: false });
    const res = await request(app).post('/api/products').set(bearer(loose.token)).send(productBody());
    expect(res.status).toBe(400);
    expect(res.body.message).toMatch(/not assigned to a branch/);
  });

  test('inactive branches take no new products', async () => {
    const { a, owner } = await setup();
    await request(app).post(`/api/admin/branches/${a._id}/deactivate`).set(bearer(owner.token)).send({});
    const res = await request(app).post('/api/products').set(bearer(owner.token)).send(productBody({ branchId: String(a._id) }));
    expect(res.status).toBe(409);
  });

  test('another branch\'s product cannot be edited, moved into or deleted', async () => {
    const { a, b, managerA } = await setup();
    const inB = await Product.create({ name: 'B item', price: 3, branchId: b._id });
    const inA = await Product.create({ name: 'A item', price: 3, branchId: a._id });
    const noBranch = await Product.create({ name: 'Old item', price: 3 });
    expect((await request(app).put(`/api/products/${inB._id}`).set(bearer(managerA.token)).send({ name: 'x' })).status).toBe(404);
    expect((await request(app).delete(`/api/products/${inB._id}`).set(bearer(managerA.token))).status).toBe(404);
    expect((await request(app).put(`/api/products/${noBranch._id}`).set(bearer(managerA.token)).send({ name: 'x' })).status).toBe(404);
    expect((await request(app).put(`/api/products/${inA._id}`).set(bearer(managerA.token)).send({ branchId: String(b._id) })).status).toBe(403);
    expect((await request(app).put(`/api/products/${inA._id}`).set(bearer(managerA.token)).send({ name: 'A kettle' })).status).toBe(200);
  });

  test('moving a product between branches is logged with the branch', async () => {
    const { a, b, owner } = await setup();
    const p = await Product.create({ name: 'Mover', price: 3, branchId: a._id });
    const res = await request(app).put(`/api/products/${p._id}`).set(bearer(owner.token)).send({ branchId: String(b._id) });
    expect(res.status).toBe(200);
    const entry = await AuditLog.findOne({ action: 'PRODUCT_BRANCH_CHANGED' }).lean();
    expect(String(entry.branchId)).toBe(String(b._id));
  });

  test('the admin product list shows only in-scope products, with branch names', async () => {
    const { a, b, managerA, owner } = await setup();
    await Product.create({ name: 'A item', price: 3, branchId: a._id, isAvailable: false });
    await Product.create({ name: 'B item', price: 3, branchId: b._id });
    await Product.create({ name: 'Old item', price: 3 });
    const mine = await request(app).get('/api/admin/products').set(bearer(managerA.token));
    expect(mine.status).toBe(200);
    expect(mine.body.products.map((p) => [p.name, p.branchName])).toEqual([['A item', 'Avondale']]);
    const all = await request(app).get('/api/admin/products').set(bearer(owner.token));
    expect(all.body.total).toBe(3);
    const ho = all.body.products.find((p) => p.name === 'Old item');
    expect(ho.branchName).toBe('Head office');
    expect((await request(app).get(`/api/admin/products?branch=${b._id}`).set(bearer(managerA.token))).status).toBe(404);
    expect((await request(app).get('/api/admin/products')).status).toBe(401);
  });

  test('the app product list is unchanged: every branch, no sign-in', async () => {
    const { a, b } = await setup();
    await Product.create({ name: 'A item', price: 3, branchId: a._id });
    await Product.create({ name: 'B item', price: 3, branchId: b._id });
    const res = await request(app).get('/api/products');
    expect(res.status).toBe(200);
    expect(res.body.products.length).toBe(2);
  });
});

describe('orders are limited to the staff member\'s branches', () => {
  test('a fulfilment worker can only move orders in their branch', async () => {
    const { a, b } = await setup();
    const worker = await createStaff('orders_fulfilment', { allBranches: false, assignedBranches: [a._id] });
    const orderA = await Order.create({ order_id: 'o-a', user_id: 'u', items: [], total_amount: 1, branchId: a._id });
    const orderB = await Order.create({ order_id: 'o-b', user_id: 'u', items: [], total_amount: 1, branchId: b._id });
    expect((await request(app).patch(`/api/orders/${orderA._id}/status`).set(bearer(worker.token)).send({ status: 'processing' })).status).toBe(200);
    expect((await request(app).patch(`/api/orders/${orderB._id}/status`).set(bearer(worker.token)).send({ status: 'processing' })).status).toBe(404);
  });

  test('an order takes its products\' branch, or the head office when they are mixed', async () => {
    const { orderBranchId } = require('../lib/order_branch');
    const { headOffice, a, b } = await setup();
    const pa = await Product.create({ name: 'A', price: 1, branchId: a._id });
    const pa2 = await Product.create({ name: 'A2', price: 1, branchId: a._id });
    const pb = await Product.create({ name: 'B', price: 1, branchId: b._id });
    const item = (p) => ({ product: { _id: p._id }, quantity: 1, total: 1 });
    expect(String(await orderBranchId([item(pa), item(pa2)]))).toBe(String(a._id));
    expect(String(await orderBranchId([item(pa), item(pb)]))).toBe(String(headOffice._id));
    expect(String(await orderBranchId([]))).toBe(String(headOffice._id));
  });
});

describe('staff branch assignment', () => {
  test('owner assigns branches; it is logged and takes effect on the next request', async () => {
    const { a, b, owner } = await setup();
    const worker = await createStaff('orders_fulfilment', { allBranches: false, assignedBranches: [a._id] });
    const res = await request(app).put(`/api/admin/staff/${worker.user._id}/branches`).set(bearer(owner.token)).send({ branchIds: [String(b._id)] });
    expect(res.status).toBe(200);
    expect(res.body.assignedBranches).toEqual([String(b._id)]);
    const entry = await AuditLog.findOne({ action: 'STAFF_BRANCHES_CHANGED' }).lean();
    expect(entry.before.assignedBranches).toEqual([String(a._id)]);
    const orderB = await Order.create({ order_id: 'o-b2', user_id: 'u', items: [], total_amount: 1, branchId: b._id });
    expect((await request(app).patch(`/api/orders/${orderB._id}/status`).set(bearer(worker.token)).send({ status: 'processing' })).status).toBe(200);
  });

  test('only staff with branches.assign_staff can assign, and not to themselves', async () => {
    const { a, owner, managerA } = await setup();
    const worker = await createStaff('orders_fulfilment', { allBranches: false });
    expect((await request(app).put(`/api/admin/staff/${worker.user._id}/branches`).set(bearer(managerA.token)).send({ branchIds: [String(a._id)] })).status).toBe(403);
    expect((await request(app).put(`/api/admin/staff/${owner.user._id}/branches`).set(bearer(owner.token)).send({ branchIds: [String(a._id)] })).status).toBe(403);
  });

  test('rejects unknown branches', async () => {
    const { owner } = await setup();
    const worker = await createStaff('orders_fulfilment', { allBranches: false });
    const res = await request(app).put(`/api/admin/staff/${worker.user._id}/branches`).set(bearer(owner.token)).send({ branchIds: [String(new mongoose.Types.ObjectId())] });
    expect(res.status).toBe(400);
  });

  test('new staff can be created with branches', async () => {
    const { a, owner } = await setup();
    const res = await request(app).post('/api/admin/staff').set(bearer(owner.token)).send({ username: 'branch.worker', roles: ['orders_fulfilment'], branchIds: [String(a._id)] });
    expect(res.status).toBe(201);
    expect(res.body.staff.assignedBranches).toEqual([String(a._id)]);
    const stored = await User.findOne({ username: 'branch.worker' }).lean();
    expect(stored.allBranches).toBe(false);
  });
});

describe('migration', () => {
  test('creates the head office, fills in missing branches, keeps old staff access, and is safe to repeat', async () => {
    const { migrateBranches } = require('../scripts/migrate-branches');
    const db = mongoose.connection.db;
    await db.collection('products').insertOne({ name: 'Old', price: 1, isDeleted: false });
    await db.collection('orders').insertOne({ order_id: 'old', user_id: 'u', items: [], total_amount: 1 });
    await db.collection('users').insertMany([
      { username: 'boss', roles: ['owner'], status: 'active' },
      { username: 'editor', roles: ['catalogue_editor'], status: 'active' },
    ]);

    const dry = await migrateBranches(db, { dryRun: true });
    expect(dry).toMatchObject({ headOffice: 'created', products: 1, orders: 1, staff: ['editor'] });
    expect(await db.collection('shops').countDocuments()).toBe(0);

    await migrateBranches(db);
    const headOffice = await db.collection('shops').findOne({ isHeadOffice: true });
    expect(String((await db.collection('products').findOne({ name: 'Old' })).branchId)).toBe(String(headOffice._id));
    expect(String((await db.collection('orders').findOne({ order_id: 'old' })).branchId)).toBe(String(headOffice._id));
    expect((await db.collection('users').findOne({ username: 'editor' })).allBranches).toBe(true);
    expect((await db.collection('users').findOne({ username: 'boss' })).allBranches).toBeUndefined();

    const again = await migrateBranches(db);
    expect(again).toMatchObject({ headOffice: 'exists', products: 0, orders: 0, staff: [] });
    expect(await db.collection('shops').countDocuments({ isHeadOffice: true })).toBe(1);
  });
});
