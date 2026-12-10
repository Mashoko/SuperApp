// Branch checks shared by every staff route that writes products.
const mongoose = require('mongoose');
const Product = require('../models/product.model');
const Shop = require('../models/shop.model');
const { inScope, branchOf } = require('../rbac/branch_scope');

// Picks and checks the branch for a product write. Returns { branch } or { status, message }.
// A missing choice means the head office for all-branch staff, or the only branch of
// someone assigned to one.
const pickProductBranch = async (req, requested) => {
    const scope = req.user.branchScope;
    let id = requested;
    if (id === undefined || id === null || id === '') {
        if (scope.all) return { branch: await Shop.headOffice() };
        if (scope.ids.size === 1) id = [...scope.ids][0];
        else return { status: 400, message: scope.ids.size ? 'Choose a branch for this product.' : 'You are not assigned to a branch. Ask the shop owner to assign you.' };
    }
    if (!mongoose.isValidObjectId(id)) return { status: 400, message: 'Choose a valid branch.' };
    const branch = await Shop.findById(id);
    if (!branch || !inScope(scope, branch._id)) return { status: 403, message: 'You can only add products to your own branches.' };
    if (branch.isAvailable === false) return { status: 409, message: 'That branch is inactive. Choose an active branch.' };
    return { branch };
};

// Loads a product the signed-in staff member may change (404 for out-of-scope ones).
const loadScopedProduct = async (req, res, { lean = false } = {}) => {
    if (!mongoose.isValidObjectId(req.params.id)) {
        res.status(404).json({ message: 'Product not found' });
        return null;
    }
    const query = Product.findById(req.params.id);
    const product = lean ? await query.lean() : await query;
    if (!product) {
        res.status(404).json({ message: 'Product not found' });
        return null;
    }
    const headOffice = await Shop.headOffice();
    if (!inScope(req.user.branchScope, branchOf(product, headOffice._id))) {
        res.status(404).json({ message: 'Product not found' });
        return null;
    }
    return product;
};

module.exports = { pickProductBranch, loadScopedProduct };
