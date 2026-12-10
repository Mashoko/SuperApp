const mongoose = require('mongoose');
const { signAdminToken } = require('../../middleware/auth.middleware');

// Staff accounts for tests. Admin routes reload the account on every request,
// so a token must belong to a real, active user in the test database.

const legacyIds = new Map();
const keyOf = (role, username) => `${role}|${username}`;

// Inserts pre-RBAC accounts (single legacy `role`, no `roles` or `status`),
// exactly as older databases hold them. Use with legacyStaffToken.
const seedLegacyStaff = async (pairs) => {
  const users = mongoose.connection.collection('users');
  for (const [role, username = `${role}_1`] of pairs) {
    const key = keyOf(role, username);
    if (legacyIds.has(key) && (await users.findOne({ _id: legacyIds.get(key) }))) continue;
    const _id = new mongoose.Types.ObjectId();
    await users.insertOne({ _id, username, role, password: 'not-a-real-hash' });
    legacyIds.set(key, _id);
  }
};

const legacyStaffToken = (role, username = `${role}_1`) => {
  const _id = legacyIds.get(keyOf(role, username));
  if (!_id) throw new Error(`seedLegacyStaff([['${role}', '${username}']]) first`);
  return signAdminToken({ _id, username, tokenVersion: 0 });
};

let seq = 0;
// A new-style account with the given roles. Returns { user, token }. Accounts see every
// branch unless the test passes allBranches: false and assignedBranches (as migrated
// pre-branch staff do).
const createStaff = async (roles, extra = {}) => {
  const User = require('../../models/user.model');
  seq += 1;
  const user = await User.create({
    username: `staff_${Date.now().toString(36)}_${seq}`,
    password: 'test-password-123',
    roles: Array.isArray(roles) ? roles : [roles],
    status: 'active',
    allBranches: true,
    ...extra,
  });
  return { user, token: signAdminToken(user) };
};

module.exports = { seedLegacyStaff, legacyStaffToken, createStaff };
