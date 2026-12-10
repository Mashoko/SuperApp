// Products for the admin panel (/api/admin/products): only the signed-in person's
// branches, including hidden products, with the branch name. The app keeps using the
// public /api/products list.
const express = require('express');
const mongoose = require('mongoose');
const Product = require('../models/product.model');
const Shop = require('../models/shop.model');
const { requirePermission } = require('../middleware/auth.middleware');
const { scopeFilter, inScope } = require('../rbac/branch_scope');

const router = express.Router();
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
    const q = typeof req.query.q === 'string' ? req.query.q.trim().slice(0, 80) : '';
    if (q) {
      const rx = new RegExp(escapeRegex(q), 'i');
      and.push({ $or: [{ name: rx }, { category: rx }] });
    }
    const filter = { $and: and.filter((f) => Object.keys(f).length) };
    const [items, total, branches] = await Promise.all([
      Product.find(filter).sort({ createdAt: -1 }).skip((page - 1) * limit).limit(limit).lean(),
      Product.countDocuments(filter),
      Shop.find().select('name isAvailable isHeadOffice').sort({ isHeadOffice: -1, name: 1 }).lean(),
    ]);
    const names = new Map(branches.map((b) => [String(b._id), b.name]));
    res.set('Cache-Control', 'no-store');
    res.json({
      products: items.map((p) => {
        const branchId = String(p.branchId || headOffice._id);
        return { ...p, branchId, branchName: names.get(branchId) || null };
      }),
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

module.exports = router;
