# Shop checkout payments with Paynow: discovery and design

Status: **approved 2026-11-30 (decisions in section 7). Stage 1 (backend) built; see backend/docs/payments.md.**
Date: 2026-11-30

## 1. Summary

- FirstStreetWiFi ("Africom Hotspot") takes real money through **Paynow**, using the official `paynow` Node SDK (installed version 1.2.0). It uses EcoCash and OneMoney "express checkout": the customer gets a prompt on their phone and enters their PIN. It is live: `MOCK_MODE=false`, and 17 paid EcoCash transactions totalling USD 26.00 between 2026-09-11 and 2026-11-28.
- Africom SuperApp shop checkout takes **no money**. The backend route `/api/payments/africom/superapp-pay` always answers "paid", and `POST /api/orders` stores whatever `paymentStatus` and `total` the app sends.
- The plan: copy FirstStreetWiFi's proven Paynow contract into the SuperApp backend. Fix the two weaknesses it has (an unverified callback and a weak reference). Make the backend the only thing that can mark an order paid.
- Credentials: FirstStreetWiFi's Paynow integration is a different one from the SuperApp integration whose key was in the app. I compared hashes only; no values were displayed or copied. SuperApp must use its own integration, with a newly rotated key.

## 2. FirstStreetWiFi payment architecture (source, read only)

Stack: Node (ES modules), Express 4, SQLite (better-sqlite3), EJS pages. It runs under PM2 as `africom-hotspot`, with public base URL `https://publicityhotspot.ai.co.zw`. There are no automated tests in the repo.

| Part | File | What it does |
|---|---|---|
| Provider wrapper | `src/services/paynow.js` | Builds a `Paynow(id, key, resultUrl, returnUrl)` object. `initMobilePayment` calls `createPayment(reference, authEmail)`, `payment.add(item, amount)`, then `sendMobile(payment, phone, method)`. `pollPayment` calls `pollTransaction(pollUrl)` and treats `status` (lowercased) `=== 'paid'` as paid. It catches SDK throws and `undefined` responses. |
| Initiation route | `src/routes/portal.js` `POST /buy` | Validates the package (price comes from the server, never the client) and normalises the phone number. It inserts a transaction with `status='created'`, calls Paynow, then stores `poll_url` and sets `status='sent'`, or `failed`. |
| Status route | `src/routes/pay.js` `GET /pay/status/:reference` | The browser polls this every few seconds. The server polls Paynow. `paid` leads to an atomic finalise. `cancelled` or `failed` (Paynow's words) set `failed` with a customer message. Anything else answers `pending`. |
| Callback | `src/routes/pay.js` `POST /pay/callback` | Paynow's result URL (form-encoded). **It trusts `status=paid` from the body without checking the hash.** |
| Idempotency | `claimAndCreateVoucher` | `UPDATE ... SET status='paid' WHERE id=? AND status!='paid'`, inside one SQLite transaction. Only the caller that changes the row goes on to fulfil. This fixed a real double-voucher race between the callback and a poll. |
| Rate limit | `src/lib/rateLimit.js` | Token bucket per IP on `/buy`: 5 burst, then 1 per 30 s. It was added after a 45-request bot burst on 2026-10-22. |
| Phone | `src/lib/phone.js` | Accepts `07XXXXXXXX` or `+263 7XXXXXXXX` and normalises it to `07XXXXXXXX`. |
| Config | `src/config.js`, `.env` | `PAYNOW_INTEGRATION_ID`, `PAYNOW_INTEGRATION_KEY`, `PAYNOW_AUTH_EMAIL`, `BASE_URL`, `MOCK_MODE` (default true). |
| Schema | `transactions` table | reference (unique), package_id, amount, phone, email, method, poll_url, status (`created`, `sent`, `paid`, `failed`), voucher_code, failure_reason, ERPNext sync columns, timestamps. |

### Paynow API contract (from the SDK, version 1.2.0)

- **Initiate mobile:** POST `https://www.paynow.co.zw/interface/remotetransaction`, form-encoded: `id`, `reference`, `amount`, `additionalinfo`, `returnurl`, `resulturl`, `authemail`, `phone`, `method`, `status=Message`, and `hash`.
- **Hash:** uppercase SHA-512 hex of all values (except `hash`) joined in order, followed by the integration key. The SDK builds it and checks it on every response.
- **Initiate response:** `status=Ok` with `pollurl`, `instructions`, `paynowreference`, `hash`; or `status=Error` with `error`.
- **Poll:** POST to `pollurl`. The response holds `reference`, `paynowreference`, `amount`, `status`, `pollurl`, `hash`. The SDK verifies the hash. Statuses seen in the code are `Paid`, `Cancelled`, `Failed` and pending states. The Paynow docs list more (`Created`, `Sent`, `Awaiting Delivery`, `Delivered`, `Disputed`, `Refunded`); **to confirm against the Paynow docs during implementation**.
- **Result callback:** Paynow POSTs the same fields as a poll response to `resulturl`. The SDK's `parseStatusUpdate(body)` verifies the hash, but FirstStreetWiFi doesn't call it.
- **Methods:** `ecocash` and `onemoney` are proven in production. Card payments need Paynow's web redirect flow (`paynow.send`, which returns a `redirectUrl`). **FirstStreetWiFi never uses that flow, so it is not proven.**
- **Currency:** a Paynow integration settles in its own currency. FirstStreetWiFi prices are USD. There is no currency parameter in the mobile call.
- **Test mode:** while an integration is in test mode, `authemail` must be the merchant's login email. Paynow provides test phone numbers that simulate success, delay, cancel and insufficient funds. **To confirm against the Paynow docs; I'm not quoting them from memory.**
- **Retries:** none in FirstStreetWiFi. There are 31 transactions still in `sent`; these were abandoned prompts that were never polled again.

### Problems in FirstStreetWiFi (reported only; not changed, as instructed)

1. **Forgeable callback.** Anyone can POST `reference=<ref>&status=Paid` to `/pay/callback` and get a voucher, because the hash is never checked. References are `FSW-<ms timestamp>-<0..999>`, so they are easy to guess. Fix: call `paynow.parseStatusUpdate()`, or re-poll before finalising.
2. `.env` line 21 has a value that the shell cannot source. dotenv reads it fine.

## 3. Africom SuperApp current payment architecture (target)

- **Backend:** Express 5 and Mongoose (MongoDB), all routes in `backend/index.js`, hosted on Render at `https://superapp-diht.onrender.com`. Auth: an app session JWT, resolved by `resolveUser`, which sets `req.userId` (the SIP username). KYC gate `requireKycAccess`. `express-rate-limit` limiters in `middleware/rate_limits.js`. 335 Jest tests using mongodb-memory-server.
- **Shop checkout today** (`checkout_view.dart`): payment sheet → `AfricomPaymentService.pay()` → placeholder route answers `paid` → `POST /api/orders` with `paymentStatus:'paid'` and a `total` computed by the app.
  - `Order` has `payment_status` as a free string. Total, discount and items are copied from the app's request.
  - The cart lives on the server (`Cart`: productId, quantity), and product prices live on the server. So the server can compute the real total.
  - `POST /api/vouchers/validate` increments `usedCount` when a voucher is applied, not when it is paid for. So an abandoned checkout uses up a voucher.
- **"SuperApp Pay":** only the placeholder route and the `AfricomPaymentService` class. There is no other module.
- **Utility bills** (`utility_bills_service.dart`): an in-app mock. "All valid requests succeed", with nothing sent to any server and no ZESA, DSTV or council provider.
- **Bill pay screen** (`payment_details_view.dart`): nothing in the app opens it.
- **Payment methods screen:** a saved-methods list kept only on the device. It isn't connected to anything.
- **Wallet balance** (home card): comes from Afri Com's gRPC payments service (`payments_client.dart`). It's a separate system with real recharges, and **it is not touched by this work**.

## 4. Design

```
Flutter checkout ──POST /api/payments/shop/checkout──▶ backend
                                                         │ builds order from server cart + prices + voucher
                                                         │ creates Payment(created) + Order(pending)
                                                         ▼
                                              Paynow remotetransaction (EcoCash / OneMoney prompt)
                                                         │ pollurl kept on server only
Flutter "check your phone" ──GET /api/payments/:ref──▶ backend ──poll──▶ Paynow
Paynow ──POST /api/payments/paynow/result (hash checked)──▶ backend ──re-poll──▶ Paynow
                                                         │ atomic claim: status != paid → paid
                                                         ▼
                                          Order payment_status=paid, cart cleared, voucher counted
```

### 4.1 Backend

New files: `backend/payments/paynow.client.js` (the SDK wrapper, ported from FirstStreetWiFi), `backend/payments/payment.service.js` (initiate, refresh, settle, expire), `backend/models/payment.model.js`, `backend/routes/payments.routes.js`, and `backend/docs/payments.md`.

**`Payment` model:** `reference` (unique, `SA-` + 16 random hex characters), `user_id`, `purpose` (`shop_order` for now), `order_id`, `amount` (from the server), `currency` (`USD`), `method`, `phone`, `poll_url` (never returned to the app), `paynow_reference`, `status` (`created`, `sent`, `paid`, `failed`, `cancelled`, `expired`), `failure_reason`, `paid_at`, `expires_at`, and `events[]` (source `init`, `poll`, `callback` or `expiry`; Paynow status; hash valid; time). Indexes: `reference` unique; `user_id` + `createdAt`; `status` + `expires_at`.

**Routes:**

| Route | Who can call it | What it does |
|---|---|---|
| `POST /api/payments/shop/checkout` `{method, phone, shippingAddress?, discountCode?}` | Signed-in app user with a token (not legacy mode), KYC access, a per-user and per-IP limit | Validates `method` (ecocash, onemoney) and the phone. Rejects the request if this user already has an unfinished shop payment (returns that one instead). Prices the server cart and re-checks the voucher without counting it. Creates an `Order` (`status:'pending'`, `payment_status:'pending'`) and a `Payment`, then calls Paynow. Returns `{reference, status, instructions, amount, currency, expiresAt}`. |
| `GET /api/payments/:reference` | The owner only (404 for anyone else) | If the payment isn't finished, the server polls Paynow and updates it. Returns `{reference, status, message, orderId, amount}`. |
| `GET /api/payments` | Owner | Payment history, newest first, without the poll URL or phone number. |
| `POST /api/payments/paynow/result` | Paynow (no auth; form-encoded; IP rate limit) | `parseStatusUpdate` checks the hash, and the request is dropped if it fails. **The body's status is never trusted:** the server re-polls the poll URL it stored. It always answers 200 and records the event. |

**Settling a payment is idempotent and replay-safe:**
- `Payment.findOneAndUpdate({reference, status: {$ne:'paid'}}, {status:'paid', ...})`. Only the call that wins the update fulfils the order: it marks the order `paid`/`confirmed`, clears the cart and counts the voucher use.
- A replayed or duplicate callback, or a repeat poll, finds the payment already `paid` and does nothing.
- The amount in Paynow's poll response must equal the stored amount. If it doesn't, the payment goes to `failed` with reason `amount_mismatch`, and that is logged.

**Expiry:** a `sent` payment older than `PAYMENT_EXPIRY_MINUTES` (default 15) is polled one last time and then marked `expired`. Its order becomes `cancelled`. This runs when a status is read, and in a small interval job in the same style as the KYC reminder job.

**Old paths:**
- `/api/payments/africom/superapp-pay` answers `410` with "Please update the app to pay". Older app versions then show that message instead of creating a free order.
- `POST /api/orders` ignores any client `paymentStatus`, `transactionId` and `total`. It always stores `pending` and prices from the server. (Alternatively it could be removed; see decisions.)

**Mock mode:** `PAYNOW_MOCK=true` (default false in production, true in tests) makes the client return fake results, as FirstStreetWiFi does. Automated tests never call Paynow.

**Environment variables (names only):** `PAYNOW_INTEGRATION_ID`, `PAYNOW_INTEGRATION_KEY`, `PAYNOW_AUTH_EMAIL`, `PAYNOW_RESULT_URL` (the public HTTPS URL of `/api/payments/paynow/result`), `PAYNOW_RETURN_URL`, `PAYNOW_MOCK`, `PAYMENT_EXPIRY_MINUTES`. The `AFRICOM_INTEGRATION_*` names I added to `.env.example` earlier today are replaced by these.

**Logging:** reference, status and Paynow status only. Never the key, the hash or the full phone number (last 3 digits only).

### 4.2 Flutter

- Rewrite `AfricomPaymentService` as `ShopPaymentService`, with `startCheckout()`, `getStatus(ref)` and `history()`. It uses the existing `AuthedHttpClient` and holds no credentials.
- Payment sheet: EcoCash and OneMoney are enabled, and the screen asks for the paying phone number. Cards are shown as "not available yet" until the redirect flow is built (decision 4).
- New "Check your phone" screen, following the existing MVVM pattern: it shows the instructions, polls the backend every 4 s (with a "Check again" button), and offers a cancel option that stops waiting. It ends on Paid (the existing success dialog), Failed or Cancelled with Paynow's reason, or Expired with "Try again".
- The pending reference is saved to `SharedPreferences`. If the app restarts or the network drops, the next launch of checkout or order history resumes the status check instead of letting the user pay twice.
- Order history shows `payment_status` from the server.
- `placeOrder(paymentStatus: 'paid')` is removed from the app.

### 4.3 Out of scope (and why)

- **Utility bills:** Paynow only collects money. It cannot top up ZESA or pay DSTV. Taking money there without a fulfilment provider would charge people for nothing. This needs a fulfilment provider (decision 5).
- **Wallet funding:** the wallet belongs to Afri Com's gRPC system. Paying into it needs Afri Com's agreement and API.
- **Card payments:** a later stage, after the redirect flow is checked with Paynow.
- **Stock decrement and refunds:** not in place today. Refunds go through the Paynow merchant dashboard.

## 5. Stages (each one a separate branch, tested, reviewed and merged on your say-so)

1. **Backend core:** Payment model, Paynow client, service, the four routes, expiry, and closing the old paths. Jest tests: success, failed initiation, invalid method or phone, unauthorised, another user's reference, a forged callback hash, a duplicate callback, a replayed callback after paid, an amount mismatch, a Paynow timeout or exception, expiry, double checkout, and voucher counted only when paid.
2. **Flutter:** service, sheet, "Check your phone" screen, resume after restart, and order history. Widget and unit tests with a mock HTTP client.
3. **Sandbox check (needs you):** Render env vars set with the integration in **test mode**; one run of each Paynow test number; then switch to live.

Rollback: redeploy the previous Render build. Payments and orders keep their records, and a `sent` payment can still be settled later by a poll or the callback.

## 6. Decisions needed from the owner

1. **Which Paynow integration** should SuperApp use? I recommend the SuperApp one whose key leaked, after you rotate the key in the Paynow dashboard. Is it in test or live mode? Who is the merchant (the legal entity)?
2. **Payment window:** 15 minutes before a payment expires?
3. **`POST /api/orders`:** make it server-priced and pending-only (recommended, so other callers keep working), or remove it?
4. **Cards:** leave them out of stage 1 (recommended)?
5. **Utility bills:** hide the screen, or label it "coming soon", until there's a fulfilment provider?
6. **SDK version:** the proven `paynow@1.2.0`, or the current `2.2.2` (stage 1 would check that it behaves the same)? I recommend 1.2.0, unless `npm audit` flags it.
7. **Fixing FirstStreetWiFi's forgeable callback:** do you want that fixed (a separate task, since you said not to modify it)?

## 7. Owner decisions (2026-11-30)

1. Use **FirstStreetWiFi's Paynow integration** (shared). The owner sets the values in Render; they are not copied from the server.
2. Payment window: **15 minutes**.
3. `POST /api/orders`: **server-priced and pending only**.
4. Cards: **build a convenient flow**. It uses Paynow's web page in an in-app browser tab, and the app checks the status by itself.
5. Utility bills: **mark as "coming soon"**.
6. SDK: as recommended, **with one change**. 1.2.0 depends on the deprecated `request` library (2 critical and 6 moderate `npm audit` findings), so 2.2.2 is used. Its build and hash code is identical to 1.2.0's, and it has 0 audit findings.
7. FirstStreetWiFi's forgeable callback: **later**.

Changes made during the build:
- The order is created only once payment is confirmed, rather than as a "pending" order up front, so abandoned attempts leave no orders.
- `POST /api/validate-voucher` no longer uses the voucher up.
