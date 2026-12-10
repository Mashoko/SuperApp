// The branch that fulfils an order: the products' branch when every item comes from the
// same one, otherwise the head office.
const mongoose = require('mongoose');
const Product = require('../models/product.model');
const Shop = require('../models/shop.model');

const orderBranchId = async (items) => {
  const ids = (items || [])
    .map((i) => i && i.product && (i.product._id || i.product.product_id))
    .filter((id) => id && mongoose.isValidObjectId(String(id)));
  const headOffice = await Shop.headOffice();
  if (!ids.length) return headOffice._id;
  const products = await Product.find({ _id: { $in: ids } }).select('branchId').lean();
  const branches = new Set(products.map((p) => String(p.branchId || headOffice._id)));
  return branches.size === 1 ? new mongoose.Types.ObjectId([...branches][0]) : headOffice._id;
};

module.exports = { orderBranchId };
