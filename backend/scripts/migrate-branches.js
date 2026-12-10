// Phase 3 (branches). Idempotent; nothing is deleted.
//   1. Makes sure a head office branch exists.
//   2. Gives products and orders that have no branch the head office.
//   3. Keeps today's access for existing non-owner staff with no branches by marking
//      them "all branches". The owner can narrow this later on the Staff page.
//
//   node scripts/migrate-branches.js --dry-run   # report only
//   node scripts/migrate-branches.js             # apply
require('dotenv').config({ path: require('path').join(__dirname, '..', '.env') });
const mongoose = require('mongoose');

const migrateBranches = async (db, { dryRun = false, log = () => {} } = {}) => {
  const shops = db.collection('shops');
  const report = {};

  let headOffice = await shops.findOne({ isHeadOffice: true });
  report.headOffice = headOffice ? 'exists' : 'created';
  if (!headOffice && !dryRun) {
    const now = new Date();
    const { insertedId } = await shops.insertOne({ name: 'Head office', location: 'Not set yet', isAvailable: true, isHeadOffice: true, createdAt: now, updatedAt: now });
    headOffice = { _id: insertedId };
  }

  const noBranch = { $or: [{ branchId: { $exists: false } }, { branchId: null }] };
  report.products = await db.collection('products').countDocuments(noBranch);
  report.orders = await db.collection('orders').countDocuments(noBranch);

  const staffFilter = {
    roles: { $not: { $elemMatch: { $eq: 'owner' } } },
    allBranches: { $ne: true },
    $or: [{ assignedBranches: { $exists: false } }, { assignedBranches: { $size: 0 } }],
  };
  const staff = await db.collection('users').find(staffFilter).project({ username: 1 }).toArray();
  report.staff = staff.map((u) => u.username);

  if (!dryRun) {
    await db.collection('products').updateMany(noBranch, { $set: { branchId: headOffice._id } });
    await db.collection('orders').updateMany(noBranch, { $set: { branchId: headOffice._id } });
    if (staff.length) await db.collection('users').updateMany({ _id: { $in: staff.map((u) => u._id) } }, { $set: { allBranches: true } });
  }

  const verb = dryRun ? 'would be' : 'were';
  log(`${dryRun ? '[dry run] ' : ''}Head office: ${report.headOffice === 'exists' ? 'already exists' : dryRun ? 'would be created' : 'created'}`);
  log(`${report.products} product(s) and ${report.orders} order(s) ${verb} given the head office.`);
  log(`${report.staff.length} staff account(s) ${verb} set to all branches${report.staff.length ? `: ${report.staff.join(', ')}` : ''}.`);
  return report;
};

if (require.main === module) {
  (async () => {
    await mongoose.connect(process.env.MONGO_URI);
    await migrateBranches(mongoose.connection.db, { dryRun: process.argv.includes('--dry-run'), log: (m) => process.stdout.write(`${m}\n`) });
    await mongoose.disconnect();
  })().catch((err) => {
    console.error(err.message);
    process.exit(1);
  });
}

module.exports = { migrateBranches };
