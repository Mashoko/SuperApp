const express = require('express');
const { resolveUser } = require('../middleware/resolve_user.middleware');
const { requireKycAccess } = require('../kyc/require_kyc_access.middleware');
const {
  paymentStartLimiter,
  paymentStatusLimiter,
  paynowResultLimiter,
} = require('../middleware/rate_limits');
const { normalizeZimMobile } = require('../lib/phone');
const { METHODS } = require('../models/payment.model');
const service = require('../payments/payment.service');

const router = express.Router();
const GENERIC = { message: 'Something went wrong.' };
const REFERENCE = /^SA-[0-9a-f]{16}$/;

// Paying needs a proven identity: legacy (client-supplied id) requests are refused.
const requireToken = (req, res, next) => {
  if (req.auth?.via !== 'token') return res.status(401).json({ message: 'Sign in required.' });
  next();
};

const signedIn = [resolveUser({ field: 'userId' }), requireToken, requireKycAccess];

// Paynow posts form-encoded status updates here. The raw body is needed to check its hash.
router.post(
  '/paynow/result',
  paynowResultLimiter,
  express.text({ type: '*/*', limit: '10kb' }),
  async (req, res) => {
    try {
      const status = await service.handleResult(typeof req.body === 'string' ? req.body : '');
      res.status(status).type('text/plain').send(status === 200 ? 'ok' : 'rejected');
    } catch (err) {
      console.error('Payment result handler failed:', err?.name, err?.code);
      res.status(500).type('text/plain').send('error');
    }
  }
);

// Where Paynow's page sends the customer after a card payment. The app finds out the
// result by itself; this page only tells the customer to go back.
router.get('/paynow/return', (req, res) => {
  res.type('html').send(`<!doctype html>
<html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
<title>Africom payment</title>
<style>body{font:16px/1.5 system-ui,sans-serif;margin:0;padding:48px 24px;color:#111827;background:#fff}
main{max-width:28rem;margin:0 auto}h1{font-size:22px;margin:0 0 8px}p{margin:0;color:#374151}</style></head>
<body><main><h1>Return to the Africom app</h1>
<p>Close this page. The app is checking your payment with Paynow and will show the result.</p></main></body></html>`);
});

router.post('/shop/checkout', ...signedIn, paymentStartLimiter, async (req, res) => {
  try {
    const { method, phone, shippingAddress, discountCode } = req.body ?? {};
    if (!METHODS.includes(method)) {
      return res.status(400).json({ message: 'Choose EcoCash, OneMoney or card.' });
    }
    let localPhone;
    if (method !== 'card') {
      localPhone = normalizeZimMobile(phone);
      if (!localPhone) {
        return res.status(400).json({ message: 'Enter a valid Zimbabwean mobile number, for example 077 123 4567.' });
      }
    }
    if (discountCode !== undefined && discountCode !== null && typeof discountCode !== 'string') {
      return res.status(400).json({ message: 'Invalid voucher code' });
    }
    const out = await service.startShopCheckout({
      userId: req.userId,
      method,
      phone: localPhone,
      shippingAddress,
      discountCode: discountCode || null,
    });
    res.status(out.status).json(out.body);
  } catch (err) {
    console.error('Checkout failed:', err?.name, err?.code);
    res.status(500).json(GENERIC);
  }
});

router.get('/', ...signedIn, paymentStatusLimiter, async (req, res) => {
  try {
    res.json({ payments: await service.listForUser(req.userId) });
  } catch (err) {
    console.error('Payment list failed:', err?.name, err?.code);
    res.status(500).json(GENERIC);
  }
});

router.get('/:reference', ...signedIn, paymentStatusLimiter, async (req, res) => {
  try {
    const { reference } = req.params;
    const payment = REFERENCE.test(reference) ? await service.getForUser(req.userId, reference) : null;
    if (!payment) return res.status(404).json({ message: 'Payment not found.' });
    res.json({ payment });
  } catch (err) {
    console.error('Payment status failed:', err?.name, err?.code);
    res.status(500).json(GENERIC);
  }
});

module.exports = router;
