// Phase 5 (inventory). Idempotent; nothing is deleted and no stock level changes.
// Gives every product that has no stock history yet one "opening" entry for the stock it
// has now, so the history of each product adds up to its current stock.
//
//   node scripts/migrate-inventory.js --dry-run   # report only
//   node scripts/migrate-inventory.js             # apply
require('dotenv').config({ path: require('path').join(__dirname, '..', '.env') });
const mongoose = require('mongoose');

const migrateInventory = async (db, { dryRun = false, log = () => {} } = {}) => {
  const products = await db.collection('products').find({}).project({ name: 1, stock: 1, branchId: 1 }).toArray();
  const withHistory = new Set((await db.collection('inventorymovements').distinct('productId')).map(String));
  const todo = products.filter((p) => !withHistory.has(String(p._id)));
  const bad = todo.filter((p) => !(Number.isInteger(p.stock) && p.stock >= 0));
  if (bad.length) {
    log(`Stopped: ${bad.length} product(s) have stock that is not a whole number of 0 or more: ${bad.map((p) => `${p.name} (${p.stock})`).join(', ')}. Fix those first.`);
    return { products: 0, blocked: bad.length };
  }
  if (!dryRun && todo.length) {
    const now = new Date();
    await db.collection('inventorymovements').insertMany(todo.map((p) => ({
      productId: p._id,
      productName: p.name,
      branchId: p.branchId || null,
      type: 'opening',
      change: p.stock,
      quantityBefore: 0,
      quantityAfter: p.stock,
      reason: 'Stock when history started',
      actorId: null,
      actorName: null,
      reference: null,
      relatedProductId: null,
      relatedBranchId: null,
      at: now,
    })));
  }
  log(`${dryRun ? '[dry run] ' : ''}${todo.length} product(s) ${dryRun ? 'would get' : 'got'} an opening stock entry${todo.length ? `: ${todo.map((p) => `${p.name} (${p.stock})`).join(', ')}` : ''}.`);
  return { products: todo.length, blocked: 0 };
};

if (require.main === module) {
  (async () => {
    await mongoose.connect(process.env.MONGO_URI);
    await migrateInventory(mongoose.connection.db, { dryRun: process.argv.includes('--dry-run'), log: (m) => process.stdout.write(`${m}\n`) });
    await mongoose.disconnect();
  })().catch((err) => {
    console.error(err.message);
    process.exit(1);
  });
}

module.exports = { migrateInventory };
