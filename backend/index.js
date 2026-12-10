const express = require('express');
const mongoose = require('mongoose');
const cors = require('cors');
const helmet = require('helmet');
require('dotenv').config();

const app = express();
const PORT = process.env.PORT || 5000;

// Behind a reverse proxy (Render) req.ip is the proxy's address unless Express trusts
// X-Forwarded-For; without this every client shares one rate-limit bucket.
// TRUST_PROXY is the number of proxy hops; on Render it defaults to 1.
if (process.env.TRUST_PROXY) {
  app.set('trust proxy', Number(process.env.TRUST_PROXY));
} else if (process.env.RENDER) {
  app.set('trust proxy', 1);
}

// Security headers
// crossOriginResourcePolicy is relaxed so that images served from /uploads
// can be loaded by the Flutter app and admin panel from different origins.
app.use(helmet({ crossOriginResourcePolicy: { policy: 'cross-origin' } }));

// CORS — restrict to known origins
const extraOrigins = process.env.ALLOWED_ORIGINS
  ? process.env.ALLOWED_ORIGINS.split(',').map((o) => o.trim())
  : ['https://superapp-diht.onrender.com'];

app.use(cors({
  origin: ['http://localhost:3000', 'http://localhost:8080', ...extraOrigins],
  methods: ['GET', 'POST', 'PUT', 'DELETE', 'PATCH'],
  allowedHeaders: ['Content-Type', 'Authorization'],
}));

const { authLimiter } = require('./middleware/rate_limits');

app.use(express.json());

const path = require('path');
const multer = require('multer');
const fs = require('fs');
const { requirePermission, requireAnyPermission, signAdminToken } = require('./middleware/auth.middleware');
const { audited, recordAudit, diff } = require('./audit/audit');
const { mountCrudRoutes } = require('./admin/crud_routes');

// Staff roles that manage the shop: catalogue, shops, banners, vouchers, FAQs, uploads and
// order status. kyc_reviewer is deliberately left out.
const { resolveUser, getLegacyUsage } = require('./middleware/resolve_user.middleware');
const { requireKycAccess } = require('./kyc/require_kyc_access.middleware');
const crypto = require('crypto');
const { priceCheckout, checkVoucher, CheckoutError } = require('./payments/pricing');

// Ensure uploads directory exists
const uploadDir = 'uploads';
if (!fs.existsSync(uploadDir)) {
    fs.mkdirSync(uploadDir);
}

// Multer Storage Configuration
const storage = multer.diskStorage({
    destination: function (req, file, cb) {
        cb(null, 'uploads/')
    },
    filename: function (req, file, cb) {
        // Use timestamp to prevent name collisions
        const uniqueSuffix = Date.now() + '-' + Math.round(Math.random() * 1E9);
        cb(null, uniqueSuffix + path.extname(file.originalname));
    }
});

const ALLOWED_MIME_TYPES = ['image/jpeg', 'image/png', 'image/webp', 'image/gif'];

const upload = multer({
  storage: storage,
  limits: { fileSize: 5 * 1024 * 1024 }, // 5 MB
  fileFilter: function (req, file, cb) {
    if (ALLOWED_MIME_TYPES.includes(file.mimetype)) {
      cb(null, true);
    } else {
      cb(new Error('Only JPEG, PNG, WEBP and GIF images are allowed'));
    }
  },
});

// Multer instance for post media (photo/video/audio) — separate from the
// image-only `upload` above, which stays untouched for /api/upload.
const POST_MEDIA_LIMITS = {
  'image/jpeg': 5 * 1024 * 1024,
  'image/png': 5 * 1024 * 1024,
  'image/webp': 5 * 1024 * 1024,
  'image/gif': 5 * 1024 * 1024,
  'video/mp4': 50 * 1024 * 1024,
  'video/quicktime': 50 * 1024 * 1024,
  'audio/mpeg': 15 * 1024 * 1024,
  'audio/mp4': 15 * 1024 * 1024,
  'audio/wav': 15 * 1024 * 1024,
};

const postUpload = multer({
  storage: storage,
  limits: { fileSize: 50 * 1024 * 1024 }, // largest individual type limit below; per-type limits enforced in the route handler
  fileFilter: function (req, file, cb) {
    if (Object.prototype.hasOwnProperty.call(POST_MEDIA_LIMITS, file.mimetype)) {
      cb(null, true);
    } else {
      cb(new Error(`Unsupported media type: ${file.mimetype}`));
    }
  },
});

// Database Connection
mongoose.connect(process.env.MONGO_URI)
    .then(() => console.log('Successfully connected to MongoDB'))
    .catch((err) => console.error('Could not connect to MongoDB:', err));

// Serve static files from 'uploads' directory
app.use('/uploads', express.static('uploads'));

// Routes
app.post('/api/upload', requireAnyPermission('products.images.upload', 'banners.create', 'banners.edit'), upload.single('image'), async (req, res) => {
    if (!req.file) {
        return res.status(400).json({ message: 'No file uploaded.' });
    }
    // Return the full URL to the uploaded file
    // Note: Use the request host/protocol to construct URL
    // Important: For Render, this points to the ephemeral storage URL
    const protocol = req.protocol;
    const host = req.get('host');
    const fileUrl = `${protocol}://${host}/uploads/${req.file.filename}`;
    if (!(await audited(req, res, {
        action: 'IMAGE_UPLOADED',
        resourceType: 'upload',
        resourceId: req.file.filename,
        after: { file: req.file.filename, size: req.file.size, type: req.file.mimetype },
    }))) return;
    res.json({ imageUrl: fileUrl });
});

// Routes
app.get('/', (req, res) => {
    res.send('Backend is running!');
});

const Product = require('./models/product.model');
const User = require('./models/user.model');
const Category = require('./models/category.model');
const Faq = require('./models/faq.model');
const Shop = require('./models/shop.model');
const { inScope, branchOf } = require('./rbac/branch_scope');
const { orderBranchId } = require('./lib/order_branch');
const bcrypt = require('bcryptjs');

// Auth Routes
app.use('/api/app-auth', require('./routes/app_auth.routes'));
app.use('/api/kyc', require('./kyc/routes/kyc_user.routes'));
app.use('/api/notifications', require('./kyc/routes/notifications.routes'));
app.use('/api/admin/kyc', require('./kyc/routes/kyc_admin.routes'));
const { adminStaffRouter, publicStaffAuthRouter } = require('./routes/staff.routes');
app.use('/api/admin/audit', require('./routes/audit.routes'));
app.use('/api/admin/branches', require('./routes/branches.routes'));
app.use('/api/admin/products', require('./routes/admin_products.routes'));
app.use('/api/admin', adminStaffRouter);
app.use('/api/auth', publicStaffAuthRouter);
app.use('/api/payments', require('./routes/payments.routes'));
// Kept for older scripts: creates an active Catalogue editor. New accounts are
// made from the Staff page (POST /api/admin/staff), which supports roles and invitations.
app.post('/api/auth/register', authLimiter, requirePermission('staff.create', 'staff.roles.assign'), async (req, res) => {
    let user;
    try {
        const { username, password } = req.body;
        if (typeof username !== 'string' || typeof password !== 'string' || !username.trim() || !password) {
          return res.status(400).json({ message: 'Username and password are required' });
        }
        user = new User({ username: username.trim(), password, roles: ['catalogue_editor'], status: 'active', createdBy: req.staff._id });
        await user.save();
    } catch (err) {
        return res.status(400).json({ message: err.message });
    }
    if (!(await audited(req, res, { action: 'STAFF_CREATED', resourceType: 'staff', resourceId: user._id, after: { username: user.username, roles: user.roles, status: user.status } }))) return;
    res.status(201).json({ message: 'User created successfully' });
});

// Token vs legacy-fallback request counts since this process started (see docs/app-sessions.md).
app.get('/api/admin/legacy-usage', requirePermission('system.diagnostics.view'), (req, res) => {
    res.json(getLegacyUsage());
});

const LOGIN_MAX_FAILURES = 5;
const LOGIN_LOCK_MS = 15 * 60 * 1000;
const INVALID_LOGIN = { message: 'Invalid credentials' };

app.post('/api/auth/login', authLimiter, async (req, res) => {
    try {
        const { username, password } = req.body;
        if (typeof username !== 'string' || typeof password !== 'string') {
            return res.status(400).json(INVALID_LOGIN);
        }
        const user = await User.findOne({ username: username.trim() });
        if (!user) {
            await recordAudit(req, { action: 'STAFF_LOGIN_FAILED', resourceType: 'staff', actorUsername: username.trim().slice(0, 80), reason: 'unknown username' }).catch((e) => console.error('[audit] login', e.message));
            return res.status(400).json(INVALID_LOGIN);
        }

        if (user.lockedUntil && user.lockedUntil > new Date()) {
            const minutes = Math.ceil((user.lockedUntil - Date.now()) / 60000);
            return res.status(429).json({ message: `Too many failed attempts. Try again in ${minutes} minute${minutes === 1 ? '' : 's'}.` });
        }

        const isMatch = await user.comparePassword(password);
        if (!isMatch) {
            const failures = (user.failedLoginCount || 0) + 1;
            const update = failures >= LOGIN_MAX_FAILURES
                ? { failedLoginCount: 0, lockedUntil: new Date(Date.now() + LOGIN_LOCK_MS) }
                : { failedLoginCount: failures };
            await User.updateOne({ _id: user._id }, { $set: update });
            await recordAudit(req, { action: 'STAFF_LOGIN_FAILED', resourceType: 'staff', resourceId: user._id, actorId: user._id, actorUsername: user.username, reason: failures >= LOGIN_MAX_FAILURES ? 'locked after repeated failures' : 'wrong password' }).catch((e) => console.error('[audit] login', e.message));
            return res.status(400).json(INVALID_LOGIN);
        }

        if (user.status === 'disabled') {
            return res.status(403).json({ message: 'This account is disabled. Contact the shop owner.' });
        }
        if (user.status !== 'active') return res.status(400).json(INVALID_LOGIN);

        await User.updateOne({ _id: user._id }, { $set: { lastLoginAt: new Date(), failedLoginCount: 0 }, $unset: { lockedUntil: 1 } });
        const token = signAdminToken(user);
        const roles = user.effectiveRoles();
        const { permissionsForRoles } = require('./rbac/roles');
        await recordAudit(req, { action: 'STAFF_LOGIN', resourceType: 'staff', resourceId: user._id, actorId: user._id, actorUsername: user.username }).catch((e) => console.error('[audit] login', e.message));

        res.json({
            token,
            user: {
                id: user._id,
                username: user.username,
                name: user.name || null,
                role: user.role || null,
                roles,
                permissions: [...permissionsForRoles(roles)].sort(),
            },
        });
    } catch (err) {
        console.error('[login]', err.message);
        res.status(500).json({ message: 'Sign-in failed. Try again.' });
    }
});


// Get all products (with pagination)
app.get('/api/products', resolveUser({ field: 'userId', required: false }), async (req, res) => {
    try {
        const page = parseInt(req.query.page) || 1;
        const limit = parseInt(req.query.limit) || 10;
        const skip = (page - 1) * limit;

        const filter = { isDeleted: false };
        if (req.query.category && req.query.category !== 'All') {
            filter.category = req.query.category;
        }
        if (req.query.search && req.query.search.trim() !== '') {
            const escaped = req.query.search.trim().replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
            const searchRegex = new RegExp(escaped, 'i');
            filter.$or = [{ name: searchRegex }, { description: searchRegex }];
        }

        let sort = null;

        if (req.query.sort === 'trending') {
            filter.isTrending = true;
            sort = { averageRating: -1, createdAt: -1 };
        } else if (req.query.sort === 'recommended') {
            const userId = req.userId;
            let categories = [];
            let excludeIds = [];

            if (userId) {
                const wishlist = await Wishlist.findOne({ userId });
                const wishlistProductIds = wishlist
                    ? wishlist.productIds.map((id) => id.toString())
                    : [];
                const cart = await Cart.findOne({ userId });
                const cartProductIds = cart
                    ? cart.items.map((item) => item.productId.toString())
                    : [];
                excludeIds = [...new Set([...wishlistProductIds, ...cartProductIds])];

                if (wishlistProductIds.length > 0) {
                    const wishlistProducts = await Product.find({
                        _id: { $in: wishlistProductIds },
                    });
                    categories = [
                        ...new Set(wishlistProducts.map((p) => p.category).filter(Boolean)),
                    ];
                }
            }

            if (categories.length > 0) {
                filter.category = { $in: categories };
            }
            if (excludeIds.length > 0) {
                filter._id = { $nin: excludeIds };
            }
            sort =
                categories.length > 0
                    ? { averageRating: -1, createdAt: -1 }
                    : { createdAt: -1, averageRating: -1 };
        }

        const totalProducts = await Product.countDocuments(filter);
        const totalPages = Math.ceil(totalProducts / limit);

        let query = Product.find(filter);
        if (sort) query = query.sort(sort);
        const products = await query.skip(skip).limit(limit);

        res.json({
            products,
            totalPages,
            currentPage: page,
            totalProducts
        });
    } catch (err) {
        res.status(500).json({ message: err.message });
    }
});

// Create a product
// Which permission each editable product field needs, beyond products.edit.
const PRODUCT_FIELD_PERMISSIONS = {
    price: 'products.price.edit',
    discountPrice: 'products.price.edit',
    stock: 'products.stock.edit',
    isAvailable: 'products.publish',
};
const PRODUCT_FIELDS = ['name', 'description', 'price', 'imageUrl', 'category', 'stock', 'discountPrice', 'isAvailable'];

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

// A new product needs its first price and stock. Setting them is allowed with
// products.create; changing them later needs the price or stock permission.
app.post('/api/products', requirePermission('products.create'), async (req, res) => {
    const fields = {};
    for (const key of PRODUCT_FIELDS) {
        if (req.body[key] !== undefined) fields[key] = req.body[key];
    }
    if (fields.isAvailable !== undefined && !req.user.permissions.has('products.publish')) {
        return res.status(403).json({ message: 'You do not have permission to show or hide products.' });
    }
    let newProduct;
    try {
        const picked = await pickProductBranch(req, req.body.branchId);
        if (!picked.branch) return res.status(picked.status).json({ message: picked.message });
        fields.branchId = picked.branch._id;
        newProduct = await new Product(fields).save();
    } catch (err) {
        return res.status(400).json({ message: err.message });
    }
    if (!(await audited(req, res, { action: 'PRODUCT_CREATED', resourceType: 'product', resourceId: newProduct._id, branchId: newProduct.branchId, after: newProduct }))) return;
    res.status(201).json(newProduct);
});

// Update a product
app.put('/api/products/:id', requirePermission('products.edit'), async (req, res) => {
    const update = {};
    for (const key of PRODUCT_FIELDS) {
        if (req.body[key] !== undefined) update[key] = req.body[key];
    }
    let before;
    let updatedProduct;
    try {
        before = await loadScopedProduct(req, res, { lean: true });
        if (!before) return;

        // Moving a product to another branch: the target must be in scope and active.
        if (req.body.branchId !== undefined && req.body.branchId !== null && req.body.branchId !== '') {
            const headOffice = await Shop.headOffice();
            if (String(req.body.branchId) !== branchOf(before, headOffice._id)) {
                const picked = await pickProductBranch(req, req.body.branchId);
                if (!picked.branch) return res.status(picked.status).json({ message: picked.message });
                update.branchId = picked.branch._id;
            }
        }

        // Only fields that actually change need their permission: the panel
        // sends the whole form back on every save.
        for (const [key, perm] of Object.entries(PRODUCT_FIELD_PERMISSIONS)) {
            if (update[key] === undefined) continue;
            const same = JSON.stringify(update[key]) === JSON.stringify(before[key]) || Number(update[key]) === before[key];
            if (!same && !req.user.permissions.has(perm)) {
                const what = { 'products.price.edit': 'change prices', 'products.stock.edit': 'change stock', 'products.publish': 'show or hide products' }[perm];
                return res.status(403).json({ message: `You do not have permission to ${what}.` });
            }
            if (same) delete update[key];
        }

        updatedProduct = await Product.findByIdAndUpdate(req.params.id, { $set: update }, { new: true, runValidators: true });
    } catch (err) {
        return res.status(400).json({ message: err.message });
    }
    const changes = diff(before, updatedProduct);
    const changed = Object.keys(changes.after);
    let action = 'PRODUCT_UPDATED';
    if (changed.length && changed.every((k) => k === 'price' || k === 'discountPrice')) action = 'PRODUCT_PRICE_UPDATED';
    else if (changed.length && changed.every((k) => k === 'stock')) action = 'PRODUCT_STOCK_UPDATED';
    if (changed.length && changed.every((k) => k === 'branchId')) action = 'PRODUCT_BRANCH_CHANGED';
    if (changed.length && !(await audited(req, res, { action, resourceType: 'product', resourceId: updatedProduct._id, branchId: updatedProduct.branchId, ...changes }))) return;
    res.json(updatedProduct);
});

// Soft Delete a product
app.delete('/api/products/:id', requirePermission('products.delete'), async (req, res) => {
    let product;
    try {
        product = await loadScopedProduct(req, res, { lean: true });
        if (!product) return;
        await Product.updateOne({ _id: product._id }, { isDeleted: true });
    } catch (err) {
        return res.status(500).json({ message: err.message });
    }
    if (!(await audited(req, res, { action: 'PRODUCT_DELETED', resourceType: 'product', resourceId: product._id, branchId: product.branchId, before: { name: product.name, price: product.price, stock: product.stock } }))) return;
    res.json({ message: 'Product deleted' });
});

// --- Category Routes ---
// Get all categories
// Get all categories (optional filter: ?hasProducts=true)
app.get('/api/categories', async (req, res) => {
    try {
        let categories = await Category.find();

        if (req.query.hasProducts === 'true') {
            // Find distinct categories that have active products
            const activeProductCategories = await Product.distinct('category', {
                isDeleted: false,
                isAvailable: true
            });

            // Filter categories ensuring we only return those that are used
            // Note: Since Product.category stores the name string, we match by name.
            categories = categories.filter(cat => activeProductCategories.includes(cat.name));
        }

        res.json(categories);
    } catch (err) {
        res.status(500).json({ message: err.message });
    }
});

mountCrudRoutes(app, {
    path: '/api/categories', Model: Category, resourceType: 'category', action: 'CATEGORY',
    perms: { create: 'categories.create', edit: 'categories.edit', delete: 'categories.delete' },
    deletedMessage: 'Category deleted',
});

// --- FAQ Routes ---
// Get all FAQ categories
app.get('/api/faqs', async (req, res) => {
    try {
        const faqs = await Faq.find();
        res.json(faqs);
    } catch (err) {
        res.status(500).json({ message: err.message });
    }
});

mountCrudRoutes(app, {
    path: '/api/faqs', Model: Faq, resourceType: 'faq', action: 'FAQ',
    perms: { create: 'faqs.create', edit: 'faqs.edit', delete: 'faqs.delete' },
    deletedMessage: 'FAQ category deleted',
});

// --- Branch Routes ---
// Public list kept for older clients: active branches with public fields only. Staff
// manage branches through /api/admin/branches (routes/branches.routes.js).
app.get('/api/shops', async (req, res) => {
    try {
        const shops = await Shop.find({ isAvailable: { $ne: false } }).select('name location isAvailable isHeadOffice createdAt updatedAt').sort({ isHeadOffice: -1, name: 1 });
        res.json(shops);
    } catch (err) {
        res.status(500).json({ message: err.message });
    }
});

// --- Banner Routes ---
const Banner = require('./models/banner.model');

// Get active banners
app.get('/api/banners', async (req, res) => {
    try {
        const banners = await Banner.find({ isActive: true });
        res.json(banners);
    } catch (err) {
        res.status(500).json({ message: err.message });
    }
});

mountCrudRoutes(app, {
    path: '/api/banners', Model: Banner, resourceType: 'banner', action: 'BANNER',
    perms: { create: 'banners.create', edit: 'banners.edit', delete: 'banners.delete' },
    deletedMessage: 'Banner deleted',
});

// --- Voucher Routes ---
const Voucher = require('./models/voucher.model');

// Get all vouchers
// Staff only: the list holds every live discount code. Customers check one code
// at a time through POST /api/validate-voucher.
app.get('/api/vouchers', requirePermission('vouchers.view'), async (req, res) => {
    try {
        const vouchers = await Voucher.find().sort({ createdAt: -1 });
        res.json(vouchers);
    } catch (err) {
        res.status(500).json({ message: err.message });
    }
});

// Create Voucher
app.post('/api/vouchers', requirePermission('vouchers.create'), async (req, res) => {
    const fields = {};
    for (const key of ['code', 'discountType', 'value', 'expirationDate', 'usageLimit', 'isActive']) {
        if (req.body[key] !== undefined) fields[key] = req.body[key];
    }
    let newVoucher;
    try {
        newVoucher = await new Voucher(fields).save();
    } catch (err) {
        return res.status(400).json({ message: err.message });
    }
    if (!(await audited(req, res, { action: 'VOUCHER_CREATED', resourceType: 'voucher', resourceId: newVoucher._id, after: newVoucher }))) return;
    res.status(201).json(newVoucher);
});

// Validate Voucher
app.post('/api/validate-voucher', async (req, res) => {
    try {
        const { code, cart_total } = req.body;
        const subtotal = parseFloat(cart_total);

        if (!code) {
            return res.status(400).json({ message: 'Voucher code is required' });
        }

        if (!cart_total || isNaN(subtotal) || subtotal < 0) {
            return res.status(400).json({ message: 'A valid cart_total is required' });
        }

        // First, find the voucher to check existence and gather error details
        const existing = await Voucher.findOne({ code: code.toUpperCase() });

        if (!existing) {
            return res.status(404).json({ message: 'Invalid voucher code' });
        }
        if (!existing.isActive) {
            return res.status(400).json({ message: 'Voucher is inactive' });
        }
        if (new Date() > new Date(existing.expirationDate)) {
            return res.status(400).json({ message: 'Voucher has expired' });
        }
        if (existing.usageLimit !== null && existing.usedCount >= existing.usageLimit) {
            return res.status(400).json({ message: 'Voucher usage limit reached' });
        }

        // Validation only checks the voucher. Its use is counted when the order is paid
        // (payments/payment.service.js), so an abandoned checkout does not use it up.
        const { discountAmount } = await checkVoucher(existing.code, subtotal);

        res.json({
            valid: true,
            code: existing.code,
            discount_amount: discountAmount,
            message: 'Voucher applied successfully'
        });

    } catch (err) {
        res.status(500).json({ message: err.message });
    }
});
// --- Cart Routes ---
const Cart = require('./models/cart.model');

// Helper: populate cart items with product details and compute totals
async function buildCartResponse(cart) {
  const populatedItems = await Promise.all(
    (cart ? cart.items : []).map(async (item) => {
      const product = await Product.findById(item.productId);
      if (!product || product.isDeleted) return null;
      return {
        product: {
          _id: product._id,
          product_id: product._id,
          name: product.name,
          price: product.price,
          imageUrl: product.imageUrl,
          image_url: product.imageUrl,
          category: product.category,
          stock: product.stock,
          description: product.description,
          unit: 'kg',
        },
        quantity: item.quantity,
        total: product.price * item.quantity,
      };
    })
  );

  const filteredItems = populatedItems.filter((i) => i !== null);
  const total = filteredItems.reduce((sum, i) => sum + i.total, 0);

  return {
    user_id: cart ? cart.userId : '',
    items: filteredItems,
    total: parseFloat(total.toFixed(2)),
    item_count: filteredItems.length,
  };
}

// GET /api/cart  (identity from app session)
app.get('/api/cart', resolveUser({ field: 'userId' }), requireKycAccess, async (req, res) => {
  try {
    const { userId } = req;
    const cart = await Cart.findOne({ userId });
    res.json(await buildCartResponse(cart));
  } catch (err) {
    res.status(500).json({ message: err.message });
  }
});

// POST /api/cart/add  { productId, quantity }
app.post('/api/cart/add', resolveUser({ field: 'userId' }), requireKycAccess, async (req, res) => {
  try {
    const { userId } = req;
    const { productId, quantity = 1 } = req.body;
    if (!productId) return res.status(400).json({ message: 'productId required' });

    const product = await Product.findById(productId);
    if (!product || product.isDeleted) return res.status(404).json({ message: 'Product not found' });

    let cart = await Cart.findOne({ userId });
    if (!cart) cart = new Cart({ userId, items: [] });

    const existingIdx = cart.items.findIndex((i) => i.productId.toString() === productId);
    if (existingIdx !== -1) {
      cart.items[existingIdx].quantity += quantity;
    } else {
      cart.items.push({ productId, quantity });
    }

    await cart.save();
    res.json(await buildCartResponse(cart));
  } catch (err) {
    res.status(500).json({ message: err.message });
  }
});

// PUT /api/cart/update  { productId, quantity }
app.put('/api/cart/update', resolveUser({ field: 'userId' }), requireKycAccess, async (req, res) => {
  try {
    const { userId } = req;
    const { productId, quantity } = req.body;
    if (!productId || quantity === undefined) {
      return res.status(400).json({ message: 'productId and quantity required' });
    }

    const cart = await Cart.findOne({ userId });
    if (!cart) return res.status(404).json({ message: 'Cart not found' });

    const idx = cart.items.findIndex((i) => i.productId.toString() === productId);
    if (idx === -1) return res.status(404).json({ message: 'Item not in cart' });

    if (quantity <= 0) {
      cart.items.splice(idx, 1);
    } else {
      cart.items[idx].quantity = quantity;
    }

    await cart.save();
    res.json(await buildCartResponse(cart));
  } catch (err) {
    res.status(500).json({ message: err.message });
  }
});

// DELETE /api/cart/remove  { productId }
app.delete('/api/cart/remove', resolveUser({ field: 'userId' }), requireKycAccess, async (req, res) => {
  try {
    const { userId } = req;
    const { productId } = req.body ?? {};
    if (!productId) return res.status(400).json({ message: 'productId required' });

    const cart = await Cart.findOne({ userId });
    if (!cart) return res.status(404).json({ message: 'Cart not found' });

    cart.items = cart.items.filter((i) => i.productId.toString() !== productId);
    await cart.save();
    res.json(await buildCartResponse(cart));
  } catch (err) {
    res.status(500).json({ message: err.message });
  }
});

// DELETE /api/cart/clear
app.delete('/api/cart/clear', resolveUser({ field: 'userId' }), requireKycAccess, async (req, res) => {
  try {
    const { userId } = req;
    await Cart.findOneAndUpdate({ userId }, { items: [] });
    res.json({ message: 'Cart cleared' });
  } catch (err) {
    res.status(500).json({ message: err.message });
  }
});

// --- Order Routes ---
const Order = require('./models/order.model');

// POST /api/orders  { shippingAddress, discountCode }
// Creates an unpaid order priced from the server cart. Client-sent items, totals and
// payment fields are ignored: only a confirmed Paynow payment creates a paid order
// (see routes/payments.routes.js). The cart is kept, since nothing has been paid.
app.post('/api/orders', resolveUser({ field: 'userId' }), requireKycAccess, async (req, res) => {
  try {
    const { userId } = req;
    const { shippingAddress, discountCode } = req.body ?? {};

    let priced;
    try {
      priced = await priceCheckout(userId, typeof discountCode === 'string' && discountCode ? discountCode : null);
    } catch (err) {
      if (err instanceof CheckoutError) return res.status(400).json({ message: err.message });
      throw err;
    }

    const order = await Order.create({
      order_id: `order_${Date.now()}_${crypto.randomBytes(4).toString('hex')}`,
      user_id: userId,
      items: priced.items,
      shipping_address: typeof shippingAddress === 'string' ? shippingAddress.slice(0, 500) : '',
      transaction_id: null,
      payment_status: 'pending',
      total_amount: priced.total,
      discount_code: priced.discountCode,
      discount_amount: priced.discountAmount,
      status: 'pending',
      branchId: await orderBranchId(priced.items),
    });

    res.status(201).json(order);
  } catch (err) {
    res.status(500).json({ message: err.message });
  }
});

// GET /api/orders  (identity from app session)
app.get('/api/orders', resolveUser({ field: 'userId' }), requireKycAccess, async (req, res) => {
  try {
    const { userId } = req;
    const orders = await Order.find({ user_id: userId }).sort({ createdAt: -1 });
    res.json(orders);
  } catch (err) {
    res.status(500).json({ message: err.message });
  }
});

// PATCH /api/orders/:id/status  (admin)
app.patch('/api/orders/:id/status', requirePermission('orders.status.update'), async (req, res) => {
  const { status } = req.body;
  const validStatuses = ['pending', 'confirmed', 'processing', 'shipped', 'delivered', 'cancelled'];
  if (!validStatuses.includes(status)) {
    return res.status(400).json({ message: 'Invalid status' });
  }
  if (status === 'cancelled' && !req.user.permissions.has('orders.cancel')) {
    return res.status(403).json({ message: 'You do not have permission to cancel orders.' });
  }
  if (!mongoose.isValidObjectId(req.params.id)) return res.status(404).json({ message: 'Order not found' });
  let before;
  let order;
  try {
    before = await Order.findById(req.params.id).select('status branchId').lean();
    if (!before) return res.status(404).json({ message: 'Order not found' });
    const headOffice = await Shop.headOffice();
    if (!inScope(req.user.branchScope, branchOf(before, headOffice._id))) return res.status(404).json({ message: 'Order not found' });
    order = await Order.findByIdAndUpdate(req.params.id, { status }, { new: true });
  } catch (err) {
    return res.status(500).json({ message: err.message });
  }
  if (!(await audited(req, res, { action: 'ORDER_STATUS_CHANGED', resourceType: 'order', resourceId: order._id, branchId: order.branchId, before: { status: before.status }, after: { status: order.status } }))) return;
  res.json(order);
});

// --- Wishlist Routes ---
const Wishlist = require('./models/wishlist.model');

// GET /api/wishlist  (identity from app session)
app.get('/api/wishlist', resolveUser({ field: 'userId' }), requireKycAccess, async (req, res) => {
  try {
    const { userId } = req;
    const wishlist = await Wishlist.findOne({ userId });
    const productIds = wishlist ? wishlist.productIds.map((id) => id.toString()) : [];
    const products = await Product.find({ _id: { $in: productIds }, isDeleted: false });
    res.json(products);
  } catch (err) {
    res.status(500).json({ message: err.message });
  }
});

// POST /api/wishlist/add  { productId }
app.post('/api/wishlist/add', resolveUser({ field: 'userId' }), requireKycAccess, async (req, res) => {
  try {
    const { userId } = req;
    const { productId } = req.body;
    if (!productId) return res.status(400).json({ message: 'productId required' });
    await Wishlist.findOneAndUpdate(
      { userId },
      { $addToSet: { productIds: productId } },
      { upsert: true, new: true }
    );
    res.json({ message: 'Added to wishlist' });
  } catch (err) {
    res.status(500).json({ message: err.message });
  }
});

// DELETE /api/wishlist/remove/:productId  (identity from app session)
app.delete('/api/wishlist/remove/:productId', resolveUser({ field: 'userId' }), requireKycAccess, async (req, res) => {
  try {
    const { userId } = req;
    const { productId } = req.params;
    if (!mongoose.Types.ObjectId.isValid(productId)) {
      return res.status(400).json({ message: 'Invalid productId' });
    }
    await Wishlist.findOneAndUpdate({ userId }, { $pull: { productIds: productId } });
    res.json({ message: 'Removed from wishlist' });
  } catch (err) {
    res.status(500).json({ message: err.message });
  }
});

// --- Shipping Address Routes ---
const ShippingAddress = require('./models/shipping_address.model');

// GET /api/shipping-addresses  (identity from app session)
app.get('/api/shipping-addresses', resolveUser({ field: 'userId' }), requireKycAccess, async (req, res) => {
  try {
    const { userId } = req;
    const addresses = await ShippingAddress.find({ userId }).sort({ isDefault: -1, createdAt: -1 });
    res.json(addresses);
  } catch (err) {
    res.status(500).json({ message: err.message });
  }
});

// POST /api/shipping-addresses  { label, address, city, phone, isDefault }
app.post('/api/shipping-addresses', resolveUser({ field: 'userId' }), requireKycAccess, async (req, res) => {
  try {
    const { userId } = req;
    const { label, address, city, phone, isDefault } = req.body;
    if (!label || !address) {
      return res.status(400).json({ message: 'label and address are required' });
    }
    if (isDefault) {
      await ShippingAddress.updateMany({ userId }, { isDefault: false });
    }
    const addr = new ShippingAddress({ userId, label, address, city, phone, isDefault: isDefault || false });
    await addr.save();
    res.status(201).json(addr);
  } catch (err) {
    res.status(500).json({ message: err.message });
  }
});

// DELETE /api/shipping-addresses/:id  (identity from app session)
app.delete('/api/shipping-addresses/:id', resolveUser({ field: 'userId' }), requireKycAccess, async (req, res) => {
  try {
    const { userId } = req;
    if (!mongoose.Types.ObjectId.isValid(req.params.id)) {
      return res.status(400).json({ message: 'Invalid address id' });
    }
    await ShippingAddress.findOneAndDelete({ _id: req.params.id, userId });
    res.json({ message: 'Address deleted' });
  } catch (err) {
    res.status(500).json({ message: err.message });
  }
});

// --- Payments ---
// Shop payments go through Paynow: routes/payments.routes.js (mounted at /api/payments).
// The old placeholder answered "paid" without taking money; older app versions still call
// it, so it now tells them to update instead of letting them create a free order.
app.post('/api/payments/africom/superapp-pay', resolveUser({ field: 'user_id' }), requireKycAccess, (req, res) => {
  res.status(410).json({ message: 'Please update the Africom app to pay for your order.' });
});

// ── Posts ──────────────────────────────────────────────────────────────────
const Post = require('./models/post.model');

app.post('/api/posts', postUpload.single('media'), resolveUser({ field: 'authorUserId' }), requireKycAccess, async (req, res) => {
  try {
    const authorUserId = req.userId;
    const { type, caption, authorName, audioTitle, durationSeconds } = req.body;

    if (!type || !['photo', 'video', 'text', 'audio'].includes(type)) {
      return res.status(400).json({ message: 'type must be one of: photo, video, text, audio' });
    }
    if (!authorName) {
      return res.status(400).json({ message: 'authorName is required' });
    }
    if (type !== 'text' && !req.file) {
      return res.status(400).json({ message: 'media file is required for photo, video, and audio posts' });
    }

    if (req.file) {
      const perTypeLimit = POST_MEDIA_LIMITS[req.file.mimetype];
      if (req.file.size > perTypeLimit) {
        fs.unlinkSync(req.file.path);
        return res.status(400).json({
          message: `File too large for ${req.file.mimetype}. Maximum size is ${Math.round(perTypeLimit / (1024 * 1024))} MB.`,
        });
      }
    }

    const post = new Post({
      type,
      caption,
      mediaUrl: req.file ? `/uploads/${req.file.filename}` : undefined,
      audioTitle,
      durationSeconds: durationSeconds ? Number(durationSeconds) : undefined,
      authorUserId,
      authorName,
    });
    await post.save();
    res.status(201).json(post);
  } catch (err) {
    res.status(400).json({ message: err.message });
  }
});

app.get('/api/posts', async (req, res) => {
  try {
    const page = parseInt(req.query.page) || 1;
    const limit = parseInt(req.query.limit) || 10;
    const skip = (page - 1) * limit;

    const filter = { isDeleted: false };

    const totalPosts = await Post.countDocuments(filter);
    const totalPages = Math.ceil(totalPosts / limit);

    const posts = await Post.find(filter)
      .sort({ createdAt: -1 })
      .skip(skip)
      .limit(limit);

    res.json({ posts, totalPages, currentPage: page, totalPosts });
  } catch (err) {
    res.status(500).json({ message: err.message });
  }
});

app.post('/api/posts/:id/like', resolveUser({ field: 'userId' }), requireKycAccess, async (req, res) => {
  try {
    const { userId } = req;
    if (!mongoose.Types.ObjectId.isValid(req.params.id)) {
      return res.status(404).json({ message: 'Post not found' });
    }

    // Atomic find-then-save (read likedBy, mutate in JS, write the whole
    // array back) has a lost-update race under concurrent likes on the same
    // post: two concurrent requests can both read the same "before" array
    // and one write can silently clobber the other. This codebase already
    // has an atomic pattern for the same class of operation (see
    // /api/wishlist/add's $addToSet and /api/wishlist/remove's $pull) --
    // reused here as two atomic attempts (add if absent, else remove if
    // present) so every mutation is a single atomic MongoDB operation, not
    // a read-modify-write cycle.
    let post = await Post.findOneAndUpdate(
      { _id: req.params.id, isDeleted: false, likedBy: { $ne: userId } },
      { $addToSet: { likedBy: userId } },
      { new: true }
    );

    let liked = true;
    if (!post) {
      post = await Post.findOneAndUpdate(
        { _id: req.params.id, isDeleted: false, likedBy: userId },
        { $pull: { likedBy: userId } },
        { new: true }
      );
      liked = false;
    }

    if (!post) {
      return res.status(404).json({ message: 'Post not found' });
    }

    res.json({ liked, likeCount: post.likedBy.length });
  } catch (err) {
    res.status(500).json({ message: err.message });
  }
});

app.delete('/api/posts/:id', resolveUser({ field: 'authorUserId' }), requireKycAccess, async (req, res) => {
  try {
    const authorUserId = req.userId;
    if (!mongoose.Types.ObjectId.isValid(req.params.id)) {
      return res.status(404).json({ message: 'Post not found' });
    }

    const post = await Post.findOne({ _id: req.params.id, isDeleted: false });
    if (!post) {
      return res.status(404).json({ message: 'Post not found' });
    }

    if (post.authorUserId !== authorUserId) {
      return res.status(403).json({ message: 'Only the author can delete this post' });
    }

    post.isDeleted = true;
    await post.save();

    res.json({ message: 'Post deleted' });
  } catch (err) {
    res.status(500).json({ message: err.message });
  }
});

// Global error handler — catches Multer rejections and other middleware errors
app.use((err, req, res, next) => {
  if (err.code === 'LIMIT_FILE_SIZE') {
    return res.status(413).json({ message: 'File too large.' });
  }
  if (err.message && (err.message.includes('Only JPEG') || err.message.includes('Unsupported media type'))) {
    return res.status(415).json({ message: err.message });
  }
  // Body-parser errors carry the raw request body (err.body), which can hold ID numbers
  // or passwords. Never log the error object, its body or its message.
  if (err.type === 'entity.parse.failed') {
    return res.status(400).json({ message: 'Invalid request body.' });
  }
  if (err.type && err.status >= 400 && err.status < 500) {
    return res.status(err.status).json({ message: 'Invalid request body.' });
  }
  console.error('Unhandled error:', err.name, err.code, err.type);
  res.status(500).json({ message: 'Internal server error' });
});

if (require.main === module) {
  // HOST=127.0.0.1 keeps the port private when a reverse proxy (nginx) sits in
  // front. Unset, Node listens on every interface, as Render needs.
  const HOST = process.env.HOST;
  const onListen = () => console.log(`Server is running on ${HOST || '*'}:${PORT}`);
  if (HOST) app.listen(PORT, HOST, onListen);
  else app.listen(PORT, onListen);
  // The KYC reminder job never starts under tests (require.main is not this file there).
  const { kycKeyAvailable } = require('./kyc/crypto');
  if (process.env.KYC_JOB_ENABLED !== 'false' && kycKeyAvailable()) {
    require('./kyc/job').startKycJob();
  }
  if (process.env.PAYMENT_JOB_ENABLED !== 'false' && require('./payments/paynow.client').isConfigured()) {
    require('./payments/payment.service').startPaymentJob();
  }
}

module.exports = app;
