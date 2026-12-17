const AppUser = require('../models/app_user.model');
const Conversation = require('./models/conversation.model');

// Messages privacy: who sees your online status and last seen, whether read
// receipts are shared, who can add you to groups, and who you have blocked.
//
// "People I chat with" means people you have sent a message to in a
// one-to-one chat. The server never sees phone contacts.
//
// Every rule here is mutual, so the answer is the same from either side:
// if you hide your last seen you cannot see other people's, and read
// receipts show only when both people share them.

const DEFAULTS = Object.freeze({ lastSeen: 'everyone', readReceipts: true, groupAdd: 'everyone' });
const LAST_SEEN = ['everyone', 'chats', 'nobody'];
const GROUP_ADD = ['everyone', 'chats'];
const MAX_BLOCKED = 1000;

// What to load for a user when deciding what others may see of them.
const USER_FIELDS = { sipUsername: 1, displayName: 1, lastSeenAt: 1, messagingPrivacy: 1, messagingBlocked: 1 };

const settingsOf = (u) => {
  const p = u?.messagingPrivacy || {};
  return {
    lastSeen: LAST_SEEN.includes(p.lastSeen) ? p.lastSeen : DEFAULTS.lastSeen,
    readReceipts: typeof p.readReceipts === 'boolean' ? p.readReceipts : DEFAULTS.readReceipts,
    groupAdd: GROUP_ADD.includes(p.groupAdd) ? p.groupAdd : DEFAULTS.groupAdd,
  };
};

const hasBlocked = (u, otherId) => (u?.messagingBlocked || []).some((id) => String(id) === String(otherId));

// For each person userId has a one-to-one chat with: whether userId has sent
// them a message (mine) and whether they have sent userId one (theirs).
const directTies = async (userId) => {
  const convs = await Conversation.find({ type: 'direct', 'members.userId': userId }, { members: 1 }).lean();
  const ties = new Map();
  for (const c of convs) {
    const me = c.members.find((m) => String(m.userId) === String(userId));
    const other = c.members.find((m) => String(m.userId) !== String(userId));
    if (other) ties.set(String(other.userId), { mine: !!me?.sent, theirs: !!other.sent });
  }
  return ties;
};

const shares = (mode, sent) => mode === 'everyone' || (mode === 'chats' && sent);

// What viewerId and each user in usersById may see of each other. usersById
// holds lean AppUser documents loaded with USER_FIELDS.
const viewFor = async (viewerId, usersById) => {
  const vid = String(viewerId);
  let viewer = usersById.get(vid);
  if (!viewer) viewer = await AppUser.findById(vid, USER_FIELDS).lean();
  const mine = settingsOf(viewer);
  // Ties are only needed where someone chose "People I chat with": load them
  // once, up front, so the checks below stay synchronous.
  const needsTies =
    mine.lastSeen === 'chats' || [...usersById.values()].some((u) => settingsOf(u).lastSeen === 'chats');
  const ties = needsTies ? await directTies(vid) : null;

  const blocked = (uid) => hasBlocked(viewer, uid) || hasBlocked(usersById.get(String(uid)), vid);
  return {
    blockedByMe: (uid) => hasBlocked(viewer, uid),
    blocked,
    // Online status and last seen.
    presence(uid) {
      const id = String(uid);
      if (id === vid) return true;
      const u = usersById.get(id);
      if (!u || blocked(id)) return false;
      const t = (ties && ties.get(id)) || { mine: false, theirs: false };
      return shares(settingsOf(u).lastSeen, t.theirs) && shares(mine.lastSeen, t.mine);
    },
    // Blue ticks in one-to-one chats. Groups always show them.
    reads(uid) {
      const id = String(uid);
      if (id === vid) return true;
      const u = usersById.get(id);
      return !!u && !blocked(id) && mine.readReceipts && settingsOf(u).readReceipts;
    },
  };
};

const loadUsers = async (ids) => {
  const users = await AppUser.find({ _id: { $in: [...new Set(ids.map(String))] } }, USER_FIELDS).lean();
  return new Map(users.map((u) => [String(u._id), u]));
};

module.exports = {
  DEFAULTS,
  LAST_SEEN,
  GROUP_ADD,
  MAX_BLOCKED,
  USER_FIELDS,
  settingsOf,
  hasBlocked,
  directTies,
  shares,
  viewFor,
  loadUsers,
};
