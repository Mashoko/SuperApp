const request = require('supertest');
const mongoose = require('mongoose');
const { seedLegacyStaff, legacyStaffToken, createStaff } = require('./helpers/staff');
const { MongoMemoryServer } = require('mongodb-memory-server');

let mongoServer;
let app;
let Voucher;

const token = (role) => legacyStaffToken(role);

beforeAll(async () => {
  mongoServer = await MongoMemoryServer.create();
  process.env.MONGO_URI = mongoServer.getUri();
  app = require('../index');
  await new Promise((resolve) => {
    if (mongoose.connection.readyState === 1) return resolve();
    mongoose.connection.once('open', resolve);
  });
  Voucher = require('../models/voucher.model');
  await seedLegacyStaff([['super_admin'], ['shop_manager'], ['staff'], ['kyc_reviewer']]);
});

afterAll(async () => {
  await mongoose.disconnect();
  await mongoServer.stop();
});

beforeEach(async () => {
  await Voucher.deleteMany({});
  await Voucher.create({
    code: 'SECRET10',
    discountType: 'PERCENTAGE',
    value: 10,
    expirationDate: new Date(Date.now() + 86400000),
    isActive: true,
  });
});

describe('GET /api/vouchers (staff list)', () => {
  test('refuses anyone without a token, and returns no codes', async () => {
    const res = await request(app).get('/api/vouchers');
    expect(res.status).toBe(401);
    expect(JSON.stringify(res.body)).not.toContain('SECRET10');
  });

  test('refuses a KYC reviewer', async () => {
    const res = await request(app).get('/api/vouchers').set('Authorization', `Bearer ${token('kyc_reviewer')}`);
    expect(res.status).toBe(403);
  });

  test.each(['super_admin', 'shop_manager'])('lists vouchers for legacy %s', async (role) => {
    const res = await request(app).get('/api/vouchers').set('Authorization', `Bearer ${token(role)}`);
    expect(res.status).toBe(200);
    expect(res.body.map((v) => v.code)).toEqual(['SECRET10']);
  });

  test('lists vouchers for Marketing', async () => {
    const { token: t } = await createStaff('marketing');
    const res = await request(app).get('/api/vouchers').set('Authorization', `Bearer ${t}`);
    expect(res.status).toBe(200);
  });

  test('refuses a Catalogue editor (legacy staff)', async () => {
    const res = await request(app).get('/api/vouchers').set('Authorization', `Bearer ${token('staff')}`);
    expect(res.status).toBe(403);
  });
});

describe('POST /api/validate-voucher (customer check) still works without staff sign-in', () => {
  test('a valid code is accepted against a cart total', async () => {
    const res = await request(app).post('/api/validate-voucher').send({ code: 'secret10', cart_total: 50 });
    expect(res.status).toBe(200);
  });

  test('an unknown code is refused', async () => {
    const res = await request(app).post('/api/validate-voucher').send({ code: 'NOPE', cart_total: 50 });
    expect(res.status).toBe(404);
  });
});
