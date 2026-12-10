// Phase 4: products go draft -> review -> published, and the app only sees published ones.
const request = require('supertest');
const mongoose = require('mongoose');
const { MongoMemoryServer } = require('mongodb-memory-server');
const { createStaff } = require('./helpers/staff');

let mongoServer;
let app;
let Shop;
let Product;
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
  AuditLog = require('../audit/audit_log.model');
  await Shop.syncIndexes();
});

afterAll(async () => {
  await mongoose.disconnect();
  await mongoServer.stop();
});

afterEach(async () => {
  await Promise.all(['users', 'products', 'auditlogs', 'shops'].map((n) => mongoose.connection.collection(n).deleteMany({})));
});

const create = (token, body) => request(app).post('/api/products').set(bearer(token)).send({ name: 'Rice 2kg', price: 3, stock: 5, ...body });
const edit = (token, id, body) => request(app).put(`/api/products/${id}`).set(bearer(token)).send(body);
const act = (token, id, what, body = {}) => request(app).post(`/api/admin/products/${id}/${what}`).set(bearer(token)).send(body);
const appNames = async () => (await request(app).get('/api/products')).body.products.map((p) => p.name);
const adminList = (token, q = '') => request(app).get(`/api/admin/products?${q}`).set(bearer(token));

describe('creating products', () => {
  test('an editor saves a draft by default, and the app does not see it', async () => {
    const editor = await createStaff('catalogue_editor');
    const res = await create(editor.token);
    expect(res.status).toBe(201);
    expect(res.body.status).toBe('draft');
    expect(await appNames()).toEqual([]);
  });

  test('an editor cannot publish directly', async () => {
    const editor = await createStaff('catalogue_editor');
    const res = await create(editor.token, { action: 'publish' });
    expect(res.status).toBe(403);
    expect(await Product.countDocuments()).toBe(0);
  });

  test('an editor can create and submit in one step', async () => {
    const editor = await createStaff('catalogue_editor');
    const res = await create(editor.token, { action: 'submit' });
    expect(res.status).toBe(201);
    expect(res.body.status).toBe('pending_review');
    expect(String(res.body.submittedBy)).toBe(String(editor.user._id));
  });

  test('a manager publishes directly by default', async () => {
    const manager = await createStaff('shop_manager');
    const res = await create(manager.token);
    expect(res.status).toBe(201);
    expect(res.body.status).toBe('published');
    expect(await appNames()).toEqual(['Rice 2kg']);
  });

  test('an unknown action is refused', async () => {
    const manager = await createStaff('shop_manager');
    expect((await create(manager.token, { action: 'live' })).status).toBe(400);
  });

  test('without a token nothing can be created', async () => {
    expect((await request(app).post('/api/products').send({ name: 'X', price: 1, stock: 1 })).status).toBe(401);
  });
});

describe('the review cycle', () => {
  test('submit, then another person approves; the app sees it only after approval', async () => {
    const editor = await createStaff('catalogue_editor');
    const manager = await createStaff('shop_manager');
    const { body: p } = await create(editor.token);
    expect((await act(editor.token, p._id, 'submit')).body.status).toBe('pending_review');
    expect(await appNames()).toEqual([]);

    const approved = await act(manager.token, p._id, 'approve');
    expect(approved.status).toBe(200);
    expect(approved.body.status).toBe('published');
    expect(await appNames()).toEqual(['Rice 2kg']);
    const log = await AuditLog.findOne({ action: 'PRODUCT_APPROVED' }).lean();
    expect(String(log.actorId)).toBe(String(manager.user._id));
  });

  test('nobody approves their own submission, not even an owner', async () => {
    const owner = await createStaff('owner');
    const { body: p } = await create(owner.token, { action: 'submit' });
    const res = await act(owner.token, p._id, 'approve');
    expect(res.status).toBe(403);
    expect((await Product.findById(p._id).lean()).status).toBe('pending_review');
  });

  test('an editor cannot approve, reject or publish', async () => {
    const editor = await createStaff('catalogue_editor');
    const other = await createStaff('catalogue_editor');
    const { body: p } = await create(other.token, { action: 'submit' });
    expect((await act(editor.token, p._id, 'approve')).status).toBe(403);
    expect((await act(editor.token, p._id, 'reject', { reason: 'no' })).status).toBe(403);
    expect((await act(editor.token, p._id, 'publish')).status).toBe(403);
  });

  test('reject needs a reason, the author sees it, and editing returns it to draft', async () => {
    const editor = await createStaff('catalogue_editor');
    const manager = await createStaff('shop_manager');
    const { body: p } = await create(editor.token, { action: 'submit' });
    expect((await act(manager.token, p._id, 'reject')).status).toBe(400);
    expect((await act(manager.token, p._id, 'reject', { reason: 'x'.repeat(501) })).status).toBe(400);
    const rejected = await act(manager.token, p._id, 'reject', { reason: 'Add a photo of the bag.' });
    expect(rejected.body.status).toBe('rejected');
    expect(rejected.body.reviewNote).toBe('Add a photo of the bag.');

    const edited = await edit(editor.token, p._id, { imageUrl: 'https://example.test/rice.jpg' });
    expect(edited.status).toBe(200);
    expect(edited.body.status).toBe('draft');
    expect(edited.body.reviewNote).toBeUndefined();
    expect((await act(editor.token, p._id, 'submit')).body.status).toBe('pending_review');
  });

  test('editing a submitted product takes it out of review', async () => {
    const editor = await createStaff('catalogue_editor');
    const { body: p } = await create(editor.token, { action: 'submit' });
    const res = await edit(editor.token, p._id, { name: 'Rice 5kg' });
    expect(res.body.status).toBe('draft');
    expect(res.body.submittedBy).toBeUndefined();
  });

  test('the submitter can withdraw; others cannot', async () => {
    const editor = await createStaff('catalogue_editor');
    const other = await createStaff('catalogue_editor');
    const { body: p } = await create(editor.token, { action: 'submit' });
    expect((await act(other.token, p._id, 'withdraw')).status).toBe(409);
    expect((await act(editor.token, p._id, 'withdraw')).body.status).toBe('draft');
  });

  test('an approver can publish a draft, but not one waiting for review', async () => {
    const editor = await createStaff('catalogue_editor');
    const manager = await createStaff('shop_manager');
    const { body: draft } = await create(editor.token);
    expect((await act(manager.token, draft._id, 'publish')).body.status).toBe('published');
    const { body: pending } = await create(editor.token, { action: 'submit', name: 'Beans' });
    expect((await act(manager.token, pending._id, 'publish')).status).toBe(409);
  });

  test('a product on an inactive branch cannot go live', async () => {
    const editor = await createStaff('catalogue_editor');
    const manager = await createStaff('shop_manager');
    const branch = await Shop.create({ name: 'Avondale', location: 'Harare' });
    const { body: p } = await create(editor.token, { action: 'submit', branchId: String(branch._id) });
    await Shop.updateOne({ _id: branch._id }, { isAvailable: false });
    expect((await act(manager.token, p._id, 'approve')).status).toBe(409);
  });
});

describe('changes to a live product', () => {
  let product;
  beforeEach(async () => {
    product = await Product.create({ name: 'Bread', price: 2, stock: 10, status: 'published' });
  });

  test('an editor proposes; the app keeps the live version until another person approves', async () => {
    const editor = await createStaff('catalogue_editor');
    const manager = await createStaff('shop_manager');
    const res = await edit(editor.token, product._id, { name: 'Brown bread', description: 'Fresh daily' });
    expect(res.status).toBe(202);
    expect(await appNames()).toEqual(['Bread']);

    const appView = (await request(app).get('/api/products')).body.products[0];
    expect(appView.pendingChanges).toBeUndefined();
    expect(appView.status).toBeUndefined();

    expect((await act(editor.token, product._id, 'approve')).status).toBe(403);
    const approved = await act(manager.token, product._id, 'approve');
    expect(approved.status).toBe(200);
    expect(approved.body.name).toBe('Brown bread');
    expect(approved.body.pendingChanges).toBeUndefined();
    expect(await appNames()).toEqual(['Brown bread']);
    const log = await AuditLog.findOne({ action: 'PRODUCT_CHANGES_APPROVED' }).lean();
    expect(log.before.name).toBe('Bread');
    expect(log.after.name).toBe('Brown bread');
  });

  test('rejecting proposed changes leaves the live product as it was', async () => {
    const editor = await createStaff('catalogue_editor');
    const manager = await createStaff('shop_manager');
    await edit(editor.token, product._id, { name: 'Brwn bred' });
    const res = await act(manager.token, product._id, 'reject', { reason: 'Spelling.' });
    expect(res.status).toBe(200);
    expect(res.body.name).toBe('Bread');
    expect(res.body.pendingChanges).toBeUndefined();
    expect(res.body.reviewNote).toBe('Spelling.');
  });

  test('a second person cannot stack changes on someone else\'s pending ones', async () => {
    const a = await createStaff('catalogue_editor');
    const b = await createStaff('catalogue_editor');
    await edit(a.token, product._id, { name: 'Brown bread' });
    expect((await edit(b.token, product._id, { name: 'White bread' })).status).toBe(409);
    const again = await edit(a.token, product._id, { description: 'Sliced' });
    expect(again.status).toBe(202);
    expect(again.body.pendingChanges).toEqual({ name: 'Brown bread', description: 'Sliced' });
  });

  test('showing or hiding still applies at once for an editor', async () => {
    const editor = await createStaff('catalogue_editor');
    const res = await edit(editor.token, product._id, { isAvailable: false });
    expect(res.status).toBe(200);
    expect(res.body.isAvailable).toBe(false);
    expect(res.body.pendingChanges).toBeUndefined();
  });

  test('a manager edits a live product directly', async () => {
    const manager = await createStaff('shop_manager');
    const res = await edit(manager.token, product._id, { price: 2.5 });
    expect(res.status).toBe(200);
    expect(res.body.price).toBe(2.5);
  });

  test('the proposer can withdraw their changes', async () => {
    const editor = await createStaff('catalogue_editor');
    await edit(editor.token, product._id, { name: 'Brown bread' });
    const res = await act(editor.token, product._id, 'withdraw');
    expect(res.status).toBe(200);
    expect(res.body.pendingChanges).toBeUndefined();
  });

  test('approve with nothing waiting is a 409', async () => {
    const manager = await createStaff('shop_manager');
    expect((await act(manager.token, product._id, 'approve')).status).toBe(409);
  });
});

describe('what the app can see and buy', () => {
  test('drafts, submissions and rejected products are hidden; old products without a status stay visible', async () => {
    await mongoose.connection.collection('products').insertMany([
      { name: 'Old', price: 1, stock: 1, isAvailable: true },
      { name: 'Draft', price: 1, stock: 1, isAvailable: true, status: 'draft' },
      { name: 'Pending', price: 1, stock: 1, isAvailable: true, status: 'pending_review' },
      { name: 'Rejected', price: 1, stock: 1, isAvailable: true, status: 'rejected' },
      { name: 'Live', price: 1, stock: 1, isAvailable: true, status: 'published' },
    ]);
    expect((await appNames()).sort()).toEqual(['Live', 'Old']);
  });

  test('the price check at checkout drops products that are not live', async () => {
    const { priceCart } = require('../payments/pricing');
    const Cart = require('../models/cart.model');
    const draft = await Product.create({ name: 'Draft', price: 5, stock: 3, status: 'draft' });
    const live = await Product.create({ name: 'Live', price: 2, stock: 3, status: 'published' });
    const userId = 'review-test-user';
    await Cart.create({ userId, items: [{ productId: draft._id, quantity: 1 }, { productId: live._id, quantity: 1 }] });
    const priced = await priceCart(userId);
    expect(JSON.stringify(priced)).toMatch(/Live/);
    expect(JSON.stringify(priced)).not.toMatch(/Draft/);
    await Cart.deleteMany({});
  });
});

describe('admin list and review queue', () => {
  test('filters by status, counts the queue, and marks what this person may review', async () => {
    const editor = await createStaff('catalogue_editor');
    const manager = await createStaff('shop_manager');
    await create(editor.token, { name: 'A' });
    const { body: b } = await create(editor.token, { name: 'B', action: 'submit' });
    const live = await Product.create({ name: 'C', price: 1, stock: 1, status: 'published' });
    await edit(editor.token, live._id, { name: 'C2' });

    const all = await adminList(manager.token);
    expect(all.body.reviewCount).toBe(2);
    const queue = await adminList(manager.token, 'status=review');
    expect(queue.body.products.map((p) => p.name).sort()).toEqual(['B', 'C']);
    const bRow = queue.body.products.find((p) => p.name === 'B');
    expect(bRow.canReview).toBe(true);
    expect(bRow.submittedByName).toBe(editor.user.username);

    const mine = (await adminList(editor.token, 'status=review')).body.products.find((p) => String(p._id) === String(b._id));
    expect(mine.canReview).toBe(false);
    expect(mine.canWithdraw).toBe(true);
    expect((await adminList(manager.token, 'status=draft')).body.products.map((p) => p.name)).toEqual(['A']);
    expect((await adminList(manager.token, 'status=published')).body.products.map((p) => p.name)).toEqual(['C']);
  });

  test('review actions on a product outside your branches look like a missing product', async () => {
    const owner = await createStaff('owner');
    const a = await Shop.create({ name: 'Avondale', location: 'Harare' });
    const b = await Shop.create({ name: 'Bulawayo CBD', location: 'Bulawayo' });
    const editor = await createStaff('catalogue_editor');
    const { body: p } = await create(editor.token, { action: 'submit', branchId: String(b._id) });
    const managerA = await createStaff('shop_manager', { allBranches: false, assignedBranches: [a._id] });
    expect((await act(managerA.token, p._id, 'approve')).status).toBe(404);
    expect((await act(owner.token, p._id, 'approve')).status).toBe(200);
  });
});

describe('migration', () => {
  test('marks products without a status as published, and is safe to run twice', async () => {
    const { migrateProductStatus } = require('../scripts/migrate-product-status');
    const db = mongoose.connection.db;
    await db.collection('products').insertMany([{ name: 'Old', price: 1 }, { name: 'Draft', price: 1, status: 'draft' }]);
    expect((await migrateProductStatus(db, { dryRun: true })).products).toBe(1);
    expect(await db.collection('products').countDocuments({ status: 'published' })).toBe(0);
    expect((await migrateProductStatus(db)).products).toBe(1);
    expect((await migrateProductStatus(db)).products).toBe(0);
    expect(await db.collection('products').findOne({ name: 'Draft' })).toMatchObject({ status: 'draft' });
  });
});

describe('saving the whole form back', () => {
  test('an empty discount on a product without one is not a price change', async () => {
    const editor = await createStaff('catalogue_editor');
    const product = await Product.create({ name: 'Toaster', price: 30, stock: 2, status: 'published' });
    const res = await edit(editor.token, product._id, { name: 'Toaster', price: 30, stock: 2, discountPrice: null, description: 'Two-slice' });
    expect(res.status).toBe(202);
    expect(res.body.pendingChanges).toEqual({ description: 'Two-slice' });
  });

  test('clearing an existing discount still needs the price permission', async () => {
    const editor = await createStaff('catalogue_editor');
    const product = await Product.create({ name: 'Toaster', price: 30, stock: 2, discountPrice: 25, status: 'published' });
    expect((await edit(editor.token, product._id, { discountPrice: null })).status).toBe(403);
  });
});

describe('units', () => {
  test('no unit is stored or guessed unless staff choose one', async () => {
    const manager = await createStaff('shop_manager');
    const { body: p } = await create(manager.token, { name: 'Kettle' });
    expect(p.unit).toBeUndefined();
    const app_ = (await request(app).get('/api/products')).body.products[0];
    expect(app_.unit).toBeUndefined();
  });

  test('a chosen unit is saved and shown to the app', async () => {
    const manager = await createStaff('shop_manager');
    const { body: p } = await create(manager.token, { name: 'Potatoes', unit: 'kg' });
    expect(p.unit).toBe('kg');
    expect((await request(app).get('/api/products')).body.products[0].unit).toBe('kg');
    const changed = await edit(manager.token, p._id, { unit: 'each' });
    expect(changed.body.unit).toBe('each');
  });

  test('units outside the list are refused, including in proposals', async () => {
    const manager = await createStaff('shop_manager');
    const editor = await createStaff('catalogue_editor');
    expect((await create(manager.token, { unit: 'bucket' })).status).toBe(400);
    const live = await Product.create({ name: 'Bread', price: 2, stock: 3, status: 'published' });
    expect((await edit(editor.token, live._id, { unit: 'bucket' })).status).toBe(400);
    const proposed = await edit(editor.token, live._id, { unit: 'each' });
    expect(proposed.status).toBe(202);
    expect(proposed.body.pendingChanges).toEqual({ unit: 'each' });
  });
});
