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

// Chat files and stories are signed with different keys, so a link to one can
// never open the other.
const FILES = 'messaging-files-v1';
const STORIES = 'messaging-stories-v1';

const signingKey = (scope) => crypto.createHmac('sha256', process.env.JWT_SECRET).update(scope).digest();

const signature = (id, exp, scope) => crypto.createHmac('sha256', signingKey(scope)).update(`${id}.${exp}`).digest('base64url');

// Path (relative to the API host) that serves the file until it expires.
const signed = (route, scope) => (id, now = Date.now()) => {
  const exp = Math.floor(now / 1000) + URL_TTL_SECONDS;
  return { url: `/api/messaging/${route}/${id}?exp=${exp}&sig=${signature(String(id), exp, scope)}`, expiresAt: new Date(exp * 1000) };
};
const signedPath = signed('files', FILES);
const signedStoryPath = signed('story-files', STORIES);

const verify = (id, exp, sig, now = Date.now(), scope = FILES) => {
  const e = Number(exp);
  if (!Number.isInteger(e) || e < Math.floor(now / 1000)) return false;
  if (typeof sig !== 'string') return false;
  const expected = Buffer.from(signature(String(id), e, scope));
  const given = Buffer.from(sig);
  return expected.length === given.length && crypto.timingSafeEqual(expected, given);
};

const verifyStory = (id, exp, sig, now = Date.now()) => verify(id, exp, sig, now, STORIES);

module.exports = { root, tmpDir, store, remove, pathFor, signedPath, verify, signedStoryPath, verifyStory, URL_TTL_SECONDS };
