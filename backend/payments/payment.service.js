const crypto = require('crypto');
const Payment = require('../models/payment.model');
const Order = require('../models/order.model');
const { orderBranchId } = require('../lib/order_branch');
const Cart = require('../models/cart.model');
const Voucher = require('../models/voucher.model');
const client = require('./paynow.client');
const { priceCheckout, CheckoutError } = require('./pricing');
const stock = require('../lib/stock');

const { ACTIVE_STATUSES } = Payment;
const TERMINAL_FROM_PROVIDER = { cancelled: 'cancelled', failed: 'failed' };
const MAX_EVENTS = 50;

const expiryMinutes = () => {
  const n = Number(process.env.PAYMENT_EXPIRY_MINUTES);
  return Number.isFinite(n) && n > 0 ? n : 15;
};

const newReference = () => `SA-${crypto.randomBytes(8).toString('hex')}`;

// Logs only codes and references: never phone numbers, URLs or provider messages.
const logError = (what, err, reference) =>
  console.error(`Payment ${what}:`, reference || '-', err?.name, err?.code);

const event = (source, status, note) => ({
  $push: { events: { $each: [{ at: new Date(), source, status, note }], $slice: -MAX_EVENTS } },
});

const MESSAGES = {
  sent_mobile: 'Check your phone and enter your PIN to approve the payment.',
  sent_card: 'Finish paying on the Paynow page. This screen updates by itself.',
  created: 'Starting the payment...',
  paid: 'Payment received. You can follow your order in Order History.',
  cancelled: 'You cancelled the payment. No charge was made.',
  failed: 'The payment could not be completed (for example, insufficient funds). No charge was made.',
  init_failed: "We couldn't start the payment. No charge was made. Please try again.",
  expired: 'The payment was not approved in time. No charge was made.',
  out_of_stock: 'Some items sold out before you paid. No charge was made.',
};

const messageFor = (p) => {
  if (p.status === 'sent') return p.method === 'card' ? MESSAGES.sent_card : MESSAGES.sent_mobile;
  if (p.status === 'failed' && p.failure_reason === 'amount_mismatch') {
    return `We couldn't confirm this payment. Contact support with reference ${p.reference}.`;
  }
  if (p.status === 'failed' && p.failure_reason === 'init_failed') return MESSAGES.init_failed;
  if (p.status === 'failed' && p.failure_reason === 'out_of_stock') return MESSAGES.out_of_stock;
  return MESSAGES[p.status];
};

// What the app may see. Never the poll URL, phone number or event history.
const view = (p) => ({
  reference: p.reference,
  status: p.status,
  method: p.method,
  amount: p.amount,
  currency: p.currency,
  instructions: p.status === 'sent' ? p.instructions || undefined : undefined,
  redirectUrl: p.status === 'sent' ? p.redirect_url || undefined : undefined,
  orderId: p.order_id || undefined,
  message: messageFor(p),
  expiresAt: p.expires_at,
  paidAt: p.paid_at || undefined,
  createdAt: p.createdAt,
});

const isDuplicateKey = (err) => err?.code === 11000;

const findActive = (userId) =>
  Payment.findOne({ user_id: userId, purpose: 'shop_order', active: true });

const RELEASE_REASONS = {
  cancelled: 'Payment cancelled',
  failed: 'Payment failed',
  expired: 'Payment not approved in time',
};

// Moves a payment that is still created/sent to a terminal status, and gives back the
// stock it held.
const finish = async (payment, status, failureReason, source, note) => {
  const done = await Payment.findOneAndUpdate(
    { _id: payment._id, status: { $in: ACTIVE_STATUSES } },
    {
      $set: { status, ...(failureReason ? { failure_reason: failureReason } : {}) },
      $unset: { active: 1 },
      ...event(source, status, note),
    },
    { new: true }
  );
  if (done) await stock.releaseForPayment(Payment, done, RELEASE_REASONS[status] || 'Payment ended');
  return done;
};

// Creates the order, removes the ordered products from the cart and counts the voucher.
// Every step is safe to repeat, so the job can finish a payment interrupted half way.
const fulfil = async (payment) => {
  const orderId = `order_${payment.reference}`;
  const branchId = await orderBranchId(payment.items);
  const shortages = payment.stock_released ? await stock.retakeForLatePayment(Payment, payment) : [];
  await Order.updateOne(
    { order_id: orderId },
    {
      $setOnInsert: {
        order_id: orderId,
        user_id: payment.user_id,
        items: payment.items,
        shipping_address: payment.shipping_address || '',
        transaction_id: payment.paynow_reference || null,
        payment_reference: payment.reference,
        payment_status: 'paid',
        total_amount: payment.amount,
        discount_code: payment.discount_code || null,
        discount_amount: payment.discount_amount || 0,
        status: 'confirmed',
        branchId,
      },
    },
    { upsert: true }
  );
  if (shortages.length) await Order.updateOne({ order_id: orderId }, { $set: { stock_shortages: shortages } });

  const productIds = payment.items.map((i) => i.product?._id || i.product?.product_id).filter(Boolean);
  if (productIds.length) {
    await Cart.updateOne({ userId: payment.user_id }, { $pull: { items: { productId: { $in: productIds } } } });
  }

  if (payment.discount_code) {
    const claimed = await Payment.findOneAndUpdate(
      { _id: payment._id, voucher_counted: { $ne: true } },
      { $set: { voucher_counted: true } }
    );
    if (claimed) await Voucher.updateOne({ code: payment.discount_code }, { $inc: { usedCount: 1 } });
  }

  return Payment.findOneAndUpdate(
    { _id: payment._id },
    { $set: { order_id: orderId, fulfilled_at: new Date() } },
    { new: true }
  );
};

// Only the call that changes the status to paid goes on to fulfil.
const settle = async (payment, result, source) => {
  const claimed = await Payment.findOneAndUpdate(
    { _id: payment._id, status: { $ne: 'paid' }, failure_reason: { $ne: 'amount_mismatch' } },
    {
      $set: {
        status: 'paid',
        paid_at: new Date(),
        ...(result.paynowReference ? { paynow_reference: result.paynowReference } : {}),
      },
      $unset: { active: 1, failure_reason: 1 },
      ...event(source, 'paid'),
    },
    { new: true }
  );
  if (!claimed) return Payment.findById(payment._id);
  return fulfil(claimed);
};

const amountMatches = (payment, providerAmount) =>
  providerAmount !== undefined && Number(providerAmount).toFixed(2) === Number(payment.amount).toFixed(2);

// Applies a status read from Paynow (always from our own poll, never from a callback body).
const apply = async (payment, result, source) => {
  if (result.reference && result.reference !== payment.reference) {
    logError('poll reference mismatch', null, payment.reference);
    return payment;
  }
  if (result.status === 'paid') {
    if (!amountMatches(payment, result.amount)) {
      console.error('Payment amount mismatch:', payment.reference);
      const updated = await Payment.findOneAndUpdate(
        { _id: payment._id, status: { $ne: 'paid' } },
        {
          $set: { status: 'failed', failure_reason: 'amount_mismatch' },
          $unset: { active: 1 },
          ...event(source, 'failed', 'amount_mismatch'),
        },
        { new: true }
      );
      if (updated) await stock.releaseForPayment(Payment, updated, 'Payment amount did not match');
      return updated || Payment.findById(payment._id);
    }
    return settle(payment, result, source);
  }
  const terminal = TERMINAL_FROM_PROVIDER[result.status];
  if (terminal) return (await finish(payment, terminal, result.status, source)) || Payment.findById(payment._id);
  return payment;
};

const expireIfDue = async (payment, source) => {
  if (!ACTIVE_STATUSES.includes(payment.status) || payment.expires_at > new Date()) return payment;
  return (await finish(payment, 'expired', 'expired', source)) || Payment.findById(payment._id);
};

// Brings a payment up to date with Paynow. Safe to call any number of times.
const refresh = async (payment, source = 'poll') => {
  if (payment.status === 'paid') return payment.fulfilled_at ? payment : fulfil(payment);
  if (payment.failure_reason === 'amount_mismatch') return payment;
  if (!payment.poll_url) return expireIfDue(payment, source);

  let current = payment;
  try {
    const result = await client.poll(payment.poll_url);
    current = await apply(payment, result, source);
  } catch (err) {
    logError('poll failed', err, payment.reference);
  }
  return expireIfDue(current, source);
};

// Starts a shop checkout for the user's server cart. Resolves to { status, body }.
const startShopCheckout = async ({ userId, method, phone, shippingAddress, discountCode }) => {
  if (!client.isConfigured()) {
    return { status: 503, body: { message: 'Payments are not available right now. Please try again later.' } };
  }

  const existing = await findActive(userId);
  if (existing) {
    const current = await refresh(existing);
    if (current.active) {
      return { status: 409, body: { message: 'You already have a payment in progress.', payment: view(current) } };
    }
  }

  let priced;
  try {
    priced = await priceCheckout(userId, discountCode);
  } catch (err) {
    if (err instanceof CheckoutError) return { status: 400, body: { message: err.message } };
    throw err;
  }
  if (!(priced.total > 0)) return { status: 400, body: { message: 'Nothing to pay for this order.' } };

  let payment;
  try {
    payment = await Payment.create({
      reference: newReference(),
      user_id: userId,
      purpose: 'shop_order',
      method,
      phone: method === 'card' ? undefined : phone,
      amount: priced.total,
      items: priced.items,
      subtotal: priced.subtotal,
      discount_code: priced.discountCode,
      discount_amount: priced.discountAmount,
      shipping_address: typeof shippingAddress === 'string' ? shippingAddress.slice(0, 500) : '',
      status: 'created',
      active: true,
      expires_at: new Date(Date.now() + expiryMinutes() * 60000),
      branchId: await orderBranchId(priced.items),
    });
  } catch (err) {
    if (!isDuplicateKey(err)) throw err;
    const other = await findActive(userId);
    return {
      status: 409,
      body: { message: 'You already have a payment in progress.', ...(other ? { payment: view(other) } : {}) },
    };
  }

  // Hold the stock before asking the customer to pay, so two people can never pay for
  // the last item. Given back if the payment fails, is cancelled or expires.
  try {
    await stock.holdForPayment(Payment, payment);
  } catch (err) {
    if (!(err instanceof stock.StockError)) {
      await finish(payment, 'failed', 'init_failed', 'init', 'stock_hold_error');
      throw err;
    }
    await finish(payment, 'failed', 'out_of_stock', 'init', 'out_of_stock');
    return { status: 409, body: { message: `${err.message} Update your cart and try again. No charge was made.` } };
  }

  let started;
  try {
    started = await client.initiate({
      reference: payment.reference,
      amount: payment.amount,
      itemName: 'Africom shop order',
      method: method === 'card' ? 'web' : method,
      phone: payment.phone,
    });
  } catch (err) {
    logError('initiate failed', err, payment.reference);
    const failed = await finish(payment, 'failed', 'init_failed', 'init', err?.code);
    return { status: 502, body: { message: MESSAGES.init_failed, payment: view(failed || payment) } };
  }

  const sent = await Payment.findOneAndUpdate(
    { _id: payment._id, status: 'created' },
    {
      $set: {
        status: 'sent',
        poll_url: started.pollUrl,
        redirect_url: started.redirectUrl,
        instructions: started.instructions,
        paynow_reference: started.paynowReference,
      },
      ...event('init', 'sent'),
    },
    { new: true }
  );
  return { status: 201, body: { payment: view(sent || payment) } };
};

const getForUser = async (userId, reference) => {
  const payment = await Payment.findOne({ reference, user_id: userId });
  if (!payment) return null;
  return view(await refresh(payment));
};

const listForUser = async (userId) => {
  const payments = await Payment.find({ user_id: userId }).sort({ createdAt: -1 }).limit(50);
  return payments.map(view);
};

// Paynow result URL. The hash proves the body came from someone holding the integration
// key, but its status is still not trusted: the payment is re-polled from our stored URL.
// Resolves to the HTTP status to answer with.
const handleResult = async (rawBody) => {
  let result;
  try {
    result = client.parseResult(rawBody);
  } catch (err) {
    logError('result rejected', err);
    return 400;
  }
  const payment = result.reference ? await Payment.findOne({ reference: result.reference }) : null;
  if (!payment) return 200;
  await Payment.updateOne({ _id: payment._id }, event('callback', result.status, 'received'));
  await refresh(payment, 'callback');
  return 200;
};

// Expires overdue payments (after one last poll) and finishes paid payments whose order
// step was interrupted.
const runJobOnce = async () => {
  const overdue = await Payment.find({ status: { $in: ACTIVE_STATUSES }, expires_at: { $lte: new Date() } }).limit(50);
  for (const p of overdue) {
    try {
      await refresh(p, 'expiry');
    } catch (err) {
      logError('job refresh failed', err, p.reference);
    }
  }
  // Payments that ended unpaid but still hold stock (the release was interrupted).
  const holding = await Payment.find({
    status: { $in: ['failed', 'cancelled', 'expired'] },
    'stock_lines.0': { $exists: true },
    stock_released: { $ne: true },
  }).limit(50);
  for (const p of holding) {
    try {
      await stock.releaseForPayment(Payment, p, RELEASE_REASONS[p.status] || 'Payment ended');
    } catch (err) {
      logError('job release failed', err, p.reference);
    }
  }
  const unfinished = await Payment.find({ status: 'paid', fulfilled_at: null }).limit(50);
  for (const p of unfinished) {
    try {
      await fulfil(p);
    } catch (err) {
      logError('job fulfil failed', err, p.reference);
    }
  }
};

let timer = null;
const startPaymentJob = () => {
  if (timer) return;
  const n = Number(process.env.PAYMENT_JOB_INTERVAL_MS);
  const interval = Number.isFinite(n) && n >= 10000 ? n : 60000;
  timer = setInterval(() => {
    runJobOnce().catch((err) => logError('job run failed', err));
  }, interval);
  timer.unref();
};

module.exports = { startShopCheckout, getForUser, listForUser, handleResult, runJobOnce, startPaymentJob, view };
