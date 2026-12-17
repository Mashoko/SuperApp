// The role matrix: which permissions each predefined role grants. Change access
// here, not in routes. A staff account may hold several roles; its permissions
// are the union of them.

const { PERMISSIONS, PERMISSION_KEYS, isPermission } = require('./permissions');

const ALL = PERMISSIONS.map((p) => p.key);
const group = (prefix) => ALL.filter((k) => k.startsWith(`${prefix}.`));

const ROLE_DEFINITIONS = [
  {
    key: 'owner',
    name: 'Owner',
    description: 'Full access, including staff accounts and KYC launch.',
    permissions: ALL,
  },
  {
    key: 'shop_manager',
    name: 'Shop manager',
    description: 'Runs the shop day to day: catalogue, prices, promotions, orders and refunds.',
    permissions: [
      ...group('products'),
      ...group('categories'),
      ...group('banners'),
      ...group('vouchers'),
      ...group('faqs'),
      ...group('orders'),
      ...group('payments'),
      ...group('inventory'),
      'staff.view',
      'branches.view',
      'branches.edit',
      ...group('reports'),
      'audit.view',
    ],
  },
  {
    key: 'catalogue_editor',
    name: 'Catalogue editor',
    description: 'Adds and updates products, photos, categories and FAQs. Cannot change prices or stock.',
    permissions: [
      'products.view',
      'products.create',
      'products.edit',
      'products.images.upload',
      'products.publish',
      ...group('categories'),
      ...group('faqs'),
    ],
  },
  {
    key: 'orders_fulfilment',
    name: 'Orders and fulfilment',
    description: 'Moves orders through fulfilment. Cannot cancel or refund.',
    permissions: ['orders.view', 'orders.status.update', 'products.view', 'branches.view'],
  },
  {
    key: 'marketing',
    name: 'Marketing',
    description: 'Banners, vouchers and FAQs.',
    permissions: ['products.view', ...group('banners'), ...group('vouchers'), ...group('faqs')],
  },
  {
    key: 'kyc_reviewer',
    name: 'KYC reviewer',
    description: 'Reviews verification submissions. No shop access.',
    permissions: ['kyc.view', 'kyc.review', 'kyc.approve', 'kyc.reject', 'kyc.request_correction'],
  },
  {
    key: 'messages_moderator',
    name: 'Messages moderator',
    description: 'Reviews Messages reports and suspends accounts. Sees only what was reported.',
    permissions: [...group('messaging')],
  },
];

// Fail at start-up, not at request time, if the matrix names an unknown permission.
for (const role of ROLE_DEFINITIONS) {
  for (const p of role.permissions) {
    if (!isPermission(p)) throw new Error(`Role ${role.key} names unknown permission ${p}`);
  }
}

const ROLES = Object.freeze(
  Object.fromEntries(
    ROLE_DEFINITIONS.map((r) => [r.key, Object.freeze({ ...r, permissions: Object.freeze([...new Set(r.permissions)]) })])
  )
);
const ROLE_KEYS = Object.freeze(Object.keys(ROLES));
const OWNER_ROLE = 'owner';

// Accounts created before multi-role access only have the single `role` field.
const LEGACY_ROLE_MAP = Object.freeze({
  super_admin: 'owner',
  shop_manager: 'shop_manager',
  staff: 'catalogue_editor',
  kyc_reviewer: 'kyc_reviewer',
});

// The single legacy `role` kept in step for rollback: older code reads only it.
const legacyRoleFor = (roles) => {
  if (roles.includes('owner')) return 'super_admin';
  if (roles.includes('shop_manager')) return 'shop_manager';
  if (roles.length && roles.every((r) => r === 'kyc_reviewer')) return 'kyc_reviewer';
  return 'staff';
};

const effectiveRoles = (user) => {
  if (Array.isArray(user?.roles) && user.roles.length) {
    return user.roles.filter((r) => ROLE_KEYS.includes(r));
  }
  const mapped = LEGACY_ROLE_MAP[user?.role];
  return mapped ? [mapped] : [];
};

const permissionsForRoles = (roles) => {
  const set = new Set();
  for (const r of roles) for (const p of ROLES[r]?.permissions || []) set.add(p);
  return set;
};

const permissionsFor = (user) => permissionsForRoles(effectiveRoles(user));

module.exports = {
  ROLES,
  ROLE_KEYS,
  OWNER_ROLE,
  LEGACY_ROLE_MAP,
  legacyRoleFor,
  effectiveRoles,
  permissionsForRoles,
  permissionsFor,
  PERMISSION_KEYS,
};
