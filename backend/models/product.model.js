const mongoose = require('mongoose');

// How a product is sold. Optional: products without one show no unit in the app,
// rather than a guessed one.
const UNITS = ['each', 'kg', 'g', 'litre', 'ml', 'pack', 'box', 'bottle', 'dozen', 'pair', 'bunch', 'metre'];

const productSchema = new mongoose.Schema({
    name: {
        type: String,
        required: true,
    },
    description: {
        type: String,
        required: false,
    },
    price: {
        type: Number,
        required: true,
    },
    imageUrl: {
        type: String,
        required: false,
    },
    category: {
        type: String,
        required: false,
    },
    // Changed only through lib/stock.js after the product is created, so every change
    // has a history entry. Whole units, never below zero.
    stock: {
        type: Number,
        default: 0,
        min: [0, 'Stock cannot be negative.'],
        validate: { validator: Number.isInteger, message: 'Stock must be a whole number.' },
    },
    // Optional: the Inventory page flags the product as low when stock is at or below this.
    lowStockAt: {
        type: Number,
        min: 0,
        validate: { validator: (v) => v == null || Number.isInteger(v), message: 'Use a whole number.' },
    },
    discountPrice: {
        type: Number,
        required: false
    },
    unit: {
        type: String,
        enum: { values: UNITS, message: 'Choose a unit from the list.' },
        required: false,
    },
    isAvailable: {
        type: Boolean,
        default: true
    },
    averageRating: {
        type: Number,
        default: 0,
        min: 0,
        max: 5
    },
    reviewCount: {
        type: Number,
        default: 0
    },
    isTrending: {
        type: Boolean,
        default: false
    },
    storeName: {
        type: String,
        required: false
    },
    verifiedSeller: {
        type: Boolean,
        default: false
    },
    deliveryAvailable: {
        type: Boolean,
        default: false
    },
    // Branch that owns the product. Missing means the head office.
    branchId: {
        type: mongoose.Schema.Types.ObjectId,
        ref: 'Shop',
        index: true,
    },
    // Review workflow. Missing status means published (products made before reviews).
    status: {
        type: String,
        enum: ['draft', 'pending_review', 'published', 'rejected'],
    },
    // Edits to a published product by someone who cannot approve them wait here; the
    // live fields stay as they are until an approver accepts the changes.
    pendingChanges: { type: mongoose.Schema.Types.Mixed },
    pendingBy: { type: mongoose.Schema.Types.ObjectId, ref: 'User' },
    pendingAt: Date,
    submittedBy: { type: mongoose.Schema.Types.ObjectId, ref: 'User' },
    submittedAt: Date,
    reviewedBy: { type: mongoose.Schema.Types.ObjectId, ref: 'User' },
    reviewedAt: Date,
    reviewNote: { type: String, maxlength: 500 },
    createdBy: { type: mongoose.Schema.Types.ObjectId, ref: 'User' },
    updatedBy: { type: mongoose.Schema.Types.ObjectId, ref: 'User' },
    isDeleted: {
        type: Boolean,
        default: false
    },
    createdAt: {
        type: Date,
        default: Date.now,
    },
});

productSchema.index({ status: 1 });

// Review details are for staff only: the app gets the product without them. The admin
// panel reads products through lean queries, which skip this.
const INTERNAL = ['status', 'pendingChanges', 'pendingBy', 'pendingAt', 'submittedBy', 'submittedAt', 'reviewedBy', 'reviewedAt', 'reviewNote', 'createdBy', 'updatedBy'];
productSchema.set('toJSON', {
    transform: (doc, ret) => {
        for (const key of INTERNAL) delete ret[key];
        return ret;
    },
});

const Product = mongoose.model('Product', productSchema);
Product.UNITS = UNITS;

// What the app may show or sell: not deleted, and published (or older than reviews).
Product.LIVE_FILTER = { isDeleted: { $ne: true }, status: { $in: ['published', null] } };
Product.isLive = (p) => !!p && !p.isDeleted && (p.status == null || p.status === 'published');
Product.statusOf = (p) => (p && p.status) || 'published';

module.exports = Product;
