// Products for the admin panel (/api/admin/products): only the signed-in person's
// branches, including hidden products, with the branch name. The app keeps using the
// public /api/products list.
const express = require('express');
const mongoose = require('mongoose');
const Product = require('../models/product.model');
const Shop = require('../models/shop.model');
const { requirePermission } = require('../middleware/auth.middleware');
const User = require('../models/user.model');
const { scopeFilter, inScope, branchOf } = require('../rbac/branch_scope');
const { audited } = require('../audit/audit');
const { loadScopedProduct } = require('../lib/product_access');

const router = express.Router();
const PEOPLE = ['createdBy', 'updatedBy', 'submittedBy', 'pendingBy', 'reviewedBy'];
// Fields a proposed change may touch; anything else in pendingChanges is ignored.
const PROPOSABLE = ['name', 'description', 'price', 'imageUrl', 'category', 'stock', 'discountPrice', 'unit', 'branchId'];
const FIELD_PERMISSIONS = { price: 'products.price.edit', discountPrice: 'products.price.edit', stock: 'products.stock.edit' };

// The admin view of a product: its review state with names instead of staff ids, and
// whether this person may approve or withdraw it (nobody approves their own work).
const reviewView = (p, { branchId, branchName, people, me, canApprove }) => {
  const out = { ...p, branchId, branchName, status: Product.statusOf(p) };
  for (const k of PEOPLE) {
    out[k] = p[k] ? String(p[k]) : null;
    out[`${k}Name`] = p[k] ? people.get(String(p[k])) || null : null;
  }
  const pending = out.status === 'pending_review';
  const hasChanges = !!p.pendingChanges;
  const ownWork = (pending && out.submittedBy === me) || (hasChanges && out.pendingBy === me);
  out.canReview = canApprove && (pending || hasChanges) && !ownWork;
  out.canWithdraw = ownWork;
  return out;
};

const escapeRegex = (s) => s.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');

router.get('/', requirePermission('products.view'), async (req, res, next) => {
  try {
    const scope = req.user.branchScope;
    const headOffice = await Shop.headOffice();
    const page = Math.max(1, parseInt(req.query.page, 10) || 1);
    const limit = Math.min(200, Math.max(1, parseInt(req.query.limit, 10) || 100));
    const and = [{ isDeleted: { $ne: true } }, scopeFilter(scope, headOffice._id)];
    if (typeof req.query.branch === 'string' && mongoose.isValidObjectId(req.query.branch)) {
      if (!inScope(scope, req.query.branch)) return res.status(404).json({ message: 'Branch not found.' });
      const id = new mongoose.Types.ObjectId(req.query.branch);
      and.push(String(id) === String(headOffice._id) ? { $or: [{ branchId: id }, { branchId: null }] } : { branchId: id });
    }
    const status = typeof req.query.status === 'string' ? req.query.status : '';
    if (status === 'review') and.push({ $or: [{ status: 'pending_review' }, { pendingChanges: { $ne: null } }] });
    else if (status === 'published') and.push({ status: { $in: ['published', null] } });
    else if (['draft', 'pending_review', 'rejected'].includes(status)) and.push({ status });
    const q = typeof req.query.q === 'string' ? req.query.q.trim().slice(0, 80) : '';
    if (q) {
      const rx = new RegExp(escapeRegex(q), 'i');
      and.push({ $or: [{ name: rx }, { category: rx }] });
    }
    const filter = { $and: and.filter((f) => Object.keys(f).length) };
    const reviewFilter = { $and: [and[0], and[1], { $or: [{ status: 'pending_review' }, { pendingChanges: { $ne: null } }] }].filter((f) => Object.keys(f).length) };
    const [items, total, branches, reviewCount] = await Promise.all([
      Product.find(filter).sort({ createdAt: -1 }).skip((page - 1) * limit).limit(limit).lean(),
      Product.countDocuments(filter),
      Shop.find().select('name isAvailable isHeadOffice').sort({ isHeadOffice: -1, name: 1 }).lean(),
      Product.countDocuments(reviewFilter),
    ]);
    const names = new Map(branches.map((b) => [String(b._id), b.name]));
    const staffIds = new Set();
    for (const p of items) for (const k of PEOPLE) if (p[k]) staffIds.add(String(p[k]));
    const people = new Map((await User.find({ _id: { $in: [...staffIds] } }).select('username name').lean()).map((u) => [String(u._id), u.name || u.username]));
    const me = String(req.staff._id);
    const canApprove = req.user.permissions.has('products.approve');
    res.set('Cache-Control', 'no-store');
    res.json({
      products: items.map((p) => {
        const branchId = String(p.branchId || headOffice._id);
        return reviewView(p, { branchId, branchName: names.get(branchId) || null, people, me, canApprove });
      }),
      reviewCount,
      // Branches this person can add products to or filter by.
      branches: branches
        .filter((b) => inScope(scope, b._id))
        .map((b) => ({ id: String(b._id), name: b.name, isActive: b.isAvailable !== false, isHeadOffice: !!b.isHeadOffice })),
      page,
      limit,
      total,
      totalPages: Math.max(1, Math.ceil(total / limit)),
    });
  } catch (err) {
    next(err);
  }
});

// --- Review workflow -------------------------------------------------------------

const reasonOf = (body) => (typeof body?.reason === 'string' ? body.reason.trim() : '');
const sameId = (a, b) => a != null && b != null && String(a) === String(b);

// The product's branch must still be active for it to go live.
const branchActive = async (product) => {
  const headOffice = await Shop.headOffice();
  const branch = await Shop.findById(branchOf(product, headOffice._id)).select('isAvailable').lean();
  return !!branch && branch.isAvailable !== false;
};

const finish = async (req, res, id, action, entry) => {
  const product = await Product.findById(id).lean();
  if (!(await audited(req, res, { action, resourceType: 'product', resourceId: id, branchId: product.branchId, ...entry }))) return;
  res.json({ ...product, status: Product.statusOf(product) });
};

// Send a draft (or a rejected product) to an approver.
router.post('/:id/submit', requirePermission('products.edit'), async (req, res, next) => {
  try {
    const product = await loadScopedProduct(req, res, { lean: true });
    if (!product) return;
    const status = Product.statusOf(product);
    if (!['draft', 'rejected'].includes(status)) return res.status(409).json({ message: 'Only drafts and rejected products can be sent for review.' });
    await Product.updateOne({ _id: product._id }, { $set: { status: 'pending_review', submittedBy: req.staff._id, submittedAt: new Date(), updatedBy: req.staff._id }, $unset: { reviewNote: 1 } });
    await finish(req, res, product._id, 'PRODUCT_SUBMITTED', { before: { status }, after: { status: 'pending_review' } });
  } catch (err) {
    next(err);
  }
});

// An approver putting their own draft (or anyone's draft) live without a second review.
router.post('/:id/publish', requirePermission('products.approve'), async (req, res, next) => {
  try {
    const product = await loadScopedProduct(req, res, { lean: true });
    if (!product) return;
    const status = Product.statusOf(product);
    if (!['draft', 'rejected'].includes(status)) {
      return res.status(409).json({ message: status === 'pending_review' ? 'This product is waiting for review. Approve or reject it instead.' : 'This product is already published.' });
    }
    if (!(await branchActive(product))) return res.status(409).json({ message: 'This product\'s branch is inactive. Move it to an active branch first.' });
    await Product.updateOne({ _id: product._id }, { $set: { status: 'published', reviewedBy: req.staff._id, reviewedAt: new Date(), updatedBy: req.staff._id }, $unset: { reviewNote: 1 } });
    await finish(req, res, product._id, 'PRODUCT_PUBLISHED', { before: { status }, after: { status: 'published' } });
  } catch (err) {
    next(err);
  }
});

// Approve a submitted product, or someone's proposed changes to a live one.
router.post('/:id/approve', requirePermission('products.approve'), async (req, res, next) => {
  try {
    const product = await loadScopedProduct(req, res, { lean: true });
    if (!product) return;
    const me = req.staff._id;
    const status = Product.statusOf(product);
    const now = new Date();

    if (status === 'pending_review') {
      if (sameId(product.submittedBy, me)) return res.status(403).json({ message: 'You cannot approve a product you submitted. Another approver needs to review it.' });
      if (!(await branchActive(product))) return res.status(409).json({ message: 'This product\'s branch is inactive. Move it to an active branch first.' });
      const done = await Product.updateOne({ _id: product._id, status: 'pending_review' }, { $set: { status: 'published', reviewedBy: me, reviewedAt: now }, $unset: { reviewNote: 1 } });
      if (!done.modifiedCount) return res.status(409).json({ message: 'This product changed while you were reviewing it. Reload and try again.' });
      return finish(req, res, product._id, 'PRODUCT_APPROVED', { before: { status }, after: { status: 'published' } });
    }

    if (product.pendingChanges) {
      if (sameId(product.pendingBy, me)) return res.status(403).json({ message: 'You cannot approve your own changes. Another approver needs to review them.' });
      const proposed = {};
      for (const k of PROPOSABLE) if (product.pendingChanges[k] !== undefined) proposed[k] = product.pendingChanges[k];
      for (const [k, perm] of Object.entries(FIELD_PERMISSIONS)) {
        if (proposed[k] !== undefined && !req.user.permissions.has(perm)) {
          return res.status(403).json({ message: `These changes include ${k === 'stock' ? 'stock' : 'prices'}, which you do not have permission to change.` });
        }
      }
      if (proposed.branchId !== undefined) {
        if (!mongoose.isValidObjectId(proposed.branchId)) return res.status(409).json({ message: 'The proposed branch no longer exists. Reject these changes.' });
        const branch = await Shop.findById(proposed.branchId).select('isAvailable').lean();
        if (!branch || !inScope(req.user.branchScope, branch._id)) return res.status(409).json({ message: 'The proposed branch is not one of your branches.' });
        if (branch.isAvailable === false) return res.status(409).json({ message: 'The proposed branch is inactive. Reject these changes or reactivate the branch.' });
        proposed.branchId = branch._id;
      }
      const before = Object.fromEntries(Object.keys(proposed).map((k) => [k, product[k] === undefined ? null : product[k]]));
      // Only apply the exact proposal that was reviewed: a newer one makes this a no-op.
      const done = await Product.updateOne(
        { _id: product._id, pendingAt: product.pendingAt },
        { $set: { ...proposed, reviewedBy: me, reviewedAt: now, updatedBy: product.pendingBy }, $unset: { pendingChanges: 1, pendingBy: 1, pendingAt: 1, reviewNote: 1 } },
        { runValidators: true }
      );
      if (!done.modifiedCount) return res.status(409).json({ message: 'These changes were updated while you were reviewing them. Reload and try again.' });
      return finish(req, res, product._id, 'PRODUCT_CHANGES_APPROVED', { before, after: proposed });
    }

    return res.status(409).json({ message: 'Nothing on this product is waiting for review.' });
  } catch (err) {
    if (err.name === 'ValidationError' || err.name === 'CastError') return res.status(400).json({ message: err.message });
    next(err);
  }
});

// Reject a submission or proposed changes, with a reason the author can see.
router.post('/:id/reject', requirePermission('products.approve'), async (req, res, next) => {
  try {
    const reason = reasonOf(req.body);
    if (!reason) return res.status(400).json({ message: 'Give a reason so the author knows what to fix.' });
    if (reason.length > 500) return res.status(400).json({ message: 'Keep the reason under 500 characters.' });
    const product = await loadScopedProduct(req, res, { lean: true });
    if (!product) return;
    const me = req.staff._id;
    const status = Product.statusOf(product);
    const now = new Date();

    if (status === 'pending_review') {
      if (sameId(product.submittedBy, me)) return res.status(403).json({ message: 'This is your own submission. Withdraw it instead.' });
      const done = await Product.updateOne({ _id: product._id, status: 'pending_review' }, { $set: { status: 'rejected', reviewedBy: me, reviewedAt: now, reviewNote: reason } });
      if (!done.modifiedCount) return res.status(409).json({ message: 'This product changed while you were reviewing it. Reload and try again.' });
      return finish(req, res, product._id, 'PRODUCT_REJECTED', { before: { status }, after: { status: 'rejected', reason } });
    }

    if (product.pendingChanges) {
      if (sameId(product.pendingBy, me)) return res.status(403).json({ message: 'These are your own changes. Withdraw them instead.' });
      const done = await Product.updateOne(
        { _id: product._id, pendingAt: product.pendingAt },
        { $set: { reviewedBy: me, reviewedAt: now, reviewNote: reason }, $unset: { pendingChanges: 1, pendingBy: 1, pendingAt: 1 } }
      );
      if (!done.modifiedCount) return res.status(409).json({ message: 'These changes were updated while you were reviewing them. Reload and try again.' });
      return finish(req, res, product._id, 'PRODUCT_CHANGES_REJECTED', { before: { pendingChanges: product.pendingChanges }, after: { reason } });
    }

    return res.status(409).json({ message: 'Nothing on this product is waiting for review.' });
  } catch (err) {
    next(err);
  }
});

// Take back your own submission (back to draft) or your own proposed changes.
router.post('/:id/withdraw', requirePermission('products.edit'), async (req, res, next) => {
  try {
    const product = await loadScopedProduct(req, res, { lean: true });
    if (!product) return;
    const me = req.staff._id;
    const status = Product.statusOf(product);
    if (status === 'pending_review' && sameId(product.submittedBy, me)) {
      await Product.updateOne({ _id: product._id }, { $set: { status: 'draft', updatedBy: me }, $unset: { submittedBy: 1, submittedAt: 1 } });
      return finish(req, res, product._id, 'PRODUCT_WITHDRAWN', { before: { status }, after: { status: 'draft' } });
    }
    if (product.pendingChanges && sameId(product.pendingBy, me)) {
      await Product.updateOne({ _id: product._id }, { $unset: { pendingChanges: 1, pendingBy: 1, pendingAt: 1 } });
      return finish(req, res, product._id, 'PRODUCT_WITHDRAWN', { before: { pendingChanges: product.pendingChanges }, after: { pendingChanges: null } });
    }
    return res.status(409).json({ message: 'You have nothing waiting for review on this product.' });
  } catch (err) {
    next(err);
  }
});

module.exports = router;
