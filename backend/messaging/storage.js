const crypto = require('crypto');
const fs = require('fs');
const path = require('path');

// Private folder for chat files. Never under the public /uploads route.
const root = () => path.resolve(process.env.MESSAGING_STORAGE_DIR || path.join(__dirname, '..', 'messaging_storage'));

const tmpDir = () => {
  const dir = path.join(root(), 'tmp');
  fs.mkdirSync(dir, { recursive: true, mode: 0o700 });
  return dir;
};

const newKey = () => crypto.randomBytes(16).toString('hex');

// Keys are 32 hex characters, so a key can never point outside the folder.
const pathFor = (key) => {
  if (!/^[a-f0-9]{32}$/.test(key)) throw new Error('bad storage key');
  return path.join(root(), key.slice(0, 2), key);
};

// Moves a checked upload into place and returns its key.
const store = (tmpPath) => {
  const key = newKey();
  const dest = pathFor(key);
  fs.mkdirSync(path.dirname(dest), { recursive: true, mode: 0o700 });
  fs.renameSync(tmpPath, dest);
  fs.chmodSync(dest, 0o600);
  return key;
};

// Deletes a stored file. Missing files are fine.
const remove = (key) => {
  try {
    fs.rmSync(pathFor(key), { force: true });
  } catch {
    // A bad key never points at a real file.
  }
};

// ---- signed download URLs

const URL_TTL_SECONDS = 60 * 60;

const signingKey = () => crypto.createHmac('sha256', process.env.JWT_SECRET).update('messaging-files-v1').digest();

const signature = (id, exp) => crypto.createHmac('sha256', signingKey()).update(`${id}.${exp}`).digest('base64url');

// Path (relative to the API host) that serves the file until it expires.
const signedPath = (id, now = Date.now()) => {
  const exp = Math.floor(now / 1000) + URL_TTL_SECONDS;
  return { url: `/api/messaging/files/${id}?exp=${exp}&sig=${signature(String(id), exp)}`, expiresAt: new Date(exp * 1000) };
};

const verify = (id, exp, sig, now = Date.now()) => {
  const e = Number(exp);
  if (!Number.isInteger(e) || e < Math.floor(now / 1000)) return false;
  if (typeof sig !== 'string') return false;
  const expected = Buffer.from(signature(String(id), e));
  const given = Buffer.from(sig);
  return expected.length === given.length && crypto.timingSafeEqual(expected, given);
};

module.exports = { root, tmpDir, store, remove, pathFor, signedPath, verify, URL_TTL_SECONDS };
