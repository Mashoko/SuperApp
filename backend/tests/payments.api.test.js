const request = require('supertest');
const mongoose = require('mongoose');
const { MongoMemoryServer } = require('mongodb-memory-server');
const { Paynow } = require('paynow');
const { createAppUserWithToken } = require('./helpers/app_user');

const KEY = 'test-only-paynow-key-0000-000000000000';
const POLL = (ref) => `https://www.paynow.co.zw/Interface/CheckPayment/?guid=${ref}`;

let mongoServer;
let app;
let client;
let Payment;
let Order;
let Cart;
let Product;
let Voucher;
let service;

beforeAll(async () => {
  mongoServer = await MongoMemoryServer.create();
  process.env.MONGO_URI = mongoServer.getUri();
  app = require('../index');
  client = require('../payments/paynow.client');
  service = require('../payments/payment.service');
  Payment = require('../models/payment.model');
  Order = require('../models/order.model');
  Cart = require('../models/cart.model');
  Product = require('../models/product.model');
  Voucher = require('../models/voucher.model');
  await new Promise((resolve) => {
    if (mongoose.connection.readyState === 1) return resolve();
    mongoose.connection.once('open', resolve);
  });
  await Payment.init();
});

let initiateMock;
let pollMock;
beforeEach(() => {
  process.env.PAYNOW_INTEGRATION_KEY = KEY;
  process.env.PAYNOW_INTEGRATION_ID = '1234';
  jest.spyOn(client, 'isConfigured').mockReturnValue(true);
  initiateMock = jest.spyOn(client, 'initiate').mockImplementation(async ({ reference, method }) => ({
    pollUrl: POLL(reference),
    instructions: method === 'card' || method === 'web' ? undefined : 'Dial *151#',
    paynowReference: 'PN-1',
    redirectUrl: method === 'web' ? 'https://www.paynow.co.zw/Payment/ConfirmPayment/1' : undefined,
  }));
  pollMock = jest.spyOn(client, 'poll').mockResolvedValue({ status: 'sent' });
});

afterEach(async () => {
  jest.restoreAllMocks();
  delete process.env.LEGACY_USERID_ROUTES;
  delete process.env.PAYNOW_INTEGRATION_KEY;
  delete process.env.PAYNOW_INTEGRATION_ID;
  const names = ['appusers', 'payments', 'orders', 'carts', 'products', 'vouchers'];
  await Promise.all(names.map((n) => mongoose.connection.collection(n).deleteMany({})));
});

afterAll(async () => {
  await mongoose.disconnect();
  await mongoServer.stop();
});

let seq = 0;
const newUser = () => {
  seq += 1;
  return createAppUserWithToken({ sipUsername: `+26377400${String(seq).padStart(4, '0')}` });
};
const auth = (token) => ({ Authorization: `Bearer ${token}` });

const withCart = async (sipUsername, lines = [{ price: 3, quantity: 2 }]) => {
  const items = [];
  for (const [i, l] of lines.entries()) {
    const p = await Product.create({ name: `Item ${i}`, price: l.price, stock: l.stock ?? 100, isAvailable: l.isAvailable ?? true });
    items.push({ productId: p._id, quantity: l.quantity });
  }
  await Cart.create({ userId: sipUsername, items });
  return items;
};

const checkout = (token, body = { method: 'ecocash', phone: '0770000000' }) =>
  request(app).post('/api/payments/shop/checkout').set(auth(token)).send(body);

const signedResult = (values) => {
  const pn = new Paynow('1234', KEY);
  const hash = pn.generateHash(values, KEY);
  return Object.entries({ ...values, hash })
    .map(([k, v]) => `${encodeURIComponent(k)}=${encodeURIComponent(v)}`)
    .join('&');
};

const postResult = (body) =>
  request(app)
    .post('/api/payments/paynow/result')
    .set('Content-Type', 'application/x-www-form-urlencoded')
    .send(body);

describe('POST /api/payments/shop/checkout', () => {
  test('prices the server cart, starts a Paynow prompt and returns instructions', async () => {
    const { appUser, token } = await newUser();
    await withCart(appUser.sipUsername, [{ price: 3, quantity: 2 }, { price: 1.25, quantity: 1 }]);

    const res = await checkout(token, { method: 'ecocash', phone: '+263 77 000 0000', amount: 0.01, total: 0.01 });

    expect(res.status).toBe(201);
    expect(res.body.payment).toMatchObject({
      status: 'sent', method: 'ecocash', amount: 7.25, currency: 'USD', instructions: 'Dial *151#',
    });
    expect(res.body.payment.reference).toMatch(/^SA-[0-9a-f]{16}$/);
    expect(res.body.payment.pollUrl).toBeUndefined();
    expect(initiateMock).toHaveBeenCalledWith(expect.objectContaining({
      amount: 7.25, method: 'ecocash', phone: '0770000000', reference: res.body.payment.reference,
    }));
    const stored = await Payment.findOne({ reference: res.body.payment.reference });
    expect(stored.user_id).toBe(appUser.sipUsername);
    expect(stored.poll_url).toBe(POLL(stored.reference));
    expect(await Order.countDocuments()).toBe(0);
  });

  test('card uses the Paynow web page and returns its URL', async () => {
    const { appUser, token } = await newUser();
    await withCart(appUser.sipUsername);
    const res = await checkout(token, { method: 'card' });
    expect(res.status).toBe(201);
    expect(initiateMock).toHaveBeenCalledWith(expect.objectContaining({ method: 'web' }));
    expect(res.body.payment).toMatchObject({ method: 'card', redirectUrl: 'https://www.paynow.co.zw/Payment/ConfirmPayment/1' });
  });

  test('applies a valid voucher without counting it yet', async () => {
    const { appUser, token } = await newUser();
    await withCart(appUser.sipUsername, [{ price: 10, quantity: 1 }]);
    await Voucher.create({ code: 'TEN', discountType: 'PERCENTAGE', value: 10, expirationDate: new Date(Date.now() + 86400000) });
    const res = await checkout(token, { method: 'onemoney', phone: '0710000000', discountCode: 'ten' });
    expect(res.status).toBe(201);
    expect(res.body.payment.amount).toBe(9);
    expect((await Voucher.findOne({ code: 'TEN' })).usedCount).toBe(0);
  });

  test.each([
    [{ method: 'paypal', phone: '0770000000' }, 'Choose EcoCash, OneMoney or card.'],
    [{ method: 'ecocash' }, 'Enter a valid Zimbabwean mobile number, for example 077 123 4567.'],
    [{ method: 'ecocash', phone: 'abc' }, 'Enter a valid Zimbabwean mobile number, for example 077 123 4567.'],
  ])('rejects %p', async (body, message) => {
    const { appUser, token } = await newUser();
    await withCart(appUser.sipUsername);
    const res = await checkout(token, body);
    expect(res.status).toBe(400);
    expect(res.body.message).toBe(message);
    expect(initiateMock).not.toHaveBeenCalled();
  });

  test('rejects an empty cart', async () => {
    const { token } = await newUser();
    const res = await checkout(token);
    expect(res.status).toBe(400);
    expect(res.body.message).toBe('Your cart is empty.');
  });

  test('rejects a cart with an unavailable product', async () => {
    const { appUser, token } = await newUser();
    await withCart(appUser.sipUsername, [{ price: 2, quantity: 1, isAvailable: false }]);
    const res = await checkout(token);
    expect(res.status).toBe(400);
    expect(res.body.message).toBe('Item 0 is no longer available. Remove it from your cart to continue.');
  });

  test('rejects an invalid voucher', async () => {
    const { appUser, token } = await newUser();
    await withCart(appUser.sipUsername);
    const res = await checkout(token, { method: 'ecocash', phone: '0770000000', discountCode: 'NOPE' });
    expect(res.status).toBe(400);
    expect(res.body.message).toBe('Invalid voucher code');
  });

  test('rejects a total of zero after the voucher', async () => {
    const { appUser, token } = await newUser();
    await withCart(appUser.sipUsername, [{ price: 5, quantity: 1 }]);
    await Voucher.create({ code: 'ALL', discountType: 'FIXED', value: 50, expirationDate: new Date(Date.now() + 86400000) });
    const res = await checkout(token, { method: 'ecocash', phone: '0770000000', discountCode: 'ALL' });
    expect(res.status).toBe(400);
    expect(res.body.message).toBe('Nothing to pay for this order.');
  });

  test('requires a signed-in app user', async () => {
    const res = await request(app).post('/api/payments/shop/checkout').send({ method: 'ecocash', phone: '0770000000' });
    expect(res.status).toBe(401);
  });

  test('legacy mode without a token is still refused', async () => {
    process.env.LEGACY_USERID_ROUTES = 'true';
    const res = await request(app)
      .post('/api/payments/shop/checkout')
      .send({ userId: '+263774000999', method: 'ecocash', phone: '0770000000' });
    expect(res.status).toBe(401);
  });

  test('a second checkout while one is in progress returns 409 with the first payment', async () => {
    const { appUser, token } = await newUser();
    await withCart(appUser.sipUsername);
    const first = await checkout(token);
    const second = await checkout(token);
    expect(second.status).toBe(409);
    expect(second.body.payment.reference).toBe(first.body.payment.reference);
    expect(initiateMock).toHaveBeenCalledTimes(1);
  });

  test('two checkouts at the same moment start only one payment', async () => {
    const { appUser, token } = await newUser();
    await withCart(appUser.sipUsername);
    const [a, b] = await Promise.all([checkout(token), checkout(token)]);
    expect([a.status, b.status].sort()).toEqual([201, 409]);
    expect(await Payment.countDocuments()).toBe(1);
  });

  test('a Paynow rejection fails the payment with a clear message and frees the user to retry', async () => {
    const { appUser, token } = await newUser();
    await withCart(appUser.sipUsername);
    initiateMock.mockRejectedValueOnce(new client.PaynowError('REJECTED', 'Invalid phone'));
    const res = await checkout(token);
    expect(res.status).toBe(502);
    expect(res.body.message).toBe("We couldn't start the payment. No charge was made. Please try again.");
    expect(res.body.payment.status).toBe('failed');
    expect((await checkout(token)).status).toBe(201);
  });

  test('a Paynow timeout is reported the same way', async () => {
    const { appUser, token } = await newUser();
    await withCart(appUser.sipUsername);
    initiateMock.mockRejectedValueOnce(new client.PaynowError('UNAVAILABLE'));
    const res = await checkout(token);
    expect(res.status).toBe(502);
  });

  test('503 when Paynow is not configured', async () => {
    client.isConfigured.mockReturnValue(false);
    const { appUser, token } = await newUser();
    await withCart(appUser.sipUsername);
    const res = await checkout(token);
    expect(res.status).toBe(503);
    expect(res.body.message).toBe('Payments are not available right now. Please try again later.');
  });
});

describe('GET /api/payments/:reference', () => {
  const start = async () => {
    const user = await newUser();
    await withCart(user.appUser.sipUsername, [{ price: 3, quantity: 2 }]);
    const res = await checkout(user.token);
    return { ...user, reference: res.body.payment.reference };
  };

  test('still pending while Paynow says sent', async () => {
    const { token, reference } = await start();
    const res = await request(app).get(`/api/payments/${reference}`).set(auth(token));
    expect(res.status).toBe(200);
    expect(res.body.payment.status).toBe('sent');
    expect(pollMock).toHaveBeenCalledWith(POLL(reference));
  });

  test('paid: creates the confirmed order, clears the ordered items and counts the voucher once', async () => {
    const user = await newUser();
    const [item] = await withCart(user.appUser.sipUsername, [{ price: 10, quantity: 1 }]);
    await Voucher.create({ code: 'FIVE', discountType: 'FIXED', value: 5, expirationDate: new Date(Date.now() + 86400000) });
    const started = await checkout(user.token, { method: 'ecocash', phone: '0770000000', discountCode: 'FIVE' });
    const { reference } = started.body.payment;
    pollMock.mockResolvedValue({ status: 'paid', amount: '5.00', reference, paynowReference: 'PN-77' });

    const res = await request(app).get(`/api/payments/${reference}`).set(auth(user.token));
    expect(res.body.payment).toMatchObject({ status: 'paid', message: 'Payment received. You can follow your order in Order History.' });
    expect(res.body.payment.orderId).toBeTruthy();

    const order = await Order.findOne({ order_id: res.body.payment.orderId });
    expect(order).toMatchObject({
      user_id: user.appUser.sipUsername, payment_status: 'paid', status: 'confirmed',
      total_amount: 5, transaction_id: 'PN-77', payment_reference: reference, discount_code: 'FIVE',
    });
    const cart = await Cart.findOne({ userId: user.appUser.sipUsername });
    expect(cart.items.find((i) => String(i.productId) === String(item.productId))).toBeUndefined();

    await request(app).get(`/api/payments/${reference}`).set(auth(user.token));
    expect(await Order.countDocuments()).toBe(1);
    expect((await Voucher.findOne({ code: 'FIVE' })).usedCount).toBe(1);
  });

  test('cancelled on the phone', async () => {
    const { token, reference } = await start();
    pollMock.mockResolvedValue({ status: 'cancelled', reference });
    const res = await request(app).get(`/api/payments/${reference}`).set(auth(token));
    expect(res.body.payment).toMatchObject({ status: 'cancelled', message: 'You cancelled the payment. No charge was made.' });
    expect(await Order.countDocuments()).toBe(0);
  });

  test('failed (for example insufficient funds)', async () => {
    const { token, reference } = await start();
    pollMock.mockResolvedValue({ status: 'failed', reference });
    const res = await request(app).get(`/api/payments/${reference}`).set(auth(token));
    expect(res.body.payment.status).toBe('failed');
    expect(res.body.payment.message).toBe('The payment could not be completed (for example, insufficient funds). No charge was made.');
  });

  test('an amount that does not match is never settled', async () => {
    const { token, reference } = await start();
    pollMock.mockResolvedValue({ status: 'paid', amount: '0.01', reference });
    const res = await request(app).get(`/api/payments/${reference}`).set(auth(token));
    expect(res.body.payment.status).toBe('failed');
    expect(res.body.payment.message).toBe(`We couldn't confirm this payment. Contact support with reference ${reference}.`);
    expect(await Order.countDocuments()).toBe(0);

    pollMock.mockResolvedValue({ status: 'paid', amount: '6.00', reference });
    await request(app).get(`/api/payments/${reference}`).set(auth(token));
    expect(await Order.countDocuments()).toBe(0);
  });

  test('a reply for a different reference is ignored', async () => {
    const { token, reference } = await start();
    pollMock.mockResolvedValue({ status: 'paid', amount: '6.00', reference: 'SA-someoneelse' });
    const res = await request(app).get(`/api/payments/${reference}`).set(auth(token));
    expect(res.body.payment.status).toBe('sent');
    expect(await Order.countDocuments()).toBe(0);
  });

  test('a Paynow outage while polling keeps it pending', async () => {
    const { token, reference } = await start();
    pollMock.mockRejectedValue(new client.PaynowError('UNAVAILABLE'));
    const res = await request(app).get(`/api/payments/${reference}`).set(auth(token));
    expect(res.status).toBe(200);
    expect(res.body.payment.status).toBe('sent');
  });

  test('expires after the payment window and frees the user to retry', async () => {
    const { token, reference } = await start();
    await Payment.updateOne({ reference }, { $set: { expires_at: new Date(Date.now() - 1000) } });
    const res = await request(app).get(`/api/payments/${reference}`).set(auth(token));
    expect(res.body.payment).toMatchObject({ status: 'expired', message: 'The payment was not approved in time. No charge was made.' });
    expect((await checkout(token)).status).toBe(201);
  });

  test('a payment confirmed after it expired is still honoured', async () => {
    const { token, reference } = await start();
    await Payment.updateOne({ reference }, { $set: { expires_at: new Date(Date.now() - 1000) } });
    await request(app).get(`/api/payments/${reference}`).set(auth(token));
    pollMock.mockResolvedValue({ status: 'paid', amount: '6.00', reference });
    await postResult(signedResult({ reference, paynowreference: 'PN-1', amount: '6.00', status: 'Paid', pollurl: POLL(reference) }));
    expect((await Payment.findOne({ reference })).status).toBe('paid');
    expect(await Order.countDocuments()).toBe(1);
  });

  test("another user's payment is 404", async () => {
    const { reference } = await start();
    const other = await newUser();
    const res = await request(app).get(`/api/payments/${reference}`).set(auth(other.token));
    expect(res.status).toBe(404);
  });

  test('unknown reference is 404', async () => {
    const { token } = await newUser();
    expect((await request(app).get('/api/payments/SA-0000000000000000').set(auth(token))).status).toBe(404);
  });

  test('requires sign-in', async () => {
    expect((await request(app).get('/api/payments/SA-0000000000000000')).status).toBe(401);
  });
});

describe('GET /api/payments', () => {
  test("lists only the caller's payments, newest first, without internal fields", async () => {
    const a = await newUser();
    const b = await newUser();
    await withCart(a.appUser.sipUsername);
    await withCart(b.appUser.sipUsername);
    const mine = await checkout(a.token);
    await checkout(b.token);
    const res = await request(app).get('/api/payments').set(auth(a.token));
    expect(res.status).toBe(200);
    expect(res.body.payments).toHaveLength(1);
    expect(res.body.payments[0].reference).toBe(mine.body.payment.reference);
    for (const key of ['poll_url', 'pollUrl', 'phone', 'events', 'user_id', '_id']) {
      expect(res.body.payments[0]).not.toHaveProperty(key);
    }
  });
});

describe('POST /api/payments/paynow/result', () => {
  const start = async () => {
    const user = await newUser();
    await withCart(user.appUser.sipUsername, [{ price: 3, quantity: 2 }]);
    const res = await checkout(user.token);
    return { ...user, reference: res.body.payment.reference };
  };

  test('a signed callback is checked by re-polling Paynow, then settles', async () => {
    const { reference } = await start();
    pollMock.mockResolvedValue({ status: 'paid', amount: '6.00', reference, paynowReference: 'PN-9' });
    const res = await postResult(signedResult({ reference, paynowreference: 'PN-9', amount: '6.00', status: 'Paid', pollurl: POLL(reference) }));
    expect(res.status).toBe(200);
    expect(pollMock).toHaveBeenCalledWith(POLL(reference));
    expect((await Payment.findOne({ reference })).status).toBe('paid');
    expect(await Order.countDocuments()).toBe(1);
  });

  test('a forged callback (no valid hash) changes nothing', async () => {
    const { reference } = await start();
    const res = await postResult(`reference=${reference}&status=Paid&amount=6.00`);
    expect(res.status).toBe(400);
    expect(pollMock).not.toHaveBeenCalled();
    expect((await Payment.findOne({ reference })).status).toBe('sent');
  });

  test('a signed callback saying paid while Paynow says otherwise does not settle', async () => {
    const { reference } = await start();
    pollMock.mockResolvedValue({ status: 'sent', reference });
    await postResult(signedResult({ reference, amount: '6.00', status: 'Paid', pollurl: POLL(reference) }));
    expect((await Payment.findOne({ reference })).status).toBe('sent');
    expect(await Order.countDocuments()).toBe(0);
  });

  test('duplicate and replayed callbacks create one order', async () => {
    const { reference } = await start();
    pollMock.mockResolvedValue({ status: 'paid', amount: '6.00', reference });
    const body = signedResult({ reference, amount: '6.00', status: 'Paid', pollurl: POLL(reference) });
    await Promise.all([postResult(body), postResult(body), postResult(body)]);
    await postResult(body);
    expect(await Order.countDocuments()).toBe(1);
    const p = await Payment.findOne({ reference });
    expect(p.events.filter((e) => e.source === 'callback' && e.note === 'received').length).toBe(4);
    expect(p.events.filter((e) => e.status === 'paid' && e.note !== 'received').length).toBe(1);
  });

  test('a callback for an unknown reference is acknowledged and ignored', async () => {
    const res = await postResult(signedResult({ reference: 'FSW-1-2', amount: '0.50', status: 'Paid' }));
    expect(res.status).toBe(200);
    expect(pollMock).not.toHaveBeenCalled();
  });
});

describe('GET /api/payments/paynow/return', () => {
  test('shows a plain page telling the user to go back to the app', async () => {
    const res = await request(app).get('/api/payments/paynow/return?ref=SA-1');
    expect(res.status).toBe(200);
    expect(res.headers['content-type']).toMatch(/text\/html/);
    expect(res.text).toContain('Return to the Africom app');
  });
});

describe('job', () => {
  test('expires overdue payments and finishes paid ones whose order was not created', async () => {
    const user = await newUser();
    await withCart(user.appUser.sipUsername);
    const { reference } = (await checkout(user.token)).body.payment;
    await Payment.updateOne({ reference }, { $set: { expires_at: new Date(Date.now() - 1000) } });

    const paidRef = 'SA-00000000000000aa';
    await Payment.create({
      reference: paidRef, user_id: user.appUser.sipUsername, purpose: 'shop_order', method: 'ecocash',
      amount: 6, currency: 'USD', items: [{ product: { name: 'X' }, quantity: 1, total: 6 }], subtotal: 6,
      status: 'paid', paid_at: new Date(), expires_at: new Date(),
    });

    await service.runJobOnce();

    expect((await Payment.findOne({ reference })).status).toBe('expired');
    expect(await Order.countDocuments({ payment_reference: paidRef })).toBe(1);
  });
});

describe('old routes', () => {
  test('the placeholder payment route is gone (410)', async () => {
    const { token } = await newUser();
    const res = await request(app)
      .post('/api/payments/africom/superapp-pay')
      .set(auth(token))
      .send({ amount: 5, currency: 'USD', reference: 'r1' });
    expect(res.status).toBe(410);
    expect(res.body.message).toBe('Please update the Africom app to pay for your order.');
  });

  test('POST /api/orders ignores client payment fields and prices from the server cart', async () => {
    const { appUser, token } = await newUser();
    await withCart(appUser.sipUsername, [{ price: 4, quantity: 1 }]);
    const res = await request(app)
      .post('/api/orders')
      .set(auth(token))
      .send({ items: [{ product: { name: 'Fake' }, quantity: 1, total: 0.01 }], total: 0.01, paymentStatus: 'paid', transactionId: 'TXN-1' });
    expect(res.status).toBe(201);
    expect(res.body).toMatchObject({ payment_status: 'pending', status: 'pending', total_amount: 4, transaction_id: null });
    expect(res.body.items[0].product.name).toBe('Item 0');
  });

  test('validating a voucher no longer uses it up', async () => {
    await Voucher.create({ code: 'ONCE', discountType: 'FIXED', value: 1, usageLimit: 1, expirationDate: new Date(Date.now() + 86400000) });
    const a = await request(app).post('/api/validate-voucher').send({ code: 'ONCE', cart_total: 10 });
    const b = await request(app).post('/api/validate-voucher').send({ code: 'ONCE', cart_total: 10 });
    expect(a.body).toMatchObject({ valid: true, discount_amount: 1 });
    expect(b.status).toBe(200);
    expect((await Voucher.findOne({ code: 'ONCE' })).usedCount).toBe(0);
  });
});
