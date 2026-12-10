const request = require('supertest');
const mongoose = require('mongoose');
const { MongoMemoryServer } = require('mongodb-memory-server');
const { createStaff, seedLegacyStaff, legacyStaffToken } = require('./helpers/staff');

let mongoServer;
let app;
let User;
let Product;
let AuditLog;
let roles;

const bearer = (t) => ({ Authorization: `Bearer ${t}` });
const tokenFromLink = (url) => decodeURIComponent(url.split('#token=')[1]);

beforeAll(async () => {
  mongoServer = await MongoMemoryServer.create();
  process.env.MONGO_URI = mongoServer.getUri();
  app = require('../index');
  await new Promise((resolve) => {
    if (mongoose.connection.readyState === 1) return resolve();
    mongoose.connection.once('open', resolve);
  });
  User = require('../models/user.model');
  Product = require('../models/product.model');
  AuditLog = require('../audit/audit_log.model');
  roles = require('../rbac/roles');
});

afterAll(async () => {
  await mongoose.disconnect();
  await mongoServer.stop();
});

afterEach(async () => {
  await Promise.all(['users', 'products', 'auditlogs', 'vouchers', 'orders'].map((n) => mongoose.connection.collection(n).deleteMany({})));
});

describe('role matrix', () => {
  const perms = (role) => roles.permissionsForRoles([role]);

  test('owner holds every permission', () => {
    expect(perms('owner').size).toBe(roles.PERMISSION_KEYS.size);
  });

  test('catalogue editor cannot change prices, stock, or delete', () => {
    const p = perms('catalogue_editor');
    expect(p.has('products.create')).toBe(true);
    expect(p.has('products.price.edit')).toBe(false);
    expect(p.has('products.stock.edit')).toBe(false);
    expect(p.has('products.delete')).toBe(false);
  });

  test('marketing has no orders, payments or inventory', () => {
    const p = [...perms('marketing')];
    expect(p.filter((k) => /^(orders|payments|inventory)\./.test(k))).toEqual([]);
  });

  test('fulfilment cannot cancel orders or refund', () => {
    const p = perms('orders_fulfilment');
    expect(p.has('orders.status.update')).toBe(true);
    expect(p.has('orders.cancel')).toBe(false);
    expect([...p].some((k) => k.startsWith('payments.'))).toBe(false);
  });

  test('KYC reviewer has KYC permissions only, and no settings or launch', () => {
    const p = [...perms('kyc_reviewer')];
    expect(p.every((k) => k.startsWith('kyc.'))).toBe(true);
    expect(p).not.toContain('kyc.settings.manage');
    expect(p).not.toContain('kyc.launch');
  });

  test('several roles give the union of their permissions', () => {
    const p = roles.permissionsForRoles(['catalogue_editor', 'marketing']);
    expect(p.has('products.create')).toBe(true);
    expect(p.has('vouchers.create')).toBe(true);
    expect(p.has('products.price.edit')).toBe(false);
  });

  test('legacy roles map to the agreed new roles', () => {
    expect(roles.effectiveRoles({ role: 'super_admin' })).toEqual(['owner']);
    expect(roles.effectiveRoles({ role: 'staff' })).toEqual(['catalogue_editor']);
    expect(roles.effectiveRoles({ role: 'kyc_reviewer', roles: [] })).toEqual(['kyc_reviewer']);
    expect(roles.effectiveRoles({ role: 'staff', roles: ['marketing'] })).toEqual(['marketing']);
  });
});

describe('product permissions on the server', () => {
  let product;
  beforeEach(async () => {
    product = await Product.create({ name: 'Bread', price: 2, stock: 10 });
  });
  const save = (token, body) => request(app).put(`/api/products/${product._id}`).set(bearer(token)).send(body);

  test('catalogue editor can propose details when the form sends the same price and stock back', async () => {
    const { token } = await createStaff('catalogue_editor');
    const res = await save(token, { name: 'Brown bread', price: 2, stock: 10 });
    expect(res.status).toBe(202);
    expect(res.body.name).toBe('Bread');
    expect(res.body.pendingChanges).toEqual({ name: 'Brown bread' });
  });

  test('catalogue editor cannot change the price or the stock', async () => {
    const { token } = await createStaff('catalogue_editor');
    expect((await save(token, { price: 1.5 })).status).toBe(403);
    expect((await save(token, { stock: 50 })).status).toBe(403);
    const fresh = await Product.findById(product._id);
    expect(fresh.price).toBe(2);
    expect(fresh.stock).toBe(10);
  });

  test('catalogue editor cannot delete; shop manager can', async () => {
    const editor = await createStaff('catalogue_editor');
    expect((await request(app).delete(`/api/products/${product._id}`).set(bearer(editor.token))).status).toBe(403);
    const manager = await createStaff('shop_manager');
    expect((await request(app).delete(`/api/products/${product._id}`).set(bearer(manager.token))).status).toBe(200);
  });

  test('a price change is logged with before and after', async () => {
    const { token, user } = await createStaff('shop_manager');
    expect((await save(token, { price: 1.5 })).status).toBe(200);
    const entry = await AuditLog.findOne({ action: 'PRODUCT_PRICE_UPDATED' }).lean();
    expect(entry.before).toEqual({ price: 2 });
    expect(entry.after).toEqual({ price: 1.5 });
    expect(String(entry.actorId)).toBe(String(user._id));
    expect(entry.resourceId).toBe(String(product._id));
  });

  test('KYC reviewer cannot touch products', async () => {
    const { token } = await createStaff('kyc_reviewer');
    expect((await request(app).post('/api/products').set(bearer(token)).send({ name: 'X', price: 1 })).status).toBe(403);
    expect((await save(token, { name: 'X' })).status).toBe(403);
  });

  test('marketing cannot change order status; fulfilment can, but cannot cancel', async () => {
    const Order = require('../models/order.model');
    const order = await Order.collection.insertOne({ userId: 'A', items: [], status: 'confirmed', totalAmount: 0 });
    const url = `/api/orders/${order.insertedId}/status`;
    const marketing = await createStaff('marketing');
    expect((await request(app).patch(url).set(bearer(marketing.token)).send({ status: 'processing' })).status).toBe(403);
    const fulfilment = await createStaff('orders_fulfilment');
    expect((await request(app).patch(url).set(bearer(fulfilment.token)).send({ status: 'processing' })).status).toBe(200);
    expect((await request(app).patch(url).set(bearer(fulfilment.token)).send({ status: 'cancelled' })).status).toBe(403);
  });
});

describe('sessions and disabled accounts', () => {
  test('a disabled account is refused on its very next request', async () => {
    const owner = await createStaff('owner');
    const editor = await createStaff('catalogue_editor');
    expect((await request(app).get('/api/admin/me').set(bearer(editor.token))).status).toBe(200);

    const off = await request(app).post(`/api/admin/staff/${editor.user._id}/disable`).set(bearer(owner.token)).send({ reason: 'left the company' });
    expect(off.status).toBe(200);
    expect(off.body.status).toBe('disabled');
    expect((await request(app).get('/api/admin/me').set(bearer(editor.token))).status).toBe(401);

    const login = await request(app).post('/api/auth/login').send({ username: editor.user.username, password: 'test-password-123' });
    expect(login.status).toBe(403);
    expect(await AuditLog.countDocuments({ action: 'STAFF_DISABLED', resourceId: String(editor.user._id) })).toBe(1);
  });

  test('sign-in returns roles and permissions, and records the time', async () => {
    const { user } = await createStaff(['catalogue_editor', 'marketing']);
    const res = await request(app).post('/api/auth/login').send({ username: user.username, password: 'test-password-123' });
    expect(res.status).toBe(200);
    expect(res.body.user.roles).toEqual(['catalogue_editor', 'marketing']);
    expect(res.body.user.permissions).toContain('vouchers.create');
    expect(res.body.user.permissions).not.toContain('products.price.edit');
    expect((await User.findById(user._id)).lastLoginAt).toBeInstanceOf(Date);
  });

  test('five wrong passwords lock the account for a while', async () => {
    const { user } = await createStaff('marketing');
    for (let i = 0; i < 5; i += 1) {
      expect((await request(app).post('/api/auth/login').send({ username: user.username, password: 'wrong' })).status).toBe(400);
    }
    const locked = await request(app).post('/api/auth/login').send({ username: user.username, password: 'test-password-123' });
    expect(locked.status).toBe(429);
  });

  test('a legacy account with no status or roles still signs in with its mapped role', async () => {
    await seedLegacyStaff([['shop_manager', 'old.manager']]);
    const res = await request(app).get('/api/admin/me').set(bearer(legacyStaffToken('shop_manager', 'old.manager')));
    expect(res.status).toBe(200);
    expect(res.body.roles).toEqual(['shop_manager']);
    expect(res.body.status).toBe('active');
  });
});

describe('staff management', () => {
  test('owner invites a staff member, who sets a password once and can then sign in', async () => {
    const owner = await createStaff('owner');
    const created = await request(app)
      .post('/api/admin/staff')
      .set(bearer(owner.token))
      .send({ username: 'tendai.m', name: 'Tendai Moyo', email: 'Tendai@Example.com', roles: ['catalogue_editor', 'marketing'] });
    expect(created.status).toBe(201);
    expect(created.body.staff.status).toBe('pending_invitation');
    expect(created.body.staff.email).toBe('tendai@example.com');
    expect(created.body.inviteUrl).toMatch(/\/set-password\.html#token=/);

    const token = tokenFromLink(created.body.inviteUrl);
    const check = await request(app).post('/api/auth/set-password/check').send({ token });
    expect(check.body).toMatchObject({ username: 'tendai.m', purpose: 'invite' });

    expect((await request(app).post('/api/auth/set-password').send({ token, password: 'short' })).status).toBe(400);
    const set = await request(app).post('/api/auth/set-password').send({ token, password: 'a long new password' });
    expect(set.status).toBe(200);
    expect((await request(app).post('/api/auth/set-password').send({ token, password: 'another long password' })).status).toBe(400);

    const login = await request(app).post('/api/auth/login').send({ username: 'tendai.m', password: 'a long new password' });
    expect(login.status).toBe(200);

    const audit = await AuditLog.find({ resourceId: created.body.staff.id }).lean();
    expect(audit.map((a) => a.action).sort()).toEqual(['STAFF_CREATED', 'STAFF_INVITE_ACCEPTED', 'STAFF_LOGIN']);
    expect(JSON.stringify(audit)).not.toMatch(/password|setPasswordToken/i);
  });

  test('a password reset link ends old sessions and expires', async () => {
    const owner = await createStaff('owner');
    const editor = await createStaff('catalogue_editor');
    const link = await request(app).post(`/api/admin/staff/${editor.user._id}/password-reset`).set(bearer(owner.token));
    expect(link.status).toBe(200);
    expect(link.body.purpose).toBe('reset');
    const ok = await request(app).post('/api/auth/set-password').send({ token: tokenFromLink(link.body.url), password: 'brand new password 1' });
    expect(ok.status).toBe(200);
    expect((await request(app).get('/api/admin/me').set(bearer(editor.token))).status).toBe(401);

    const again = await request(app).post(`/api/admin/staff/${editor.user._id}/password-reset`).set(bearer(owner.token));
    await User.updateOne({ _id: editor.user._id }, { $set: { setPasswordTokenExpires: new Date(Date.now() - 1000) } });
    expect((await request(app).post('/api/auth/set-password').send({ token: tokenFromLink(again.body.url), password: 'brand new password 2' })).status).toBe(400);
  });

  test('a shop manager can view staff but cannot create, change roles or disable', async () => {
    const manager = await createStaff('shop_manager');
    const editor = await createStaff('catalogue_editor');
    expect((await request(app).get('/api/admin/staff').set(bearer(manager.token))).status).toBe(200);
    expect((await request(app).post('/api/admin/staff').set(bearer(manager.token)).send({ username: 'x.y.z', roles: ['marketing'] })).status).toBe(403);
    expect((await request(app).put(`/api/admin/staff/${manager.user._id}/roles`).set(bearer(manager.token)).send({ roles: ['owner'] })).status).toBe(403);
    expect((await request(app).post(`/api/admin/staff/${editor.user._id}/disable`).set(bearer(manager.token))).status).toBe(403);
  });

  test('nobody can change their own roles or disable themselves', async () => {
    const owner = await createStaff('owner');
    expect((await request(app).put(`/api/admin/staff/${owner.user._id}/roles`).set(bearer(owner.token)).send({ roles: ['marketing'] })).status).toBe(403);
    expect((await request(app).post(`/api/admin/staff/${owner.user._id}/disable`).set(bearer(owner.token))).status).toBe(403);
  });

  test('owners can demote other owners, but a non-owner can never act on an owner', async () => {
    const a = await createStaff('owner');
    const b = await createStaff('owner');
    expect((await request(app).put(`/api/admin/staff/${b.user._id}/roles`).set(bearer(a.token)).send({ roles: ['shop_manager'] })).status).toBe(200);
    // b is now a shop manager: no role changes, and no acting on the remaining owner.
    expect((await request(app).put(`/api/admin/staff/${a.user._id}/roles`).set(bearer(b.token)).send({ roles: ['marketing'] })).status).toBe(403);
    expect((await request(app).post(`/api/admin/staff/${a.user._id}/disable`).set(bearer(b.token))).status).toBe(403);
    expect(await User.countDocuments({ status: 'active', roles: 'owner' })).toBe(1);

    const { canManage, checkGrantable } = require('../routes/staff.routes');
    expect(checkGrantable(roles.permissionsForRoles(['shop_manager']), ['owner'])).toMatch(/only give roles/);
    expect(checkGrantable(roles.permissionsForRoles(['owner']), ['nope'])).toMatch(/Unknown role/);
    expect(checkGrantable(roles.permissionsForRoles(['owner']), [])).toMatch(/at least one/);
    expect(canManage(roles.permissionsForRoles(['shop_manager']), { roles: ['owner'] })).toBe(false);
    expect(canManage(roles.permissionsForRoles(['owner']), { roles: ['shop_manager'] })).toBe(true);
  });

  test('search, role and status filters', async () => {
    const owner = await createStaff('owner', { name: 'Chipo Owner' });
    await createStaff('marketing', { name: 'Rudo Banda', email: 'rudo@example.com' });
    await createStaff('kyc_reviewer', { status: 'disabled' });
    const list = (q) => request(app).get(`/api/admin/staff?${q}`).set(bearer(owner.token));
    expect((await list('q=rudo')).body.items.map((s) => s.name)).toEqual(['Rudo Banda']);
    expect((await list('role=marketing')).body.total).toBe(1);
    expect((await list('status=disabled')).body.items[0].roles).toEqual(['kyc_reviewer']);
    expect(JSON.stringify((await list('')).body)).not.toMatch(/password|tokenVersion/);
  });
});

describe('activity log', () => {
  test('needs audit.view, and filters by action', async () => {
    const manager = await createStaff('shop_manager');
    await request(app).post('/api/products').set(bearer(manager.token)).send({ name: 'Rice', price: 3, stock: 5 });
    const editor = await createStaff('catalogue_editor');
    expect((await request(app).get('/api/admin/audit').set(bearer(editor.token))).status).toBe(403);
    const res = await request(app).get('/api/admin/audit?action=PRODUCT_CREATED').set(bearer(manager.token));
    expect(res.status).toBe(200);
    expect(res.body.total).toBe(1);
    expect(res.body.items[0].after.name).toBe('Rice');
    const facets = await request(app).get('/api/admin/audit/facets').set(bearer(manager.token));
    expect(facets.body.actions).toContain('PRODUCT_CREATED');
  });

  test('entries cannot be edited or deleted', async () => {
    const entry = await AuditLog.create({ action: 'TEST', resourceType: 'test' });
    await expect(AuditLog.updateOne({ _id: entry._id }, { action: 'X' })).rejects.toThrow(/append-only/);
    await expect(AuditLog.deleteOne({ _id: entry._id })).rejects.toThrow(/append-only/);
    await expect(AuditLog.findOneAndDelete({ _id: entry._id })).rejects.toThrow(/append-only/);
    entry.action = 'CHANGED';
    await expect(entry.save()).rejects.toThrow(/append-only/);
  });
});

describe('KYC access', () => {
  test('a KYC reviewer can review but not change settings or launch; the owner can', async () => {
    const reviewer = await createStaff('kyc_reviewer');
    expect((await request(app).get('/api/admin/kyc/users').set(bearer(reviewer.token))).status).toBe(200);
    expect((await request(app).put('/api/admin/kyc/settings').set(bearer(reviewer.token)).send({})).status).toBe(403);
    expect((await request(app).post('/api/admin/kyc/settings/launch').set(bearer(reviewer.token)).send({})).status).toBe(403);
    const editor = await createStaff('catalogue_editor');
    expect((await request(app).get('/api/admin/kyc/users').set(bearer(editor.token))).status).toBe(403);
    const owner = await createStaff('owner');
    expect((await request(app).put('/api/admin/kyc/settings').set(bearer(owner.token)).send({})).status).not.toBe(403);
  });
});

describe('migration script', () => {
  test('maps legacy roles once and is safe to run again', async () => {
    const { migrateStaffRoles } = require('../scripts/migrate-staff-roles');
    const users = mongoose.connection.collection('users');
    await users.insertMany([
      { username: 'a', role: 'super_admin', password: 'x' },
      { username: 'b', role: 'staff', password: 'x' },
      { username: 'c', role: 'kyc_reviewer', password: 'x' },
      { username: 'd', roles: ['marketing'], status: 'active', password: 'x' },
    ]);
    const dry = await migrateStaffRoles(mongoose.connection.db, { dryRun: true });
    expect(dry).toHaveLength(3);
    expect(await users.countDocuments({ roles: { $exists: true } })).toBe(1);

    await migrateStaffRoles(mongoose.connection.db);
    const byName = Object.fromEntries((await users.find().toArray()).map((u) => [u.username, u]));
    expect(byName.a.roles).toEqual(['owner']);
    expect(byName.b.roles).toEqual(['catalogue_editor']);
    expect(byName.c.roles).toEqual(['kyc_reviewer']);
    expect(byName.a.role).toBe('super_admin'); // kept for rollback
    expect(byName.d.roles).toEqual(['marketing']);
    expect(await migrateStaffRoles(mongoose.connection.db)).toHaveLength(0);
  });
});
