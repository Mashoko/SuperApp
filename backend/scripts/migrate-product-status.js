// Phase 4 (product reviews). Idempotent; nothing is deleted.
// Products made before reviews existed have no status. The app already treats those as
// published; this records it so the admin panel and filters show them correctly.
//
//   node scripts/migrate-product-status.js --dry-run   # report only
//   node scripts/migrate-product-status.js             # apply
require('dotenv').config({ path: require('path').join(__dirname, '..', '.env') });
const mongoose = require('mongoose');

const migrateProductStatus = async (db, { dryRun = false, log = () => {} } = {}) => {
  const noStatus = { $or: [{ status: { $exists: false } }, { status: null }] };
  const count = await db.collection('products').countDocuments(noStatus);
  if (!dryRun && count) await db.collection('products').updateMany(noStatus, { $set: { status: 'published' } });
  log(`${dryRun ? '[dry run] ' : ''}${count} product(s) ${dryRun ? 'would be' : 'were'} marked published.`);
  return { products: count };
};

if (require.main === module) {
  (async () => {
    await mongoose.connect(process.env.MONGO_URI);
    await migrateProductStatus(mongoose.connection.db, { dryRun: process.argv.includes('--dry-run'), log: (m) => process.stdout.write(`${m}\n`) });
    await mongoose.disconnect();
  })().catch((err) => {
    console.error(err.message);
    process.exit(1);
  });
}

module.exports = { migrateProductStatus };
