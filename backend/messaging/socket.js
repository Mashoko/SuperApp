const { WebSocketServer } = require('ws');
const AppUser = require('../models/app_user.model');
const { verifyAppToken } = require('../middleware/auth.middleware');
const hub = require('./hub');
const service = require('./service');

const PATH = '/ws/messaging';
const AUTH_TIMEOUT_MS = 10_000;
const HEARTBEAT_MS = 30_000;
const MAX_PAYLOAD = 16 * 1024;
// Per socket: at most this many events in a rolling window.
const RATE_WINDOW_MS = 10_000;
const RATE_MAX = 60;
const TYPING_TTL_MS = 6_000;

// Tells everyone who shares a chat with userId, and may see their status
// under the privacy settings, that they came online or went offline.
const broadcastPresence = async (userId) => {
  for (const { to, visible, event } of await service.presenceEventsFor(userId)) {
    if (visible) hub.emitToUser(to, event);
  }
};

const handlers = {
  async send(ws, msg) {
    // "type" is the event name here, so the message's own type is messageType.
    const { message } = await service.sendMessage(ws.userId, msg.conversationId, {
      clientId: msg.clientId,
      text: msg.text,
      replyToSeq: msg.replyToSeq,
      type: msg.messageType ?? 'text',
      attachmentId: msg.attachmentId,
    });
    // The ack lets the device match its pending message by clientId.
    hub.send(ws, { type: 'ack', clientId: message.clientId, message });
  },
  async receipt(ws, msg) {
    await service.markReceipt(ws.userId, msg.conversationId, msg.kind, msg.seq);
  },
  async typing(ws, msg) {
    const conv = await service.loadForMember(ws.userId, msg.conversationId);
    const members = conv.members.map((m) => String(m.userId)).filter((id) => id !== ws.userId);
    const others = await service.typingRecipients(ws.userId, members);
    hub.emitToUsers(others, {
      type: 'typing',
      conversationId: String(conv._id),
      userId: ws.userId,
      typing: msg.typing === true,
      // Clients hide the indicator after this long without a refresh, so a
      // dropped "stopped typing" never leaves it stuck on.
      ttlMs: TYPING_TTL_MS,
    });
  },
  async ping(ws) {
    hub.send(ws, { type: 'pong' });
  },
};

const rateOk = (ws) => {
  const now = Date.now();
  ws.events = (ws.events || []).filter((t) => now - t < RATE_WINDOW_MS);
  if (ws.events.length >= RATE_MAX) return false;
  ws.events.push(now);
  return true;
};

const onMessage = async (ws, raw) => {
  let msg;
  try {
    msg = JSON.parse(raw.toString());
  } catch {
    return hub.send(ws, { type: 'error', code: 'BAD_JSON', message: 'Invalid JSON.' });
  }
  if (!msg || typeof msg !== 'object' || typeof msg.type !== 'string') {
    return hub.send(ws, { type: 'error', code: 'BAD_INPUT', message: 'Missing type.' });
  }
  const ref = typeof msg.ref === 'string' ? msg.ref.slice(0, 64) : undefined;

  // The token goes in the first frame, not the URL, so it never lands in proxy logs.
  if (!ws.userId) {
    if (msg.type !== 'auth') return ws.close(4401, 'Authenticate first');
    const user = verifyAppToken(msg.token);
    if (!user) return ws.close(4401, 'Invalid token');
    ws.userId = user.id;
    clearTimeout(ws.authTimer);
    const first = hub.add(user.id, ws);
    hub.send(ws, { type: 'ready', userId: user.id });
    if (first) broadcastPresence(user.id).catch(() => {});
    return;
  }

  if (!rateOk(ws)) {
    return hub.send(ws, { type: 'error', ref, code: 'RATE_LIMITED', message: 'Slow down.' });
  }
  const handler = Object.prototype.hasOwnProperty.call(handlers, msg.type) ? handlers[msg.type] : null;
  if (!handler) return hub.send(ws, { type: 'error', ref, code: 'UNKNOWN_TYPE', message: 'Unknown type.' });
  try {
    await handler(ws, msg);
  } catch (err) {
    if (err instanceof service.MessagingError) {
      return hub.send(ws, { type: 'error', ref, clientId: msg.clientId, code: err.code, message: err.message });
    }
    console.error('Messaging socket error:', err.name, err.code);
    hub.send(ws, { type: 'error', ref, clientId: msg.clientId, code: 'SERVER', message: 'Internal server error' });
  }
};

const onClose = async (ws) => {
  clearTimeout(ws.authTimer);
  if (!ws.userId) return;
  const last = hub.remove(ws.userId, ws);
  if (!last) return;
  const lastSeenAt = new Date();
  try {
    await AppUser.updateOne({ _id: ws.userId }, { $set: { lastSeenAt } });
    await broadcastPresence(ws.userId);
  } catch {
    // Presence is best effort; the next connect corrects it.
  }
};

// Attaches the messaging WebSocket endpoint to an http.Server. Returns the
// WebSocketServer so callers (tests) can close it.
const attachMessagingSocket = (server) => {
  const wss = new WebSocketServer({ noServer: true, maxPayload: MAX_PAYLOAD });

  server.on('upgrade', (req, socket, head) => {
    const url = (req.url || '').split('?')[0];
    if (url !== PATH) return socket.destroy();
    wss.handleUpgrade(req, socket, head, (ws) => wss.emit('connection', ws, req));
  });

  wss.on('connection', (ws) => {
    ws.isAlive = true;
    ws.on('pong', () => {
      ws.isAlive = true;
    });
    ws.authTimer = setTimeout(() => ws.close(4401, 'Authenticate first'), AUTH_TIMEOUT_MS);
    ws.on('message', (raw) => onMessage(ws, raw));
    ws.on('close', () => onClose(ws));
    ws.on('error', () => {});
  });

  // Drops sockets that stopped answering pings (phone lost signal, app killed).
  const heartbeat = setInterval(() => {
    for (const ws of wss.clients) {
      if (!ws.isAlive) {
        ws.terminate();
        continue;
      }
      ws.isAlive = false;
      ws.ping();
    }
  }, HEARTBEAT_MS);
  heartbeat.unref();
  wss.on('close', () => clearInterval(heartbeat));
  return wss;
};

module.exports = { attachMessagingSocket, PATH };
