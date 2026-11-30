# Registration OTP: how it works and what can be automated

Last checked: 2026-11-30.

## Current architecture

| Step | Where | Call |
|---|---|---|
| User enters their number | App, `RegistrationViewModel.sendOtp` | — |
| App generates the SIP password (now `Random.secure()`) and keeps it with the number in local settings | `OtpAuthService.sendWhatsappOtp` | — |
| Code sent by **WhatsApp** | **Afri Com user service** (gRPC `userService.SendWhatsAppOTP`) | Afri Com composes and sends the message. The app never sees the code. |
| User enters the code | App, `OtpEntryStep` | — |
| Code checked and SIP account created in one call | **Afri Com user service** (gRPC `userService.CreateAccount`, `verificationCode`) | Success or an error message. Afri Com sends no error codes. |
| SIP line registered | App (`SipUtils.fetchSipConfig`, `RegisterUser`) | unchanged |

Our backend (Render) is **not** involved in the OTP. Code generation, randomness, expiry, single use, resend behaviour and attempt limits all happen on Afri Com's server, which we cannot see or change.

## What the app now does

- **Verifies by itself at six digits**, whether typed, pasted or autofilled. It sends one request per code: input is locked while checking, a code the server rejected isn't sent again until it changes, and rebuilds don't resend.
- **Paste and Copy Code:** the field keeps only the code, so pasting `107776`, `107 776` or a whole WhatsApp message works and verifies straight away.
- **Clear errors:** wrong code, expired code (when Afri Com's message says "expir…"), no connection (the same code can be retried with the button), and no OTP session on this device.
- **One-time-code autofill hint** on a single text field. iOS (and Android autofill services) offer codes that arrive by **SMS**. iOS 26+ can also suggest WhatsApp codes on the keyboard without any integration (per Meta's autofill page).
- **Other changes:** the masked destination number, a 60-second resend countdown, "Change number", a "Phone number verified successfully!" confirmation, and the keyboard hidden while checking.
- **Security fixes found on the way:** the SIP password used non-cryptographic randomness, and the registration and login flows logged the SIP digest hash `MD5(user:domain:password)`, which is as good as the password for SIP login. Both are fixed. No OTP or password is logged.

## Not possible without Afri Com

### Android SMS Retriever / SMS User Consent
Not applicable. Codes are sent by WhatsApp, not SMS. SMS Retriever also requires the **sender** to add our 11-character app hash to the SMS text. If Afri Com ever offers SMS (`userService.SendVerificationCode` exists, but what it sends is undocumented), the message must end with the app hash, and the app then needs the `sms_autofill`/SMS Retriever integration. Ask Afri Com first.

### WhatsApp Zero-Tap / One-Tap autofill
Meta supports this only through **authentication templates** that the **sender's** WhatsApp Business account creates. Requirements (Meta docs, checked 2026-11-30):

**Afri Com (sender) must:**
1. Send the OTP with a WhatsApp **authentication-category template** with a button of type `otp` and `otp_type` `zero_tap` (or `one_tap`).
2. In the button's `supported_apps`, list `{ "package_name": "org.duri.maswerasei", "signature_hash": "<11-char hash>" }`.
3. For zero-tap, set `zero_tap_terms_accepted: true` (the template is refused otherwise). Zero-tap templates still need copy-code and autofill buttons as fallbacks.
4. Send the code both as a body parameter and as the `url` button parameter (index 0).
5. Optionally set `code_expiration_minutes` (1–90; 10 by default for the button).

**We provide Afri Com with:**
- Package name: `org.duri.maswerasei`.
- The signature hash, computed from the **Google Play app-signing key** (Play Console → App integrity), **not** our upload key. Play re-signs the app, so a hash from `maswerasei.jks` would only match locally installed builds. Use Google's SMS Retriever hash method (`sms_retriever_hash_v9.sh --package org.duri.maswerasei --keystore …`). The result is 11 characters.

**The app then needs (Android only):**
1. Add `com.whatsapp.otp:whatsapp-otp-android-sdk:1.0.0` (mavenCentral). The older manual `PendingIntent` handshake is deprecated by Meta on **31 January 2027**, so use the SDK.
2. Before calling `SendWhatsAppOTP`, call `WhatsAppOtpHandler.sendOtpIntentToWhatsApp(context)` and keep the returned handshake id. The handshake is valid for 10 minutes.
3. Declare an exported `BroadcastReceiver` (zero-tap) and an exported `standard` Activity (one-tap), both for action `com.whatsapp.otp.OTP_RETRIEVED`. Add `<queries>` for `com.whatsapp` and `com.whatsapp.w4b`.
4. In both, call `WhatsAppOtpIncomingIntentHandler.processOtpCode(intent, handshakeId, …)` and pass the code to Flutter through a `MethodChannel`. The Flutter side only needs to put the code in the existing field, and the six-digit auto-verify does the rest.
5. Test on a real Android phone with WhatsApp, against Afri Com's live template.

If any check fails (stale handshake, wrong hash, WhatsApp missing, iPhone), WhatsApp falls back to one-tap, then to **Copy Code**, which the app already handles.

**Questions for Afri Com:**
1. Does `SendWhatsAppOTP` use the WhatsApp Business Platform (Cloud API) with an **authentication** template, or a third-party provider? Which one?
2. Can that template be switched to `zero_tap` / `one_tap` with our `supported_apps` entry?
3. How long is a code valid, how many attempts are allowed, and does a resend invalidate the previous code?
4. Can `CreateAccount` return distinct error codes for "wrong code" and "expired code"?

## Backend security checklist (Afri Com's side; cannot be verified from here)

Ask Afri Com to confirm:
- [ ] Codes come from a cryptographically secure random generator.
- [ ] Each code is bound to its phone number.
- [ ] Codes expire.
- [ ] A code works once.
- [ ] A resend replaces the earlier code.
- [ ] Attempts are rate-limited per number and per IP.
- [ ] Verification is atomic.
- [ ] Codes are not logged.

The app does not weaken any of these: the server decides, and nothing is accepted locally.
