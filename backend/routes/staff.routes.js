const express = require('express');
const crypto = require('crypto');
const mongoose = require('mongoose');
const User = require('../models/user.model');
const { authenticateStaff, requirePermission } = require('../middleware/auth.middleware');
const { authLimiter } = require('../middleware/rate_limits');
const { audited, AuditLog } = require('../audit/audit');
const { ROLES, ROLE_KEYS, OWNER_ROLE, LEGACY_ROLE_MAP, effectiveRoles, permissionsForRoles } = require('../rbac/roles');
const { PERMISSION_GROUPS } = require('../rbac/permissions');
const Shop = require('../models/shop.model');
const { inScope } = require('../rbac/branch_scope');

const INVITE_TTL_MS = 72 * 60 * 60 * 1000;
const RESET_TTL_MS = 24 * 60 * 60 * 1000;
const USERNAME = /^[a-zA-Z0-9._-]{3,40}$/;
const EMAIL = /^[^\s@]+@[^\s@]+\.[^\s@]+$/;
const PASSWORD_MIN = 10;
const PASSWORD_MAX = 200;

const hashToken = (token) => crypto.createHash('sha256').update(token).digest('hex');
const escapeRegex = (s) => s.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');

const staffDto = (u) => ({
  id: String(u._id),
  username: u.username,
  name: u.name || null,
  email: u.email || null,
  roles: effectiveRoles(u),
  status: u.status || 'active',
  assignedBranches: (u.assignedBranches || []).map(String),
  allBranches: !!u.allBranches,
  lastLoginAt: u.lastLoginAt || null,
  createdAt: u.createdAt || null,
  disabledAt: u.disabledAt || null,
});

// Checks a branch assignment. The actor needs branches.assign_staff, may only hand out
// branches they can see, and may only grant "all branches" if they have it themselves.
// Returns { allBranches, ids } or { status, message }.
const checkBranches = async (req, { allBranches, branchIds }) => {
  const scope = req.user.branchScope;
  const all = allBranches === true;
  const ids = Array.isArray(branchIds) ? [...new Set(branchIds.map(String))] : [];
  if (branchIds !== undefined && !Array.isArray(branchIds)) return { status: 400, message: 'branchIds must be a list.' };
  if (!req.user.permissions.has('branches.assign_staff')) return { status: 403, message: 'You do not have permission to assign branches.' };
  if (all && !scope.all) return { status: 403, message: 'Only someone with access to every branch can grant it.' };
  if (ids.length > 100) return { status: 400, message: 'Too many branches.' };
  if (ids.some((id) => !mongoose.isValidObjectId(id))) return { status: 400, message: 'Choose valid branches.' };
  const found = ids.length ? await Shop.find({ _id: { $in: ids } }).select('_id').lean() : [];
  if (found.length !== ids.length) return { status: 400, message: 'One of those branches does not exist.' };
  if (ids.some((id) => !inScope(scope, id))) return { status: 403, message: 'You can only assign branches you work in.' };
  return { allBranches: all, ids: all ? [] : ids };
};

const isSubset = (perms, of) => [...perms].every((p) => of.has(p));

// An actor may only manage someone whose access they fully hold themselves.
const canManage = (actorPerms, target) => isSubset(permissionsForRoles(effectiveRoles(target)), actorPerms);

// Roles must exist, and the actor must already hold every permission they grant.
const checkGrantable = (actorPerms, roles) => {
  if (!Array.isArray(roles) || roles.length === 0) return 'Choose at least one role.';
  const unknown = roles.filter((r) => !ROLE_KEYS.includes(r));
  if (unknown.length) return `Unknown role: ${unknown.join(', ')}.`;
  if (!isSubset(permissionsForRoles(roles), actorPerms)) return 'You can only give roles whose access you have yourself.';
  return null;
};

// Accounts counted as owners: new-style roles, or a legacy super_admin not yet migrated.
const ownerFilter = {
  status: 'active',
  $or: [
    { roles: OWNER_ROLE },
    { $and: [{ $or: [{ roles: { $exists: false } }, { roles: { $size: 0 } }] }, { role: 'super_admin' }] },
  ],
};
const isActiveOwner = (u) => u.status === 'active' && effectiveRoles(u).includes(OWNER_ROLE);
const otherActiveOwners = (id) => User.countDocuments({ ...ownerFilter, _id: { $ne: id } });

const panelBase = (req) => (process.env.ADMIN_PANEL_URL || `${req.protocol}://${req.get('host')}`).replace(/\/+$/, '');

// Stores the hash of a fresh one-time token and returns the link that carries it.
// The token sits in the URL fragment, so it never reaches server or proxy logs.
const issueSetPasswordLink = async (req, user, purpose) => {
  const token = crypto.randomBytes(32).toString('base64url');
  const expiresAt = new Date(Date.now() + (purpose === 'invite' ? INVITE_TTL_MS : RESET_TTL_MS));
  await User.updateOne(
    { _id: user._id },
    { $set: { setPasswordTokenHash: hashToken(token), setPasswordTokenExpires: expiresAt, setPasswordPurpose: purpose } }
  );
  return { url: `${panelBase(req)}/set-password.html#token=${token}`, expiresAt };
};

const loadTarget = async (req, res) => {
  if (!mongoose.isValidObjectId(req.params.id)) {
    res.status(404).json({ message: 'Staff member not found.' });
    return null;
  }
  const target = await User.findById(req.params.id);
  if (!target) {
    res.status(404).json({ message: 'Staff member not found.' });
    return null;
  }
  return target;
};

const isSelf = (req, target) => String(target._id) === String(req.staff._id);

const wrap = (fn) => (req, res, next) => Promise.resolve(fn(req, res, next)).catch(next);

// --- Admin routes (/api/admin) --------------------------------------------------

const admin = express.Router();

// Who am I, and what may I do. The panel builds its menu from this.
admin.get('/me', authenticateStaff, (req, res) => {
  res.set('Cache-Control', 'no-store');
  res.json({ ...staffDto(req.staff), permissions: [...req.user.permissions].sort(), branchScope: { all: req.user.branchScope.all, ids: [...req.user.branchScope.ids] } });
});

// The role matrix and permission list, for the Staff page.
admin.get('/roles', authenticateStaff, (req, res) => {
  res.json({
    roles: ROLE_KEYS.map((k) => ({ key: k, name: ROLES[k].name, description: ROLES[k].description, permissions: ROLES[k].permissions })),
    permissionGroups: PERMISSION_GROUPS.map((g) => ({ key: g.key, label: g.label, permissions: g.permissions.map(([key, label]) => ({ key, label })) })),
  });
});

admin.get(
  '/staff',
  requirePermission('staff.view'),
  wrap(async (req, res) => {
    const page = Math.max(1, parseInt(req.query.page, 10) || 1);
    const limit = Math.min(100, Math.max(1, parseInt(req.query.limit, 10) || 25));
    const and = [];
    const q = typeof req.query.q === 'string' ? req.query.q.trim().slice(0, 80) : '';
    if (q) {
      const rx = new RegExp(escapeRegex(q), 'i');
      and.push({ $or: [{ username: rx }, { name: rx }, { email: rx }] });
    }
    if (typeof req.query.status === 'string' && User.STAFF_STATUSES.includes(req.query.status)) {
      // Accounts made before statuses existed have none and are active.
      and.push(req.query.status === 'active' ? { $or: [{ status: 'active' }, { status: { $exists: false } }] } : { status: req.query.status });
    }
    if (typeof req.query.role === 'string' && ROLE_KEYS.includes(req.query.role)) {
      const legacy = Object.keys(LEGACY_ROLE_MAP).filter((k) => LEGACY_ROLE_MAP[k] === req.query.role);
      and.push({
        $or: [
          { roles: req.query.role },
          { $and: [{ $or: [{ roles: { $exists: false } }, { roles: { $size: 0 } }] }, { role: { $in: legacy } }] },
        ],
      });
    }
    const filter = and.length ? { $and: and } : {};
    const [items, total] = await Promise.all([
      User.find(filter).sort({ createdAt: -1 }).skip((page - 1) * limit).limit(limit),
      User.countDocuments(filter),
    ]);
    res.set('Cache-Control', 'no-store');
    res.json({ items: items.map(staffDto), page, limit, total, totalPages: Math.max(1, Math.ceil(total / limit)) });
  })
);

admin.get(
  '/staff/:id',
  requirePermission('staff.view'),
  wrap(async (req, res) => {
    const target = await loadTarget(req, res);
    if (!target) return;
    const body = staffDto(target);
    // Their activity is part of the activity log, so it needs that permission too.
    if (req.user.permissions.has('audit.view')) {
      body.activity = await AuditLog.find({
        $or: [{ actorId: target._id }, { resourceType: 'staff', resourceId: String(target._id) }],
      })
        .sort({ timestamp: -1 })
        .limit(50)
        .lean();
    }
    res.set('Cache-Control', 'no-store');
    res.json(body);
  })
);

admin.post(
  '/staff',
  requirePermission('staff.create', 'staff.roles.assign'),
  wrap(async (req, res) => {
    const { username, name, email, roles } = req.body || {};
    if (typeof username !== 'string' || !USERNAME.test(username.trim())) {
      return res.status(400).json({ message: 'Username must be 3 to 40 letters, numbers, dots, dashes or underscores.' });
    }
    if (email != null && email !== '' && (typeof email !== 'string' || !EMAIL.test(email.trim()))) {
      return res.status(400).json({ message: 'Enter a valid email address, or leave it empty.' });
    }
    const roleError = checkGrantable(req.user.permissions, roles);
    if (roleError) return res.status(roleError.startsWith('You can only') ? 403 : 400).json({ message: roleError });

    if (await User.exists({ username: username.trim() })) {
      return res.status(409).json({ message: 'That username is already taken.' });
    }
    if (email && (await User.exists({ email: email.trim().toLowerCase() }))) {
      return res.status(409).json({ message: 'Another staff account already uses that email.' });
    }

    let branches = { allBranches: false, ids: [] };
    const { allBranches, branchIds } = req.body || {};
    if (allBranches === true || (Array.isArray(branchIds) && branchIds.length)) {
      branches = await checkBranches(req, { allBranches, branchIds });
      if (branches.status) return res.status(branches.status).json({ message: branches.message });
    }

    const user = new User({
      allBranches: branches.allBranches,
      assignedBranches: branches.ids,
      username: username.trim(),
      name: typeof name === 'string' ? name.trim().slice(0, 120) || undefined : undefined,
      email: email ? email.trim().toLowerCase() : undefined,
      roles: [...new Set(roles)],
      status: 'pending_invitation',
      createdBy: req.staff._id,
    });
    await user.save();
    const link = await issueSetPasswordLink(req, user, 'invite');
    if (!(await audited(req, res, { action: 'STAFF_CREATED', resourceType: 'staff', resourceId: user._id, after: staffDto(user) }))) return;
    res.status(201).json({ staff: staffDto(user), inviteUrl: link.url, inviteExpiresAt: link.expiresAt });
  })
);

admin.patch(
  '/staff/:id',
  requirePermission('staff.edit'),
  wrap(async (req, res) => {
    const target = await loadTarget(req, res);
    if (!target) return;
    if (!isSelf(req, target) && !canManage(req.user.permissions, target)) {
      return res.status(403).json({ message: 'You cannot edit someone with more access than you.' });
    }
    const before = staffDto(target);
    const { name, email } = req.body || {};
    if (name !== undefined) {
      if (name !== null && typeof name !== 'string') return res.status(400).json({ message: 'Name must be text.' });
      target.name = name ? name.trim().slice(0, 120) : undefined;
    }
    if (email !== undefined) {
      if (email && (typeof email !== 'string' || !EMAIL.test(email.trim()))) {
        return res.status(400).json({ message: 'Enter a valid email address, or leave it empty.' });
      }
      const normalized = email ? email.trim().toLowerCase() : undefined;
      if (normalized && (await User.exists({ email: normalized, _id: { $ne: target._id } }))) {
        return res.status(409).json({ message: 'Another staff account already uses that email.' });
      }
      target.email = normalized;
    }
    await target.save();
    if (!(await audited(req, res, { action: 'STAFF_UPDATED', resourceType: 'staff', resourceId: target._id, before, after: staffDto(target) }))) return;
    res.json(staffDto(target));
  })
);

admin.put(
  '/staff/:id/roles',
  requirePermission('staff.roles.assign'),
  wrap(async (req, res) => {
    const target = await loadTarget(req, res);
    if (!target) return;
    if (isSelf(req, target)) return res.status(403).json({ message: 'You cannot change your own roles.' });
    if (!canManage(req.user.permissions, target)) {
      return res.status(403).json({ message: 'You cannot change the roles of someone with more access than you.' });
    }
    const roles = Array.isArray(req.body?.roles) ? [...new Set(req.body.roles)] : null;
    const roleError = checkGrantable(req.user.permissions, roles);
    if (roleError) return res.status(roleError.startsWith('You can only') ? 403 : 400).json({ message: roleError });

    if (isActiveOwner(target) && !roles.includes(OWNER_ROLE) && (await otherActiveOwners(target._id)) === 0) {
      return res.status(409).json({ message: 'This is the only active owner. Make someone else an owner first.' });
    }
    const before = effectiveRoles(target);
    target.roles = roles;
    await target.save();
    if (!(await audited(req, res, { action: 'STAFF_ROLES_CHANGED', resourceType: 'staff', resourceId: target._id, before: { roles: before }, after: { roles }, reason: req.body?.reason }))) return;
    res.json(staffDto(target));
  })
);

admin.post(
  '/staff/:id/disable',
  requirePermission('staff.disable'),
  wrap(async (req, res) => {
    const target = await loadTarget(req, res);
    if (!target) return;
    if (isSelf(req, target)) return res.status(403).json({ message: 'You cannot disable your own account.' });
    if (!canManage(req.user.permissions, target)) {
      return res.status(403).json({ message: 'You cannot disable someone with more access than you.' });
    }
    if (target.status === 'disabled') return res.json(staffDto(target));
    if (isActiveOwner(target) && (await otherActiveOwners(target._id)) === 0) {
      return res.status(409).json({ message: 'This is the only active owner and cannot be disabled.' });
    }
    const before = target.status || 'active';
    // Bumping tokenVersion ends every session at once; status blocks new sign-ins.
    await User.updateOne(
      { _id: target._id },
      {
        $set: { status: 'disabled', disabledAt: new Date(), disabledBy: req.staff._id },
        $inc: { tokenVersion: 1 },
        $unset: { setPasswordTokenHash: 1, setPasswordTokenExpires: 1, setPasswordPurpose: 1 },
      }
    );
    const updated = await User.findById(target._id);
    if (!(await audited(req, res, { action: 'STAFF_DISABLED', resourceType: 'staff', resourceId: target._id, before: { status: before }, after: { status: 'disabled' }, reason: req.body?.reason }))) return;
    res.json(staffDto(updated));
  })
);

admin.post(
  '/staff/:id/enable',
  requirePermission('staff.disable'),
  wrap(async (req, res) => {
    const target = await loadTarget(req, res);
    if (!target) return;
    if (!canManage(req.user.permissions, target)) {
      return res.status(403).json({ message: 'You cannot reactivate someone with more access than you.' });
    }
    if (target.status !== 'disabled') return res.json(staffDto(target));
    // An account that never set a password goes back to waiting for its invitation.
    const status = target.password ? 'active' : 'pending_invitation';
    await User.updateOne({ _id: target._id }, { $set: { status, failedLoginCount: 0 }, $unset: { disabledAt: 1, disabledBy: 1, lockedUntil: 1 } });
    const updated = await User.findById(target._id);
    if (!(await audited(req, res, { action: 'STAFF_ENABLED', resourceType: 'staff', resourceId: target._id, before: { status: 'disabled' }, after: { status } }))) return;
    res.json(staffDto(updated));
  })
);

admin.put(
  '/staff/:id/branches',
  requirePermission('branches.assign_staff'),
  wrap(async (req, res) => {
    const target = await loadTarget(req, res);
    if (!target) return;
    if (isSelf(req, target)) return res.status(403).json({ message: 'You cannot change your own branches.' });
    if (!canManage(req.user.permissions, target)) {
      return res.status(403).json({ message: 'You cannot change the branches of someone with more access than you.' });
    }
    const checked = await checkBranches(req, req.body || {});
    if (checked.status) return res.status(checked.status).json({ message: checked.message });
    const before = { allBranches: !!target.allBranches, assignedBranches: (target.assignedBranches || []).map(String) };
    target.allBranches = checked.allBranches;
    target.assignedBranches = checked.ids;
    await target.save();
    const after = { allBranches: !!target.allBranches, assignedBranches: target.assignedBranches.map(String) };
    if (!(await audited(req, res, { action: 'STAFF_BRANCHES_CHANGED', resourceType: 'staff', resourceId: target._id, before, after }))) return;
    res.json(staffDto(target));
  })
);

admin.post(
  '/staff/:id/password-reset',
  requirePermission('staff.password.reset'),
  wrap(async (req, res) => {
    const target = await loadTarget(req, res);
    if (!target) return;
    if (!isSelf(req, target) && !canManage(req.user.permissions, target)) {
      return res.status(403).json({ message: 'You cannot reset the password of someone with more access than you.' });
    }
    if (target.status === 'disabled') {
      return res.status(409).json({ message: 'Reactivate the account before sending a reset link.' });
    }
    const purpose = target.status === 'pending_invitation' ? 'invite' : 'reset';
    const link = await issueSetPasswordLink(req, target, purpose);
    if (!(await audited(req, res, { action: purpose === 'invite' ? 'STAFF_INVITE_REISSUED' : 'STAFF_PASSWORD_RESET_ISSUED', resourceType: 'staff', resourceId: target._id }))) return;
    res.json({ url: link.url, expiresAt: link.expiresAt, purpose });
  })
);

// --- Public routes (/api/auth) -------------------------------------------------

const publicAuth = express.Router();

const findByToken = async (token) => {
  if (typeof token !== 'string' || token.length < 20 || token.length > 200) return null;
  const user = await User.findOne({ setPasswordTokenHash: hashToken(token) }).select('+setPasswordTokenExpires +setPasswordPurpose +setPasswordTokenHash');
  if (!user || !user.setPasswordTokenExpires || user.setPasswordTokenExpires < new Date()) return null;
  if (user.status === 'disabled') return null;
  return user;
};

const LINK_INVALID = { message: 'This link is invalid or has expired. Ask the shop owner for a new one.' };

publicAuth.post(
  '/set-password/check',
  authLimiter,
  wrap(async (req, res) => {
    const user = await findByToken(req.body?.token);
    if (!user) return res.status(400).json(LINK_INVALID);
    res.json({ username: user.username, purpose: user.setPasswordPurpose, expiresAt: user.setPasswordTokenExpires });
  })
);

publicAuth.post(
  '/set-password',
  authLimiter,
  wrap(async (req, res) => {
    const { token, password } = req.body || {};
    if (typeof password !== 'string' || password.length < PASSWORD_MIN || password.length > PASSWORD_MAX) {
      return res.status(400).json({ message: `Use a password of at least ${PASSWORD_MIN} characters.` });
    }
    const user = await findByToken(token);
    if (!user) return res.status(400).json(LINK_INVALID);
    const purpose = user.setPasswordPurpose;
    if (await user.comparePassword(password)) {
      return res.status(400).json({ message: 'Choose a password you have not used for this account before.' });
    }
    user.password = password;
    if (user.status === 'pending_invitation') user.status = 'active';
    user.tokenVersion = (user.tokenVersion || 0) + 1; // sign out every existing session
    user.failedLoginCount = 0;
    user.lockedUntil = undefined;
    user.setPasswordTokenHash = undefined;
    user.setPasswordTokenExpires = undefined;
    user.setPasswordPurpose = undefined;
    await user.save();
    req.staff = user; // the actor is the account holder
    if (!(await audited(req, res, { action: purpose === 'invite' ? 'STAFF_INVITE_ACCEPTED' : 'STAFF_PASSWORD_SET', resourceType: 'staff', resourceId: user._id }))) return;
    res.json({ message: 'Password set. You can sign in now.', username: user.username });
  })
);

module.exports = { adminStaffRouter: admin, publicStaffAuthRouter: publicAuth, PASSWORD_MIN };

// For unit tests.
module.exports.checkGrantable = checkGrantable;
module.exports.canManage = canManage;
