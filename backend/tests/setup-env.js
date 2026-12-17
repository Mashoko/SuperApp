const fs = require('fs');
const os = require('os');
const path = require('path');

process.env.JWT_SECRET = process.env.JWT_SECRET || 'test-only-jwt-secret';
// Test-only KYC key: 32 bytes of 0x42. Never use outside tests.
process.env.KYC_ENCRYPTION_KEY =
  process.env.KYC_ENCRYPTION_KEY || Buffer.alloc(32, 0x42).toString('base64');
process.env.KYC_STORAGE_DIR =
  process.env.KYC_STORAGE_DIR || fs.mkdtempSync(path.join(os.tmpdir(), 'kyc-test-'));
process.env.MESSAGING_STORAGE_DIR =
  process.env.MESSAGING_STORAGE_DIR || fs.mkdtempSync(path.join(os.tmpdir(), 'messaging-test-'));

// Never let tests reach the live Paynow integration configured in backend/.env.
// dotenv does not override variables that are already set, even to ''.
for (const name of [
  'PAYNOW_INTEGRATION_ID',
  'PAYNOW_INTEGRATION_KEY',
  'PAYNOW_AUTH_EMAIL',
  'PAYNOW_RESULT_URL',
  'PAYNOW_RETURN_URL',
  'PAYNOW_MOCK',
]) {
  process.env[name] = '';
}
