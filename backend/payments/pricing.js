const Cart = require('../models/cart.model');
const Product = require('../models/product.model');
const Voucher = require('../models/voucher.model');

// A checkout problem the customer can fix; message is safe to show.
class CheckoutError extends Error {
  constructor(message) {
    super(message);
    this.name = 'CheckoutError';
  }
}

const round2 = (n) => Math.round(n * 100) / 100;

// Prices the user's server-side cart from current product prices (the same price the cart
// shows). Throws CheckoutError for an empty cart or an unavailable product.
const priceCart = async (userId) => {
  const cart = await Cart.findOne({ userId });
  const lines = cart ? cart.items : [];
  const items = [];
  for (const line of lines) {
    const product = await Product.findById(line.productId);
    // Deleted, draft or unapproved products can't be bought; they drop out of the order.
    if (!Product.isLive(product)) continue;
    if (product.isAvailable === false) {
      throw new CheckoutError(`${product.name} is no longer available. Remove it from your cart to continue.`);
    }
    items.push({
      product: {
        _id: product._id,
        product_id: product._id,
        name: product.name,
        price: product.price,
        imageUrl: product.imageUrl,
        image_url: product.imageUrl,
        category: product.category,
      },
      quantity: line.quantity,
      total: round2(product.price * line.quantity),
    });
  }
  if (items.length === 0) throw new CheckoutError('Your cart is empty.');
  const subtotal = round2(items.reduce((sum, i) => sum + i.total, 0));
  return { items, subtotal };
};

// Checks a voucher against a subtotal without using it up. Resolves to
// { code, discountAmount }. Throws CheckoutError with the reason.
const checkVoucher = async (code, subtotal) => {
  const voucher = await Voucher.findOne({ code: String(code).toUpperCase() });
  if (!voucher) throw new CheckoutError('Invalid voucher code');
  if (!voucher.isActive) throw new CheckoutError('Voucher is inactive');
  if (new Date() > new Date(voucher.expirationDate)) throw new CheckoutError('Voucher has expired');
  if (voucher.usageLimit !== null && voucher.usedCount >= voucher.usageLimit) {
    throw new CheckoutError('Voucher usage limit reached');
  }
  let discount = voucher.discountType === 'PERCENTAGE' ? subtotal * (voucher.value / 100) : voucher.value;
  if (discount > subtotal) discount = subtotal;
  return { code: voucher.code, discountAmount: round2(discount) };
};

// Server-side price of the cart with an optional voucher.
const priceCheckout = async (userId, discountCode) => {
  const { items, subtotal } = await priceCart(userId);
  let discount = { code: null, discountAmount: 0 };
  if (discountCode) discount = await checkVoucher(discountCode, subtotal);
  return {
    items,
    subtotal,
    discountCode: discount.code,
    discountAmount: discount.discountAmount,
    total: round2(subtotal - discount.discountAmount),
  };
};

module.exports = { priceCart, checkVoucher, priceCheckout, CheckoutError, round2 };
