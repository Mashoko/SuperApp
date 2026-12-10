// Branches (/api/admin/branches). Staff see only the branches in their scope; owners
// and all-branches accounts see every one. The head office always exists, cannot be
// deactivated or deleted, and holds records that have no branch.
const express = require('express');
const mongoose = require('mongoose');
const Shop = require('../models/shop.model');
const User = require('../models/user.model');
const Product = require('../models/product.model');
const Order = require('../models/order.model');
const { requirePermission } = require('../middleware/auth.middleware');
const { audited } = require('../audit/audit');
const { inScope } = require('../rbac/branch_scope');

const router = express.Router();

const wrap = (fn) => (req, res, next) => Promise.resolve(fn(req, res, next)).catch(next);

const LIMITS = { name: 120, code: 20, location: 300, phone: 40, manager: 120 };
const CODE = /^[A-Z0-9-]{1,20}$/;

const branchDto = (b, counts = {}) => ({
  id: String(b._id),
  name: b.name,
  code: b.code || null,
  location: b.location,
  phone: b.phone || null,
  manager: b.manager || null,
  isActive: b.isAvailable !== false,
  isHeadOffice: !!b.isHeadOffice,
  createdAt: b.createdAt || null,
  updatedAt: b.updatedAt || null,
  ...counts,
});

// Validates and normalises the editable fields. Returns { fields } or { error }.
const readFields = (body, { partial }) => {
  const fields = {};
  for (const key of ['name', 'code', 'location', 'phone', 'manager']) {
    if (body[key] === undefined) continue;
    if (body[key] !== null && typeof body[key] !== 'string') return { error: `${key} must be text.` };
    const value = (body[key] || '').trim();
    if (value.length > LIMITS[key]) return { error: `${key} is too long (at most ${LIMITS[key]} characters).` };
    fields[key] = value;
  }
  if (!partial || fields.name !== undefined) {
    if (!fields.name) return { error: 'Enter a branch name.' };
  }
  if (!partial || fields.location !== undefined) {
    if (!fields.location) return { error: 'Enter where the branch is.' };
  }
  if (fields.code !== undefined) {
    fields.code = fields.code.toUpperCase();
    if (fields.code && !CODE.test(fields.code)) return { error: 'Code can use letters, numbers and dashes only.' };
  }
  return { fields };
};

const loadBranch = async (req, res) => {
  if (!mongoose.isValidObjectId(req.params.id)) {
    res.status(404).json({ message: 'Branch not found.' });
    return null;
  }
  const branch = await Shop.findById(req.params.id);
  // Out-of-scope branches look the same as missing ones.
  if (!branch || !inScope(req.user.branchScope, branch._id)) {
    res.status(404).json({ message: 'Branch not found.' });
    return null;
  }
  return branch;
};

const countsFor = async (ids, headOfficeId) => {
  const objectIds = ids.map((id) => new mongoose.Types.ObjectId(id));
  const [staff, products] = await Promise.all([
    User.aggregate([{ $match: { assignedBranches: { $in: objectIds } } }, { $unwind: '$assignedBranches' }, { $match: { assignedBranches: { $in: objectIds } } }, { $group: { _id: '$assignedBranches', n: { $sum: 1 } } }]),
    Product.aggregate([{ $match: { isDeleted: { $ne: true } } }, { $group: { _id: { $ifNull: ['$branchId', headOfficeId] }, n: { $sum: 1 } } }]),
  ]);
  const map = (rows) => new Map(rows.map((r) => [String(r._id), r.n]));
  return { staff: map(staff), products: map(products) };
};

const duplicateCode = (err) => err && err.code === 11000;

router.get(
  '/',
  requirePermission('branches.view'),
  wrap(async (req, res) => {
    const headOffice = await Shop.headOffice();
    const scope = req.user.branchScope;
    const filter = scope.all ? {} : { _id: { $in: [...scope.ids].filter(mongoose.isValidObjectId) } };
    const branches = await Shop.find(filter).sort({ isHeadOffice: -1, name: 1 });
    const counts = await countsFor(branches.map((b) => String(b._id)), headOffice._id);
    res.set('Cache-Control', 'no-store');
    res.json({
      items: branches.map((b) =>
        branchDto(b, { staffCount: counts.staff.get(String(b._id)) || 0, productCount: counts.products.get(String(b._id)) || 0 })
      ),
      allBranches: scope.all,
    });
  })
);

router.post(
  '/',
  requirePermission('branches.create'),
  wrap(async (req, res) => {
    await Shop.headOffice();
    const { fields, error } = readFields(req.body || {}, { partial: false });
    if (error) return res.status(400).json({ message: error });
    if (!fields.code) delete fields.code;
    let branch;
    try {
      branch = await Shop.create({ ...fields, isAvailable: true, isHeadOffice: false });
    } catch (err) {
      if (duplicateCode(err)) return res.status(409).json({ message: 'Another branch already uses that code.' });
      throw err;
    }
    if (!(await audited(req, res, { action: 'BRANCH_CREATED', resourceType: 'branch', resourceId: branch._id, branchId: branch._id, after: branchDto(branch) }))) return;
    res.status(201).json(branchDto(branch));
  })
);

router.patch(
  '/:id',
  requirePermission('branches.edit'),
  wrap(async (req, res) => {
    const branch = await loadBranch(req, res);
    if (!branch) return;
    const { fields, error } = readFields(req.body || {}, { partial: true });
    if (error) return res.status(400).json({ message: error });
    const before = branchDto(branch);
    for (const [key, value] of Object.entries(fields)) branch[key] = value || undefined;
    try {
      await branch.save();
    } catch (err) {
      if (duplicateCode(err)) return res.status(409).json({ message: 'Another branch already uses that code.' });
      throw err;
    }
    const after = branchDto(branch);
    if (!(await audited(req, res, { action: 'BRANCH_UPDATED', resourceType: 'branch', resourceId: branch._id, branchId: branch._id, before, after }))) return;
    res.json(after);
  })
);

const setActive = (active) =>
  wrap(async (req, res) => {
    const branch = await loadBranch(req, res);
    if (!branch) return;
    if (!active && branch.isHeadOffice) return res.status(409).json({ message: 'The head office cannot be deactivated.' });
    if ((branch.isAvailable !== false) === active) return res.json(branchDto(branch));
    branch.isAvailable = active;
    await branch.save();
    if (
      !(await audited(req, res, {
        action: active ? 'BRANCH_ACTIVATED' : 'BRANCH_DEACTIVATED',
        resourceType: 'branch',
        resourceId: branch._id,
        branchId: branch._id,
        before: { isActive: !active },
        after: { isActive: active },
        reason: typeof req.body?.reason === 'string' ? req.body.reason.slice(0, 500) : undefined,
      }))
    )
      return;
    res.json(branchDto(branch));
  });

router.post('/:id/deactivate', requirePermission('branches.edit'), setActive(false));
router.post('/:id/activate', requirePermission('branches.edit'), setActive(true));

// Deleting is only for a branch created by mistake: nothing may point at it.
router.delete(
  '/:id',
  requirePermission('branches.delete'),
  wrap(async (req, res) => {
    const branch = await loadBranch(req, res);
    if (!branch) return;
    if (branch.isHeadOffice) return res.status(409).json({ message: 'The head office cannot be deleted.' });
    const [products, orders, staff] = await Promise.all([
      Product.countDocuments({ branchId: branch._id }),
      Order.countDocuments({ branchId: branch._id }),
      User.countDocuments({ assignedBranches: branch._id }),
    ]);
    if (products || orders || staff) {
      return res.status(409).json({
        message: 'This branch has products, orders or staff. Deactivate it instead, so its history is kept.',
        products,
        orders,
        staff,
      });
    }
    await Shop.deleteOne({ _id: branch._id });
    if (!(await audited(req, res, { action: 'BRANCH_DELETED', resourceType: 'branch', resourceId: branch._id, before: branchDto(branch) }))) return;
    res.json({ message: 'Branch deleted.' });
  })
);

module.exports = router;
module.exports.branchDto = branchDto;
