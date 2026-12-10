// Every stock change goes through here. Each change is one atomic update on the product
// (stock can never go below zero, even with two checkouts at the same moment), followed by
// one history entry built from the value that update returned.
//
// MongoDB here is standalone (no transactions), so a change that touches two products
// (transfers, multi-item checkouts) undoes the first step if the second one fails.
const Product = require('../models/product.model');
const Movement = require('../models/inventory_movement.model');

class StockError extends Error {
  constructor(message, { status = 409, available = null } = {}) {
    super(message);
    this.name = 'StockError';
    this.status = status;
    this.available = available;
  }
}

const actorFields = (actor) => (actor ? { actorId: actor._id, actorName: actor.name || actor.username || null } : {});

const record = (product, { type, change, reason, actor, reference, relatedProductId, relatedBranchId }) =>
  Movement.create({
    productId: product._id,
    productName: product.name,
    branchId: product.branchId || null,
    type,
    change,
    quantityBefore: product.stock - change,
    quantityAfter: product.stock,
    reason: reason || null,
    reference: reference || null,
    relatedProductId: relatedProductId || null,
    relatedBranchId: relatedBranchId || null,
    ...actorFields(actor),
  });

const isWholeNumber = (n) => Number.isInteger(n) && n > 0 && n <= 1e6;

// Adds (change > 0) or takes off (change < 0) stock. Taking off more than there is fails
// with a StockError saying how many are left; nothing changes in that case.
const changeStock = async (productId, change, info) => {
  if (!Number.isInteger(change) || change === 0 || Math.abs(change) > 1e6) {
    throw new StockError('Enter a whole number of units.', { status: 400 });
  }
  const filter = { _id: productId, isDeleted: { $ne: true } };
  if (change < 0) filter.stock = { $gte: -change };
  const product = await Product.findOneAndUpdate(filter, { $inc: { stock: change } }, { new: true }).lean();
  if (!product) {
    const current = await Product.findById(productId).select('stock name isDeleted').lean();
    if (!current || current.isDeleted) throw new StockError('Product not found.', { status: 404 });
    throw new StockError(`Only ${current.stock || 0} of ${current.name} in stock.`, { available: current.stock || 0 });
  }
  const movement = await record(product, { ...info, change });
  return { product, movement };
};

// Sets stock to a counted number. Compare-and-set, so a sale landing between the read and
// the write is never overwritten: it retries with the new value.
const setStock = async (productId, counted, info) => {
  if (!Number.isInteger(counted) || counted < 0 || counted > 1e6) {
    throw new StockError('Enter the counted number of units (0 or more).', { status: 400 });
  }
  for (let attempt = 0; attempt < 5; attempt += 1) {
    const current = await Product.findOne({ _id: productId, isDeleted: { $ne: true } }).select('stock').lean();
    if (!current) throw new StockError('Product not found.', { status: 404 });
    const before = current.stock || 0;
    if (before === counted) throw new StockError(`Stock is already ${counted}.`, { status: 400 });
    const product = await Product.findOneAndUpdate(
      { _id: productId, stock: current.stock },
      { $set: { stock: counted } },
      { new: true }
    ).lean();
    if (product) {
      const movement = await record(product, { ...info, type: 'correction', change: counted - before });
      return { product, movement };
    }
  }
  throw new StockError('Stock is changing right now. Try again in a moment.');
};

// --- Checkout holds -----------------------------------------------------------------
// Lines are { productId, quantity }. Each line taken is saved on the payment straight away
// (stock_lines), so a release gives back exactly what was taken, even after a crash.

const linesOf = (items) => {
  const byId = new Map();
  for (const item of items || []) {
    const id = String(item.product?._id || item.product?.product_id || '');
    if (!id || !(item.quantity > 0)) continue;
    byId.set(id, (byId.get(id) || 0) + item.quantity);
  }
  return [...byId].map(([productId, quantity]) => ({ productId, quantity }));
};

const giveBack = async (Payment, payment, lines, why) => {
  for (const line of lines) {
    await changeStock(line.productId, line.quantity, { type: 'sale_released', reason: why, reference: payment.reference }).catch(() => {});
  }
};

// Holds stock for a new checkout. On a shortage, gives back what it took and throws.
const holdForPayment = async (Payment, payment) => {
  const taken = [];
  try {
    for (const line of linesOf(payment.items)) {
      await changeStock(line.productId, -line.quantity, { type: 'sale', reason: 'Checkout started', reference: payment.reference });
      taken.push(line);
      await Payment.updateOne({ _id: payment._id }, { $push: { stock_lines: line } });
    }
  } catch (err) {
    if (taken.length) {
      await Payment.updateOne({ _id: payment._id }, { $set: { stock_released: true } });
      await giveBack(Payment, payment, taken, 'Checkout could not hold every item');
    }
    throw err;
  }
};

// Gives held stock back once, when a payment ends without being paid.
const releaseForPayment = async (Payment, payment, why) => {
  const claimed = await Payment.findOneAndUpdate(
    { _id: payment._id, status: { $ne: 'paid' }, 'stock_lines.0': { $exists: true }, stock_released: { $ne: true } },
    { $set: { stock_released: true } },
    { new: true }
  );
  if (!claimed) return;
  await giveBack(Payment, claimed, claimed.stock_lines, why);
};

// A payment confirmed after its stock was given back (Paynow can confirm late). Takes the
// stock again; whatever is no longer there is returned as a shortage for staff to resolve.
const retakeForLatePayment = async (Payment, payment) => {
  const claimed = await Payment.findOneAndUpdate(
    { _id: payment._id, stock_released: true, stock_retaken: { $ne: true } },
    { $set: { stock_retaken: true } },
    { new: true }
  );
  if (!claimed) return [];
  const shortages = [];
  for (const line of claimed.stock_lines || []) {
    try {
      await changeStock(line.productId, -line.quantity, { type: 'sale', reason: 'Payment confirmed after it had expired', reference: payment.reference });
    } catch (err) {
      shortages.push({ productId: line.productId, quantity: line.quantity, available: err.available ?? 0 });
    }
  }
  return shortages;
};

module.exports = { StockError, changeStock, setStock, holdForPayment, releaseForPayment, retakeForLatePayment, linesOf, isWholeNumber, record };
