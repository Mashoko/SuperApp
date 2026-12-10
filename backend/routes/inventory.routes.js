// Inventory for the admin panel (/api/admin/inventory). Stock per product for the signed-in
// person's branches, its history, adjustments with a reason, transfers between branches and
// low-stock levels. Every change goes through lib/stock.js, which keeps stock from going
// below zero and writes the history.
const crypto = require('crypto');
const express = require('express');
const mongoose = require('mongoose');
const Product = require('../models/product.model');
const Shop = require('../models/shop.model');
const Movement = require('../models/inventory_movement.model');
const { requirePermission } = require('../middleware/auth.middleware');
const { scopeFilter, inScope, branchOf } = require('../rbac/branch_scope');
const { audited } = require('../audit/audit');
const { loadScopedProduct } = require('../lib/product_access');
const stock = require('../lib/stock');

const router = express.Router();
const escapeRegex = (s) => s.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');

// Adjustments staff can make. Corrections take the counted number; the rest a quantity.
const ADJUSTMENTS = {
  received: { sign: 1, label: 'Received' },
  returned: { sign: 1, label: 'Returned by customer' },
  damaged: { sign: -1, label: 'Damaged' },
  removed: { sign: -1, label: 'Removed' },
  correction: { sign: 0, label: 'Count correction' },
};

const reasonOf = (body) => (typeof body?.reason === 'string' ? body.reason.trim() : '');
const checkReason = (reason) => {
  if (!reason) return 'Give a reason for this change.';
  if (reason.length > 500) return 'Keep the reason under 500 characters.';
  return null;
};
const isLow = (p) => p.lowStockAt != null && (p.stock || 0) <= p.lowStockAt;

const sendStockError = (res, err) => {
  if (err instanceof stock.StockError) return res.status(err.status).json({ message: err.message, available: err.available ?? undefined });
  throw err;
};

// GET / : stock for every product in this person's branches.
router.get('/', requirePermission('inventory.view'), async (req, res, next) => {
  try {
    const scope = req.user.branchScope;
    const headOffice = await Shop.headOffice();
    const and = [{ isDeleted: { $ne: true } }, scopeFilter(scope, headOffice._id)];
    if (typeof req.query.branch === 'string' && mongoose.isValidObjectId(req.query.branch)) {
      if (!inScope(scope, req.query.branch)) return res.status(404).json({ message: 'Branch not found.' });
      const id = new mongoose.Types.ObjectId(req.query.branch);
      and.push(String(id) === String(headOffice._id) ? { $or: [{ branchId: id }, { branchId: null }] } : { branchId: id });
    }
    const q = typeof req.query.q === 'string' ? req.query.q.trim().slice(0, 80) : '';
    if (q) and.push({ name: new RegExp(escapeRegex(q), 'i') });
    const filter = { $and: and.filter((f) => Object.keys(f).length) };
    const [items, branches] = await Promise.all([
      Product.find(filter).select('name stock lowStockAt unit status isAvailable branchId category').sort({ name: 1 }).limit(1000).lean(),
      Shop.find().select('name isAvailable isHeadOffice').sort({ isHeadOffice: -1, name: 1 }).lean(),
    ]);
    const names = new Map(branches.map((b) => [String(b._id), b.name]));
    let products = items.map((p) => {
      const branchId = String(p.branchId || headOffice._id);
      return {
        _id: String(p._id),
        name: p.name,
        category: p.category || null,
        stock: p.stock || 0,
        lowStockAt: p.lowStockAt ?? null,
        unit: p.unit || null,
        status: Product.statusOf(p),
        isAvailable: p.isAvailable !== false,
        branchId,
        branchName: names.get(branchId) || null,
        low: isLow(p),
      };
    });
    const counts = { total: products.length, low: products.filter((p) => p.low).length, out: products.filter((p) => p.stock === 0).length };
    if (req.query.level === 'low') products = products.filter((p) => p.low);
    else if (req.query.level === 'out') products = products.filter((p) => p.stock === 0);
    res.set('Cache-Control', 'no-store');
    res.json({
      products,
      counts,
      branches: branches
        .filter((b) => inScope(scope, b._id))
        .map((b) => ({ id: String(b._id), name: b.name, isActive: b.isAvailable !== false })),
      adjustments: Object.entries(ADJUSTMENTS).map(([key, a]) => ({ key, label: a.label, sign: a.sign })),
    });
  } catch (err) {
    next(err);
  }
});

const movementView = (m) => ({
  _id: String(m._id),
  productId: String(m.productId),
  productName: m.productName,
  branchId: m.branchId ? String(m.branchId) : null,
  type: m.type,
  change: m.change,
  quantityBefore: m.quantityBefore,
  quantityAfter: m.quantityAfter,
  reason: m.reason,
  actorName: m.actorName || null,
  reference: m.reference,
  relatedProductId: m.relatedProductId ? String(m.relatedProductId) : null,
  at: m.at,
});

// GET /history : recent stock changes across this person's branches.
router.get('/history', requirePermission('inventory.history.view'), async (req, res, next) => {
  try {
    const headOffice = await Shop.headOffice();
    const limit = Math.min(200, Math.max(1, parseInt(req.query.limit, 10) || 50));
    const page = Math.max(1, parseInt(req.query.page, 10) || 1);
    const filter = scopeFilter(req.user.branchScope, headOffice._id);
    if (typeof req.query.type === 'string' && Movement.TYPES.includes(req.query.type)) filter.type = req.query.type;
    const [items, total] = await Promise.all([
      Movement.find(filter).sort({ at: -1, _id: -1 }).skip((page - 1) * limit).limit(limit).lean(),
      Movement.countDocuments(filter),
    ]);
    res.set('Cache-Control', 'no-store');
    res.json({ items: items.map(movementView), page, limit, total, totalPages: Math.max(1, Math.ceil(total / limit)) });
  } catch (err) {
    next(err);
  }
});

// GET /:id/history : one product's stock history.
router.get('/:id/history', requirePermission('inventory.history.view'), async (req, res, next) => {
  try {
    const product = await loadScopedProduct(req, res, { lean: true });
    if (!product) return;
    const limit = Math.min(200, Math.max(1, parseInt(req.query.limit, 10) || 50));
    const page = Math.max(1, parseInt(req.query.page, 10) || 1);
    const filter = { productId: product._id };
    const [items, total] = await Promise.all([
      Movement.find(filter).sort({ at: -1, _id: -1 }).skip((page - 1) * limit).limit(limit).lean(),
      Movement.countDocuments(filter),
    ]);
    res.set('Cache-Control', 'no-store');
    res.json({
      product: { _id: String(product._id), name: product.name, stock: product.stock || 0, unit: product.unit || null },
      items: items.map(movementView),
      page,
      limit,
      total,
      totalPages: Math.max(1, Math.ceil(total / limit)),
    });
  } catch (err) {
    next(err);
  }
});

// POST /:id/adjust  { type, quantity, reason }  (for a correction, quantity is the count)
router.post('/:id/adjust', requirePermission('inventory.adjust'), async (req, res, next) => {
  try {
    const kind = ADJUSTMENTS[req.body?.type];
    if (!kind) return res.status(400).json({ message: 'Choose what happened to the stock.' });
    const reason = reasonOf(req.body);
    const bad = checkReason(reason);
    if (bad) return res.status(400).json({ message: bad });
    const quantity = Number(req.body.quantity);
    const product = await loadScopedProduct(req, res, { lean: true });
    if (!product) return;

    let result;
    try {
      const info = { type: req.body.type, reason, actor: req.staff };
      if (req.body.type === 'correction') result = await stock.setStock(product._id, quantity, info);
      else {
        if (!stock.isWholeNumber(quantity)) return res.status(400).json({ message: 'Enter a whole number of units above 0.' });
        result = await stock.changeStock(product._id, kind.sign * quantity, info);
      }
    } catch (err) {
      return sendStockError(res, err);
    }
    const m = result.movement;
    if (!(await audited(req, res, {
      action: 'STOCK_ADJUSTED',
      resourceType: 'product',
      resourceId: product._id,
      branchId: product.branchId,
      before: { stock: m.quantityBefore },
      after: { stock: m.quantityAfter, type: m.type, change: m.change },
      reason,
    }))) return;
    res.json({ product: { _id: String(product._id), stock: result.product.stock }, movement: movementView(m) });
  } catch (err) {
    next(err);
  }
});

// POST /:id/transfer  { quantity, reason, toProductId }  or  { quantity, reason, toBranchId }
// With toBranchId, a copy of the product is created at that branch to receive the stock.
router.post('/:id/transfer', requirePermission('inventory.adjust'), async (req, res, next) => {
  try {
    const reason = reasonOf(req.body);
    const bad = checkReason(reason);
    if (bad) return res.status(400).json({ message: bad });
    const quantity = Number(req.body?.quantity);
    if (!stock.isWholeNumber(quantity)) return res.status(400).json({ message: 'Enter a whole number of units above 0.' });
    const source = await loadScopedProduct(req, res, { lean: true });
    if (!source) return;
    const headOffice = await Shop.headOffice();
    const fromBranch = branchOf(source, headOffice._id);
    const scope = req.user.branchScope;

    // Where the stock goes: an existing product at another branch, or a new copy.
    let target = null;
    let toBranchId;
    if (req.body.toProductId) {
      if (!mongoose.isValidObjectId(req.body.toProductId)) return res.status(404).json({ message: 'Product to receive the stock not found.' });
      target = await Product.findOne({ _id: req.body.toProductId, isDeleted: { $ne: true } }).lean();
      if (!target || !inScope(scope, branchOf(target, headOffice._id))) return res.status(404).json({ message: 'Product to receive the stock not found.' });
      toBranchId = branchOf(target, headOffice._id);
    } else if (req.body.toBranchId) {
      if (!mongoose.isValidObjectId(req.body.toBranchId) || !inScope(scope, req.body.toBranchId)) return res.status(404).json({ message: 'Branch not found.' });
      toBranchId = String(req.body.toBranchId);
    } else {
      return res.status(400).json({ message: 'Choose where the stock goes.' });
    }
    if (toBranchId === fromBranch) return res.status(400).json({ message: 'Choose a different branch. Both sides are at the same branch.' });
    const branch = await Shop.findById(toBranchId).select('name isAvailable').lean();
    if (!branch) return res.status(404).json({ message: 'Branch not found.' });
    if (branch.isAvailable === false) return res.status(409).json({ message: `${branch.name} is inactive. Reactivate it before moving stock there.` });
    if ((source.stock || 0) < quantity) return res.status(409).json({ message: `Only ${source.stock || 0} of ${source.name} in stock.`, available: source.stock || 0 });

    let copied = false;
    if (!target) {
      // A copy keeps the listing details. It goes live straight away only when the original
      // is live and this person may publish products; otherwise it starts as a draft.
      const live = Product.isLive(source) && req.user.permissions.has('products.approve');
      const fields = {};
      for (const k of ['name', 'description', 'price', 'discountPrice', 'imageUrl', 'category', 'unit', 'lowStockAt', 'isAvailable']) {
        if (source[k] !== undefined && source[k] !== null) fields[k] = source[k];
      }
      target = (await Product.create({
        ...fields,
        stock: 0,
        branchId: toBranchId,
        status: live ? 'published' : 'draft',
        createdBy: req.staff._id,
        updatedBy: req.staff._id,
      })).toObject();
      copied = true;
    }

    const transferId = `TR-${crypto.randomBytes(6).toString('hex')}`;
    const base = { reason, actor: req.staff, reference: transferId };
    let out;
    try {
      out = await stock.changeStock(source._id, -quantity, { ...base, type: 'transfer_out', relatedProductId: target._id, relatedBranchId: toBranchId });
    } catch (err) {
      if (copied) await Product.updateOne({ _id: target._id }, { $set: { isDeleted: true } });
      return sendStockError(res, err);
    }
    let into;
    try {
      into = await stock.changeStock(target._id, quantity, { ...base, type: 'transfer_in', relatedProductId: source._id, relatedBranchId: fromBranch });
    } catch (err) {
      // The receiving product went away between the checks and now: put the stock back.
      await stock.changeStock(source._id, quantity, { ...base, type: 'transfer_in', reason: 'Transfer could not be completed', relatedProductId: target._id });
      return sendStockError(res, err);
    }

    if (copied && !(await audited(req, res, {
      action: 'PRODUCT_CREATED',
      resourceType: 'product',
      resourceId: target._id,
      branchId: toBranchId,
      after: { name: target.name, status: target.status, copiedFrom: String(source._id) },
      reason: `Copy for stock transfer ${transferId}`,
    }))) return;
    if (!(await audited(req, res, {
      action: 'STOCK_TRANSFERRED',
      resourceType: 'product',
      resourceId: source._id,
      branchId: source.branchId || headOffice._id,
      before: { from: { productId: String(source._id), stock: out.movement.quantityBefore }, to: { productId: String(target._id), stock: into.movement.quantityBefore } },
      after: { quantity, transferId, from: { stock: out.movement.quantityAfter }, to: { stock: into.movement.quantityAfter, branchId: toBranchId } },
      reason,
    }))) return;
    res.json({
      transferId,
      from: { _id: String(source._id), stock: out.product.stock },
      to: { _id: String(target._id), stock: into.product.stock, branchId: toBranchId, branchName: branch.name, created: copied, status: Product.statusOf(target) },
    });
  } catch (err) {
    next(err);
  }
});

// PATCH /:id/low-stock  { lowStockAt: number | null }
router.patch('/:id/low-stock', requirePermission('inventory.adjust'), async (req, res, next) => {
  try {
    const raw = req.body?.lowStockAt;
    const value = raw === null || raw === '' ? null : Number(raw);
    if (value !== null && !(Number.isInteger(value) && value >= 0 && value <= 1e6)) {
      return res.status(400).json({ message: 'Enter a whole number (0 or more), or leave it empty for no alert.' });
    }
    const product = await loadScopedProduct(req, res, { lean: true });
    if (!product) return;
    const update = value === null ? { $unset: { lowStockAt: 1 } } : { $set: { lowStockAt: value } };
    await Product.updateOne({ _id: product._id }, update);
    if (!(await audited(req, res, {
      action: 'LOW_STOCK_LEVEL_CHANGED',
      resourceType: 'product',
      resourceId: product._id,
      branchId: product.branchId,
      before: { lowStockAt: product.lowStockAt ?? null },
      after: { lowStockAt: value },
    }))) return;
    res.json({ _id: String(product._id), lowStockAt: value });
  } catch (err) {
    next(err);
  }
});

module.exports = router;
