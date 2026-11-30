const { Paynow } = require('paynow');
const client = require('../payments/paynow.client');

const ID = '1234';
const KEY = 'test-only-paynow-key-0000-000000000000';
const signer = new Paynow(ID, KEY);

// Builds a Paynow-style response body: values in order, then a hash over them.
const signed = (values, key = KEY) => {
  const hash = signer.generateHash(values, key);
  return Object.entries({ ...values, hash })
    .map(([k, v]) => `${encodeURIComponent(k)}=${encodeURIComponent(v)}`)
    .join('&');
};

const ENV = {
  PAYNOW_INTEGRATION_ID: ID,
  PAYNOW_INTEGRATION_KEY: KEY,
  PAYNOW_AUTH_EMAIL: 'merchant@example.com',
  PAYNOW_RESULT_URL: 'https://api.example.com/api/payments/paynow/result',
  PAYNOW_RETURN_URL: 'https://api.example.com/api/payments/paynow/return',
};

let fetchMock;
beforeEach(() => {
  Object.assign(process.env, ENV);
  delete process.env.PAYNOW_MOCK;
  fetchMock = jest.spyOn(global, 'fetch');
});
afterEach(() => {
  jest.restoreAllMocks();
  for (const k of Object.keys(ENV)) delete process.env[k];
});

const reply = (body, status = 200) =>
  fetchMock.mockResolvedValueOnce(new Response(body, { status }));

const POLL = 'https://www.paynow.co.zw/Interface/CheckPayment/?guid=abc';

describe('isConfigured', () => {
  test('true with all settings', () => expect(client.isConfigured()).toBe(true));
  test('false when the key is missing', () => {
    delete process.env.PAYNOW_INTEGRATION_KEY;
    expect(client.isConfigured()).toBe(false);
  });
  test('true in mock mode without settings', () => {
    for (const k of Object.keys(ENV)) delete process.env[k];
    process.env.PAYNOW_MOCK = 'true';
    expect(client.isConfigured()).toBe(true);
  });
});

describe('initiate (mobile)', () => {
  const args = { reference: 'SA-1', amount: 5, itemName: 'Africom shop order', method: 'ecocash', phone: '0770000000' };

  test('sends a signed request to the remote transaction URL and returns the poll URL', async () => {
    reply(signed({ status: 'Ok', instructions: 'Dial *151#', paynowreference: '999', pollurl: POLL }));
    const out = await client.initiate(args);
    expect(out).toEqual({ pollUrl: POLL, instructions: 'Dial *151#', paynowReference: '999', redirectUrl: undefined });

    const [url, init] = fetchMock.mock.calls[0];
    expect(url).toBe('https://www.paynow.co.zw/interface/remotetransaction');
    expect(init.method).toBe('POST');
    expect(init.signal).toBeDefined();
    const sent = Object.fromEntries(new URLSearchParams(init.body));
    expect(sent).toMatchObject({ id: ID, reference: 'SA-1', amount: '5', phone: '0770000000', method: 'ecocash', authemail: 'merchant@example.com' });
    expect(sent.resulturl).toBe(ENV.PAYNOW_RESULT_URL);
    const { hash, ...rest } = sent;
    expect(hash).toBe(signer.generateHash(rest, KEY));
  });

  test('a Paynow error reply throws PaynowError with Paynow\'s message', async () => {
    reply('status=Error&error=Invalid%20phone');
    await expect(client.initiate(args)).rejects.toMatchObject({ name: 'PaynowError', providerMessage: 'Invalid phone' });
  });

  test('a reply with a bad hash throws', async () => {
    reply(signed({ status: 'Ok', pollurl: POLL }, 'some-other-key'));
    await expect(client.initiate(args)).rejects.toMatchObject({ name: 'PaynowError', code: 'BAD_HASH' });
  });

  test('a poll URL that is not on paynow.co.zw is refused', async () => {
    reply(signed({ status: 'Ok', pollurl: 'https://evil.example.com/poll' }));
    await expect(client.initiate(args)).rejects.toMatchObject({ code: 'BAD_RESPONSE' });
  });

  test('a network failure throws PaynowError UNAVAILABLE', async () => {
    fetchMock.mockRejectedValueOnce(new TypeError('fetch failed'));
    await expect(client.initiate(args)).rejects.toMatchObject({ code: 'UNAVAILABLE' });
  });

  test('an HTTP error status throws UNAVAILABLE', async () => {
    reply('oops', 503);
    await expect(client.initiate(args)).rejects.toMatchObject({ code: 'UNAVAILABLE' });
  });

  test('not configured throws NOT_CONFIGURED without calling Paynow', async () => {
    delete process.env.PAYNOW_INTEGRATION_ID;
    await expect(client.initiate(args)).rejects.toMatchObject({ code: 'NOT_CONFIGURED' });
    expect(fetchMock).not.toHaveBeenCalled();
  });
});

describe('initiate (web, for cards)', () => {
  test('uses the web transaction URL and returns the Paynow page URL', async () => {
    reply(signed({ status: 'Ok', browserurl: 'https://www.paynow.co.zw/Payment/ConfirmPayment/1', pollurl: POLL }));
    const out = await client.initiate({ reference: 'SA-2', amount: 12.5, itemName: 'Africom shop order', method: 'web' });
    expect(out.redirectUrl).toBe('https://www.paynow.co.zw/Payment/ConfirmPayment/1');
    expect(fetchMock.mock.calls[0][0]).toBe('https://www.paynow.co.zw/interface/initiatetransaction');
    const sent = Object.fromEntries(new URLSearchParams(fetchMock.mock.calls[0][1].body));
    expect(sent.phone).toBeUndefined();
    expect(sent.returnurl).toContain('ref=SA-2');
  });

  test('a page URL that is not on paynow.co.zw is refused', async () => {
    reply(signed({ status: 'Ok', browserurl: 'https://evil.example.com/pay', pollurl: POLL }));
    await expect(
      client.initiate({ reference: 'SA-3', amount: 1, itemName: 'x', method: 'web' })
    ).rejects.toMatchObject({ code: 'BAD_RESPONSE' });
  });
});

describe('poll', () => {
  test('returns the lowercased status and amount from a signed reply', async () => {
    reply(signed({ reference: 'SA-1', paynowreference: '999', amount: '5.00', status: 'Paid', pollurl: POLL }));
    await expect(client.poll(POLL)).resolves.toEqual({
      reference: 'SA-1', paynowReference: '999', amount: '5.00', status: 'paid',
    });
    expect(fetchMock.mock.calls[0][0]).toBe(POLL);
  });

  test('a bad hash throws', async () => {
    reply(signed({ reference: 'SA-1', amount: '5.00', status: 'Paid' }, 'other'));
    await expect(client.poll(POLL)).rejects.toMatchObject({ code: 'BAD_HASH' });
  });

  test('refuses to poll a URL that is not on paynow.co.zw', async () => {
    await expect(client.poll('https://evil.example.com/x')).rejects.toMatchObject({ code: 'BAD_RESPONSE' });
    expect(fetchMock).not.toHaveBeenCalled();
  });
});

describe('parseResult (Paynow callback body)', () => {
  test('returns the fields of a correctly signed body', () => {
    const body = signed({ reference: 'SA-1', paynowreference: '999', amount: '5.00', status: 'Paid', pollurl: POLL });
    expect(client.parseResult(body)).toEqual({ reference: 'SA-1', paynowReference: '999', amount: '5.00', status: 'paid' });
  });

  test('a forged body throws BAD_HASH', () => {
    expect(() => client.parseResult('reference=SA-1&status=Paid&amount=5.00')).toThrow(
      expect.objectContaining({ code: 'BAD_HASH' })
    );
  });

  test('an empty body throws', () => {
    expect(() => client.parseResult('')).toThrow(expect.objectContaining({ code: 'BAD_HASH' }));
  });
});

describe('mock mode', () => {
  beforeEach(() => { process.env.PAYNOW_MOCK = 'true'; });

  test('initiate never calls Paynow', async () => {
    const out = await client.initiate({ reference: 'SA-9', amount: 1, itemName: 'x', method: 'ecocash', phone: '0770000000' });
    expect(out.pollUrl).toBe('mock://poll/SA-9?amount=1.00');
    expect(fetchMock).not.toHaveBeenCalled();
  });

  test('poll reports paid without calling Paynow', async () => {
    await expect(client.poll('mock://poll/SA-9?amount=1.00')).resolves.toMatchObject({ status: 'paid', reference: 'SA-9', amount: '1.00' });
    expect(fetchMock).not.toHaveBeenCalled();
  });
});
