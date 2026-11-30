const { Paynow } = require('paynow');

// Thin Paynow client. The paynow SDK (same contract and hash as the 1.2.0 SDK that
// FirstStreetWiFi runs in production) builds and checks the signed messages; the HTTP
// calls are made here so they have a timeout and never log request data (the SDK logs
// the whole request, phone number included, on any error).

const URL_INITIATE_WEB = 'https://www.paynow.co.zw/interface/initiatetransaction';
const URL_INITIATE_MOBILE = 'https://www.paynow.co.zw/interface/remotetransaction';
const PAYNOW_HOST = /^https:\/\/(www\.)?paynow\.co\.zw\//i;
const TIMEOUT_MS = 20000;

class PaynowError extends Error {
  // code: NOT_CONFIGURED | UNAVAILABLE | REJECTED | BAD_HASH | BAD_RESPONSE
  constructor(code, providerMessage) {
    super(`Paynow ${code}`);
    this.name = 'PaynowError';
    this.code = code;
    this.providerMessage = providerMessage;
  }
}

const isMock = () => process.env.PAYNOW_MOCK === 'true';

const settings = () => ({
  id: process.env.PAYNOW_INTEGRATION_ID || '',
  key: process.env.PAYNOW_INTEGRATION_KEY || '',
  authEmail: process.env.PAYNOW_AUTH_EMAIL || '',
  resultUrl: process.env.PAYNOW_RESULT_URL || '',
  returnUrl: process.env.PAYNOW_RETURN_URL || '',
});

const isConfigured = () => {
  if (isMock()) return true;
  const s = settings();
  return Boolean(s.id && s.key && s.authEmail && s.resultUrl && s.returnUrl);
};

const returnUrlFor = (base, reference) =>
  `${base}${base.includes('?') ? '&' : '?'}ref=${encodeURIComponent(reference)}`;

const sdk = (returnUrl) => {
  const s = settings();
  return new Paynow(s.id, s.key, s.resultUrl, returnUrl || s.returnUrl);
};

// Parses a Paynow reply and checks its hash. Error replies carry no hash.
const parseSigned = (pn, body) => {
  if (typeof body !== 'string' || !body) throw new PaynowError('BAD_HASH');
  const values = pn.parseQuery(body);
  const status = String(values.status || '').toLowerCase();
  if (status === 'error') throw new PaynowError('REJECTED', values.error || undefined);
  if (!pn.verifyHash(values)) throw new PaynowError('BAD_HASH');
  return { values, status };
};

const post = async (url, form) => {
  let res;
  try {
    res = await fetch(url, {
      method: 'POST',
      headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
      body: form ? new URLSearchParams(form).toString() : '',
      signal: AbortSignal.timeout(TIMEOUT_MS),
    });
  } catch (err) {
    throw new PaynowError('UNAVAILABLE');
  }
  if (!res.ok) throw new PaynowError('UNAVAILABLE');
  return res.text();
};

// Starts a payment. method is 'ecocash' or 'onemoney' (a prompt on the payer's phone)
// or 'web' (Paynow's own payment page, used for cards). Resolves to
// { pollUrl, instructions, paynowReference, redirectUrl }.
const initiate = async ({ reference, amount, itemName, method, phone }) => {
  if (isMock()) {
    return {
      pollUrl: `mock://poll/${reference}?amount=${Number(amount).toFixed(2)}`,
      instructions: method === 'web' ? undefined : 'Mock mode: no prompt is sent.',
      paynowReference: `MOCK-${reference}`,
      redirectUrl: method === 'web' ? `mock://pay/${reference}` : undefined,
    };
  }
  if (!isConfigured()) throw new PaynowError('NOT_CONFIGURED');

  const s = settings();
  const pn = sdk(returnUrlFor(s.returnUrl, reference));
  const payment = pn.createPayment(reference, s.authEmail);
  payment.add(itemName, Number(amount));
  const web = method === 'web';
  const form = web ? pn.build(payment) : pn.buildMobile(payment, phone, method);

  const body = await post(web ? URL_INITIATE_WEB : URL_INITIATE_MOBILE, form);
  const { values, status } = parseSigned(pn, body);
  if (status !== 'ok') throw new PaynowError('BAD_RESPONSE');
  if (!PAYNOW_HOST.test(values.pollurl || '')) throw new PaynowError('BAD_RESPONSE');
  if (web && !PAYNOW_HOST.test(values.browserurl || '')) throw new PaynowError('BAD_RESPONSE');

  return {
    pollUrl: values.pollurl,
    instructions: values.instructions || undefined,
    paynowReference: values.paynowreference || undefined,
    redirectUrl: web ? values.browserurl : undefined,
  };
};

const statusFields = (values, status) => ({
  reference: values.reference,
  paynowReference: values.paynowreference,
  amount: values.amount,
  status,
});

// Asks Paynow for the current status. Resolves to { reference, paynowReference, amount,
// status } with status lowercased ('paid', 'cancelled', 'failed', 'sent', ...).
const poll = async (pollUrl) => {
  if (isMock() && String(pollUrl).startsWith('mock://poll/')) {
    const url = new URL(pollUrl.replace('mock://', 'http://mock/'));
    return {
      reference: decodeURIComponent(url.pathname.split('/').pop()),
      paynowReference: 'MOCK',
      amount: url.searchParams.get('amount') || undefined,
      status: 'paid',
    };
  }
  if (!PAYNOW_HOST.test(String(pollUrl || ''))) throw new PaynowError('BAD_RESPONSE');
  if (!isConfigured()) throw new PaynowError('NOT_CONFIGURED');
  const pn = sdk();
  const { values, status } = parseSigned(pn, await post(pollUrl));
  return statusFields(values, status);
};

// Checks the hash of a raw Paynow result-URL body. Throws PaynowError BAD_HASH when it
// does not match. The caller must still re-poll: the body only says which payment to check.
const parseResult = (rawBody) => {
  const pn = sdk();
  const { values, status } = parseSigned(pn, rawBody);
  return statusFields(values, status);
};

module.exports = { initiate, poll, parseResult, isConfigured, isMock, PaynowError };
