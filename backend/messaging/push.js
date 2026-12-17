// Wakes phones when their user has a new message and no open Messages socket.
//
// The push carries no message content: only which chat and up to which seq.
// The phone fetches the message from this server and builds the notification
// itself, so Google's servers never see what people write.
//
// Sending uses Firebase Cloud Messaging's HTTP v1 API, authorised with a
// service-account key read from FCM_SERVICE_ACCOUNT_FILE. Without that file,
// pushes are off and everything else works as before.

const fs = require('fs');
const jwt = require('jsonwebtoken');
const hub = require('./hub');
const Device = require('./models/device.model');

const SCOPE = 'https://www.googleapis.com/auth/firebase.messaging';
const TOKEN_URL = 'https://oauth2.googleapis.com/token';
const MAX_DEVICES = 10;
const MAX_TOKEN = 4096;
const PLATFORMS = ['android', 'ios'];

class PushError extends Error {
  constructor(status, message) {
    super(message);
    this.status = status;
    this.code = 'BAD_INPUT';
  }
}

// ---- sender

// Returns { send(token, data, { collapseKey }) } resolving to 'sent',
// 'unregistered' (the app was uninstalled or the token is no longer valid)
// or 'failed'. Never throws.
const createFcmSender = ({ serviceAccount, fetchImpl = fetch, now = Date.now }) => {
  const { client_email: email, private_key: key, project_id: project } = serviceAccount;
  const tokenUrl = serviceAccount.token_uri || TOKEN_URL;
  const sendUrl = `https://fcm.googleapis.com/v1/projects/${encodeURIComponent(project)}/messages:send`;
  let cached = null; // { token, expiresAt }

  const accessToken = async () => {
    if (cached && cached.expiresAt - 60_000 > now()) return cached.token;
    const iat = Math.floor(now() / 1000);
    const assertion = jwt.sign({ iss: email, scope: SCOPE, aud: tokenUrl, iat, exp: iat + 3600 }, key, {
      algorithm: 'RS256',
    });
    const res = await fetchImpl(tokenUrl, {
      method: 'POST',
      headers: { 'content-type': 'application/x-www-form-urlencoded' },
      body: new URLSearchParams({ grant_type: 'urn:ietf:params:oauth:grant-type:jwt-bearer', assertion }).toString(),
    });
    if (!res.ok) throw new Error(`token request failed (${res.status})`);
    const body = await res.json();
    cached = { token: body.access_token, expiresAt: now() + (Number(body.expires_in) || 3600) * 1000 };
    return cached.token;
  };

  const post = async (message) =>
    fetchImpl(sendUrl, {
      method: 'POST',
      headers: { authorization: `Bearer ${await accessToken()}`, 'content-type': 'application/json' },
      body: JSON.stringify({ message }),
    });

  const send = async (token, data, { collapseKey } = {}) => {
    const message = {
      token,
      data,
      android: { priority: 'HIGH', ttl: '86400s', ...(collapseKey ? { collapse_key: collapseKey } : {}) },
    };
    try {
      let res = await post(message);
      if (res.status === 401) {
        cached = null; // the access token was revoked or expired early
        res = await post(message);
      }
      if (res.ok) return 'sent';
      const body = await res.json().catch(() => ({}));
      const err = body.error || {};
      const codes = (err.details || []).map((d) => d.errorCode);
      // Only token problems drop the device. A mistake in the message itself
      // would otherwise unregister every phone.
      if (res.status === 404 || codes.includes('UNREGISTERED')) return 'unregistered';
      if (res.status === 400 && /registration token/i.test(err.message || '')) return 'unregistered';
      console.error('Push failed:', res.status, err.status || '');
      return 'failed';
    } catch (e) {
      console.error('Push failed:', e.message);
      return 'failed';
    }
  };

  return { send };
};

// Reads the key file named by FCM_SERVICE_ACCOUNT_FILE. Returns null (pushes
// off) when unset or unreadable; never logs the key.
const senderFromEnv = (env = process.env) => {
  const file = env.FCM_SERVICE_ACCOUNT_FILE;
  if (!file) return null;
  try {
    const sa = JSON.parse(fs.readFileSync(file, 'utf8'));
    if (sa.type !== 'service_account' || !sa.client_email || !sa.private_key || !sa.project_id) {
      console.error('Push off: FCM_SERVICE_ACCOUNT_FILE is not a service-account key.');
      return null;
    }
    return createFcmSender({ serviceAccount: sa });
  } catch (e) {
    console.error('Push off: cannot read FCM_SERVICE_ACCOUNT_FILE:', e.code || e.name);
    return null;
  }
};

// ---- configuration

let sender = null;
let throttleMs = 10_000;
// `${userId}:${conversationId}` -> { timer, pending: seq | null }
const recent = new Map();

const configure = (opts = {}) => {
  if ('sender' in opts) sender = opts.sender;
  if (opts.throttleMs !== undefined) throttleMs = opts.throttleMs;
};

const init = () => {
  sender = senderFromEnv();
  if (sender) console.log('Push on');
  return Boolean(sender);
};

const enabled = () => Boolean(sender);

// Forgets throttles and pending pushes (tests, shutdown).
const reset = () => {
  for (const entry of recent.values()) if (entry.timer) clearTimeout(entry.timer);
  recent.clear();
};

// ---- devices

const registerDevice = async (userId, { token, platform } = {}) => {
  if (typeof token !== 'string' || !token.trim() || token.length > MAX_TOKEN) {
    throw new PushError(400, 'A device token is required.');
  }
  if (!PLATFORMS.includes(platform)) throw new PushError(400, 'platform must be android or ios.');
  // A token moves with the phone: if someone else signed in there before, the
  // phone now belongs to this user.
  await Device.updateOne(
    { token },
    { $set: { userId, platform, lastUsedAt: new Date() } },
    { upsert: true }
  );
  const extra = await Device.find({ userId }).sort({ lastUsedAt: -1 }).skip(MAX_DEVICES).select('_id');
  if (extra.length) await Device.deleteMany({ _id: { $in: extra.map((d) => d._id) } });
};

const unregisterDevice = async (userId, { token } = {}) => {
  if (typeof token !== 'string' || !token) throw new PushError(400, 'A device token is required.');
  await Device.deleteOne({ userId, token });
};

// ---- sending

const deliver = async (userId, conversationId, seq) => {
  if (!sender || hub.isOnline(userId)) return;
  const devices = await Device.find({ userId }).select('token').lean();
  const data = { type: 'message', conversationId: String(conversationId), seq: String(seq) };
  await Promise.all(
    devices.map(async (d) => {
      const result = await sender.send(d.token, data, { collapseKey: String(conversationId) });
      if (result === 'unregistered') await Device.deleteOne({ _id: d._id, token: d.token });
    })
  );
};

// At most one push per person and chat per throttle window. Messages inside
// the window are folded into one more push when it ends, so the phone always
// hears about the newest one.
const schedule = (userId, conversationId, seq) => {
  const key = `${userId}:${conversationId}`;
  const entry = recent.get(key);
  if (entry) {
    entry.pending = Math.max(entry.pending || 0, seq);
    return;
  }
  const fresh = { timer: null, pending: null };
  recent.set(key, fresh);
  const fire = (s) => {
    deliver(userId, conversationId, s).catch((e) => console.error('Push failed:', e.message));
    fresh.timer = setTimeout(() => {
      const next = fresh.pending;
      fresh.pending = null;
      if (next) fire(next);
      else recent.delete(key);
    }, throttleMs);
    fresh.timer.unref?.();
  };
  fire(seq);
};

// Called after a message is stored and sent to open sockets (never for a
// message hidden by a block: that path returns before). Skips the sender,
// muted chats and anyone with Messages open.
const notifyMessage = (conv, msg) => {
  if (!sender) return;
  const now = Date.now();
  for (const m of conv.members) {
    const id = String(m.userId);
    if (id === String(msg.senderId)) continue;
    if (m.mutedUntil && new Date(m.mutedUntil).getTime() > now) continue;
    if (hub.isOnline(id)) continue;
    schedule(id, String(conv._id), msg.seq);
  }
};

module.exports = {
  PushError,
  createFcmSender,
  senderFromEnv,
  configure,
  init,
  enabled,
  reset,
  registerDevice,
  unregisterDevice,
  notifyMessage,
};
