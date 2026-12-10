const mongoose = require('mongoose');

// One change to a product's stock. Append-only, like the activity log: every stock change
// goes through lib/stock.js, which writes one of these, and nothing can edit or delete them.
//
// change is signed (+5 received, -2 damaged). quantityAfter is read back from the same
// atomic update that changed the stock, so the history always matches the product.
const TYPES = [
  'opening', // stock a product had when history started, or its first stock when created
  'received', // delivery from a supplier
  'returned', // customer return put back on the shelf
  'damaged', // broken or spoiled, taken off
  'removed', // other loss (theft, own use), taken off
  'correction', // count did not match; set to the counted number
  'transfer_out',
  'transfer_in',
  'sale', // held when a customer starts checkout
  'sale_released', // given back: the payment failed, was cancelled or expired
  'order_cancelled', // a paid order was cancelled before it shipped; items back on the shelf
];

const movementSchema = new mongoose.Schema(
  {
    productId: { type: mongoose.Schema.Types.ObjectId, ref: 'Product', required: true },
    productName: { type: String, default: null },
    branchId: { type: mongoose.Schema.Types.ObjectId, ref: 'Shop', default: null },
    type: { type: String, enum: TYPES, required: true },
    change: { type: Number, required: true },
    quantityBefore: { type: Number, required: true },
    quantityAfter: { type: Number, required: true },
    reason: { type: String, default: null, maxlength: 500 },
    // Staff member, or null for automatic changes (sales).
    actorId: { type: mongoose.Schema.Types.ObjectId, ref: 'User', default: null },
    actorName: { type: String, default: null },
    // Payment reference for sales, transfer id for transfers.
    reference: { type: String, default: null },
    // The other side of a transfer.
    relatedProductId: { type: mongoose.Schema.Types.ObjectId, ref: 'Product', default: null },
    relatedBranchId: { type: mongoose.Schema.Types.ObjectId, ref: 'Shop', default: null },
    at: { type: Date, default: Date.now, immutable: true },
  },
  { versionKey: false }
);

movementSchema.index({ productId: 1, at: -1 });
movementSchema.index({ branchId: 1, at: -1 });
movementSchema.index({ reference: 1 });

const refuse = function (next) {
  next(new Error('Stock history is append-only.'));
};
movementSchema.pre('save', function (next) {
  if (!this.isNew) return refuse(next);
  next();
});
for (const op of ['updateOne', 'updateMany', 'findOneAndUpdate', 'replaceOne', 'findOneAndReplace', 'deleteOne', 'deleteMany', 'findOneAndDelete']) {
  movementSchema.pre(op, { document: false, query: true }, refuse);
}
movementSchema.pre('deleteOne', { document: true, query: false }, refuse);

const InventoryMovement = mongoose.model('InventoryMovement', movementSchema);
InventoryMovement.TYPES = TYPES;
module.exports = InventoryMovement;
