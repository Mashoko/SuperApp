// In-memory registry of open messaging sockets, keyed by app-user id.
//
// One process only: with several Node processes (pm2 cluster mode) a user on
// another process would not get live events. They would still get every
// message on their next sync, because the database is the source of truth.
// Running more than one process needs a shared bus (for example Redis pub/sub).

const sockets = new Map(); // userId -> Set<WebSocket>

const add = (userId, ws) => {
  const id = String(userId);
  let set = sockets.get(id);
  const first = !set || set.size === 0;
  if (!set) {
    set = new Set();
    sockets.set(id, set);
  }
  set.add(ws);
  return first;
};

// Returns true when this was the user's last open socket.
const remove = (userId, ws) => {
  const id = String(userId);
  const set = sockets.get(id);
  if (!set) return false;
  set.delete(ws);
  if (set.size === 0) {
    sockets.delete(id);
    return true;
  }
  return false;
};

const isOnline = (userId) => (sockets.get(String(userId))?.size || 0) > 0;

const send = (ws, event) => {
  if (ws.readyState === 1) ws.send(JSON.stringify(event));
};

const emitToUser = (userId, event, { except } = {}) => {
  const set = sockets.get(String(userId));
  if (!set) return;
  for (const ws of set) if (ws !== except) send(ws, event);
};

const emitToUsers = (userIds, event, opts) => {
  for (const id of new Set(userIds.map(String))) emitToUser(id, event, opts);
};

const closeAll = () => {
  for (const set of sockets.values()) for (const ws of set) ws.terminate();
  sockets.clear();
};

module.exports = { add, remove, isOnline, send, emitToUser, emitToUsers, closeAll };
