// Every staff permission in the system. This list and the role matrix in
// roles.js are the only places access rules are defined; routes name a
// permission key, never a role.

const PERMISSION_GROUPS = [
  {
    key: 'products',
    label: 'Products',
    permissions: [
      ['products.view', 'View products'],
      ['products.create', 'Create products'],
      ['products.edit', 'Edit product details'],
      ['products.images.upload', 'Upload product images'],
      ['products.publish', 'Show or hide products in the app'],
      ['products.price.edit', 'Change prices'],
      ['products.stock.edit', 'Change stock'],
      ['products.delete', 'Delete products'],
      ['products.approve', 'Approve product changes'],
    ],
  },
  {
    key: 'categories',
    label: 'Categories',
    permissions: [
      ['categories.view', 'View categories'],
      ['categories.create', 'Create categories'],
      ['categories.edit', 'Edit categories'],
      ['categories.delete', 'Delete categories'],
    ],
  },
  {
    key: 'shops',
    label: 'Shops',
    permissions: [
      ['shops.view', 'View shops'],
      ['shops.create', 'Create shops'],
      ['shops.edit', 'Edit shops'],
      ['shops.delete', 'Delete shops'],
    ],
  },
  {
    key: 'banners',
    label: 'Banners',
    permissions: [
      ['banners.view', 'View banners'],
      ['banners.create', 'Create banners'],
      ['banners.edit', 'Edit banners'],
      ['banners.delete', 'Delete banners'],
      ['banners.publish', 'Publish banners'],
    ],
  },
  {
    key: 'vouchers',
    label: 'Vouchers',
    permissions: [
      ['vouchers.view', 'View voucher codes'],
      ['vouchers.create', 'Create vouchers'],
      ['vouchers.edit', 'Edit vouchers'],
      ['vouchers.delete', 'Delete vouchers'],
      ['vouchers.publish', 'Activate vouchers'],
    ],
  },
  {
    key: 'faqs',
    label: 'FAQs',
    permissions: [
      ['faqs.view', 'View FAQs'],
      ['faqs.create', 'Create FAQs'],
      ['faqs.edit', 'Edit FAQs'],
      ['faqs.delete', 'Delete FAQs'],
    ],
  },
  {
    key: 'orders',
    label: 'Orders',
    permissions: [
      ['orders.view', 'View orders'],
      ['orders.view_all', 'View orders in every branch'],
      ['orders.status.update', 'Update order status'],
      ['orders.cancel', 'Cancel orders'],
      ['orders.approve', 'Approve orders'],
    ],
  },
  {
    key: 'payments',
    label: 'Payments',
    permissions: [
      ['payments.view', 'View payments'],
      ['payments.refund.initiate', 'Request refunds'],
      ['payments.refund.approve', 'Approve refunds'],
    ],
  },
  {
    key: 'inventory',
    label: 'Inventory',
    permissions: [
      ['inventory.view', 'View stock'],
      ['inventory.adjust', 'Adjust stock'],
      ['inventory.history.view', 'View stock history'],
    ],
  },
  {
    key: 'staff',
    label: 'Staff',
    permissions: [
      ['staff.view', 'View staff'],
      ['staff.create', 'Create staff accounts'],
      ['staff.edit', 'Edit staff details'],
      ['staff.roles.assign', 'Assign roles'],
      ['staff.disable', 'Disable and reactivate staff'],
      ['staff.password.reset', 'Issue password reset links'],
    ],
  },
  {
    key: 'reports',
    label: 'Reports',
    permissions: [
      ['reports.view', 'View reports'],
      ['reports.export', 'Export reports'],
    ],
  },
  {
    key: 'audit',
    label: 'Activity log',
    permissions: [['audit.view', 'View the activity log']],
  },
  {
    key: 'branches',
    label: 'Branches',
    permissions: [
      ['branches.view', 'View branches'],
      ['branches.create', 'Create branches'],
      ['branches.edit', 'Edit branches'],
      ['branches.delete', 'Delete branches'],
      ['branches.assign_staff', 'Assign staff to branches'],
    ],
  },
  {
    key: 'kyc',
    label: 'KYC',
    permissions: [
      ['kyc.view', 'View KYC submissions'],
      ['kyc.review', 'Review KYC (exemptions, reminders, expiry)'],
      ['kyc.approve', 'Approve KYC'],
      ['kyc.reject', 'Reject KYC'],
      ['kyc.request_correction', 'Request KYC corrections'],
      ['kyc.settings.manage', 'Change KYC settings'],
      ['kyc.launch', 'Launch KYC'],
    ],
  },
  {
    key: 'system',
    label: 'System',
    permissions: [['system.diagnostics.view', 'View system diagnostics']],
  },
];

const PERMISSIONS = Object.freeze(
  PERMISSION_GROUPS.flatMap((g) =>
    g.permissions.map(([key, label]) => Object.freeze({ key, label, group: g.key }))
  )
);

const PERMISSION_KEYS = Object.freeze(new Set(PERMISSIONS.map((p) => p.key)));

const isPermission = (key) => PERMISSION_KEYS.has(key);

module.exports = { PERMISSION_GROUPS, PERMISSIONS, PERMISSION_KEYS, isPermission };
