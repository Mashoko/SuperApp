# Shop payments (Paynow)

Shop checkout takes payment through Paynow. It uses the same Paynow integration and the same contract as FirstStreetWiFi (Africom Hotspot), which has taken live EcoCash payments since September 2026. The app never talks to Paynow and never holds Paynow credentials. Only the backend can mark an order paid, and only after Paynow itself confirms it.

Design and discovery notes: `docs/superpowers/specs/2026-11-30-shop-payments-paynow-design.md`.

## How a payment works

1. The app calls `POST /api/payments/shop/checkout` with the payment method, plus the payer's phone number for EcoCash and OneMoney.
2. The backend prices the user's **server** cart. Anything the app sends about prices, totals or payment status is ignored.
3. The backend saves a `Payment` (status `created`) and calls Paynow:
   - **EcoCash and OneMoney:** a prompt appears on the payer's phone, and they enter their PIN.
   - **Card:** Paynow's own payment page. The app opens it in an in-app browser tab. The payer can use Visa, Mastercard, ZimSwitch or anything else enabled on the Paynow account.
4. The payment becomes `sent`. Paynow's poll URL is stored on the server and never sent to the app.
5. The backend learns the result in three ways, and all of them end in the same idempotent step:
   - The app calls `GET /api/payments/:reference` every few seconds, and the server polls Paynow.
   - Paynow posts to `POST /api/payments/paynow/result`. The hash is checked, and then the server **re-polls** Paynow. The callback body's status is never trusted.
   - A background job gives overdue payments one last poll and then expires them.
6. When Paynow says `paid` **and** the amount matches what was charged, the step that wins the atomic `status → paid` update creates the order (`confirmed`, `paid`), removes the ordered products from the cart and counts the voucher use. No order exists before this point.

Statuses: `created`, `sent`, `paid`, `failed`, `cancelled`, `expired`.
- A "paid" that arrives late (after `expired`, `failed` or `cancelled`) is still honoured, because the money was taken.
- An amount mismatch is never settled. The payment becomes `failed` with reason `amount_mismatch`, and the customer is told to contact support with the reference.

## API

All routes except the two Paynow ones need an app session token (`Authorization: Bearer ...`). Legacy client-supplied user ids are refused. All of them sit behind the KYC restriction, like the cart.

| Route | Body / response |
|---|---|
| `POST /api/payments/shop/checkout` | Body `{ method: 'ecocash' \| 'onemoney' \| 'card', phone?, shippingAddress?, discountCode? }`. `201 { payment }`; `400 { message }` (bad method or phone, empty cart, unavailable item, bad voucher, nothing to pay); `409 { message, payment }` when a payment is already in progress (the app should resume it); `502 { message, payment }` when Paynow refused or could not be reached (no charge made); `503` when Paynow is not configured. 10 per user per 15 minutes. |
| `GET /api/payments/:reference` | `200 { payment }` after bringing it up to date with Paynow. `404` for an unknown reference or another user's payment. |
| `GET /api/payments` | `200 { payments: [...] }`, the caller's last 50, newest first. |
| `POST /api/payments/paynow/result` | For Paynow only. Form-encoded. `400` if the hash is wrong; otherwise `200`. |
| `GET /api/payments/paynow/return` | A plain page that tells a card payer to close it and go back to the app. |

`payment` = `{ reference, status, method, amount, currency, instructions?, redirectUrl?, orderId?, message, expiresAt, paidAt?, createdAt }`. `message` is customer-ready text. The phone number, poll URL and event history are never returned.

Changed routes:
- `POST /api/payments/africom/superapp-pay` (the old placeholder that answered "paid" without taking money) now returns `410` with "Please update the Africom app to pay for your order."
- `POST /api/orders` now creates an **unpaid, pending** order priced from the server cart, and leaves the cart alone. Client items, totals and payment fields are ignored.
- `POST /api/validate-voucher` no longer uses up the voucher. Its use is counted when the order is paid.

## The app (Flutter)

- `lib/services/payment_service.dart`: `ShopPaymentService` calls the routes above, and `PendingPaymentStore` remembers an open payment's reference on the device.
- `lib/features/shopping/presentation/viewmodels/shop_payment_viewmodel.dart`: starts a payment, checks its status every 4 s while it is open, and resumes it after a restart. If the server can't be reached, it keeps waiting instead of guessing.
- `lib/shared/widgets/payment_method_sheet.dart`: the choice of EcoCash, OneMoney or card, plus the paying number. The number is pre-filled from the user's SIP number and checked with the same rule as the backend.
- `lib/features/shopping/presentation/views/payment_status_view.dart`: the waiting screen and the final result. For card payments it opens the Paynow page in an in-app browser tab, so card details are typed only into Paynow's page. It also checks again as soon as the user comes back to the app.
- Checkout opens any payment that is still in progress instead of starting a second one. After a payment succeeds, it reloads the cart and orders from the server.
- Utility Bills shows "Coming soon", and the unused bill-pay screen charges nothing.

## Environment variables

Set these only in the Render environment tab. Never in the app, the repo or chat.

| Variable | Default | Meaning |
|---|---|---|
| `PAYNOW_INTEGRATION_ID` | none | Paynow integration id. The owner chose FirstStreetWiFi's integration (decision of 2026-11-30). Copy it from the Paynow merchant dashboard, not from the FirstStreetWiFi server. |
| `PAYNOW_INTEGRATION_KEY` | none | Paynow integration key for the same integration. |
| `PAYNOW_AUTH_EMAIL` | none | Email of a login on the Paynow merchant account. Paynow requires it for EcoCash and OneMoney; in test mode it must be the merchant login email. |
| `PAYNOW_RESULT_URL` | none | `https://superapp-diht.onrender.com/api/payments/paynow/result` (or the custom domain). Must be public HTTPS. |
| `PAYNOW_RETURN_URL` | none | `https://superapp-diht.onrender.com/api/payments/paynow/return`. The backend adds `?ref=<reference>`. |
| `PAYNOW_MOCK` | off | Set to exactly `true` to fake Paynow: no prompts, and every payment succeeds on the first check. **Local development only.** |
| `PAYMENT_EXPIRY_MINUTES` | `15` | How long a payment stays open. |
| `PAYMENT_JOB_ENABLED` | enabled | Set to exactly `false` to stop this instance running the payment job. |
| `PAYMENT_JOB_INTERVAL_MS` | `60000` | Milliseconds between job runs (minimum 10000). |

If `PAYNOW_INTEGRATION_ID`, `PAYNOW_INTEGRATION_KEY`, `PAYNOW_AUTH_EMAIL`, `PAYNOW_RESULT_URL` or `PAYNOW_RETURN_URL` is missing (and mock mode is off), checkout returns 503, the job does not start, and the rest of the app works normally.

### Sharing the integration with FirstStreetWiFi

- Every Paynow request carries its own result and return URLs, so SuperApp's updates come to SuperApp and FirstStreetWiFi's go to FirstStreetWiFi.
- References cannot collide: SuperApp uses `SA-` plus 16 random hex characters, and FirstStreetWiFi uses `FSW-...`. A FirstStreetWiFi callback that reaches SuperApp is acknowledged and ignored.
- Both sites' money settles to the same Paynow merchant account and shows up together in the Paynow dashboard. Tell them apart by the `SA-` and `FSW-` prefix. FirstStreetWiFi's ERPNext sync covers only its own transactions.
- Rotating the key in Paynow breaks both sites until both are updated.

## Going live (stage 3 checklist)

1. **Test mode.** In the Paynow dashboard, put the integration in test mode, or create a separate test integration. A test integration avoids switching FirstStreetWiFi into test mode as well; this is recommended if the dashboard allows it.
2. Set the variables above in Render and redeploy.
3. Use Paynow's documented test numbers (from the Paynow developer docs) to check success, cancellation and insufficient funds in the app. Then run one card payment through the Paynow page.
4. Switch to the live integration, then make one small real payment and refund it from the Paynow dashboard.

## Security notes

- Paynow replies and callbacks are checked with the SHA-512 hash the SDK computes (`paynow` 2.2.2; the same hash code as the 1.2.0 SDK running on FirstStreetWiFi). Poll and page URLs must be on `paynow.co.zw`.
- HTTP calls to Paynow time out after 20 s.
- Logs contain only references and error codes: never phone numbers, URLs, hashes or keys.
- Only one open payment per user, enforced by a partial unique index. A second checkout returns `409` with the open one.
- Replay: a replayed signed callback only triggers a re-poll of our own stored URL, and settling is a single atomic update, so it can neither fake a payment nor create a second order.

## Not covered

- Refunds: done in the Paynow dashboard. The app does not show them.
- Stock is not decremented. It wasn't before either.
- Utility bills, wallet top-ups and bill-pay screens do not use this. Paynow only collects money; it cannot pay ZESA or DSTV.
