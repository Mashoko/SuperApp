// Gives every staff account the new multi-role fields, from its old single role:
//   super_admin -> owner, shop_manager -> shop_manager, staff -> catalogue_editor,
//   kyc_reviewer -> kyc_reviewer
// Idempotent: accounts that already have roles are left alone. Nothing is
// deleted; the old `role` field stays, so older code keeps working (rollback).
//
//   node scripts/migrate-staff-roles.js --dry-run   # report only
//   node scripts/migrate-staff-roles.js             # apply
require('dotenv').config({ path: require('path').join(__dirname, '..', '.env') });
const mongoose = require('mongoose');
const { LEGACY_ROLE_MAP } = require('../rbac/roles');

const migrateStaffRoles = async (db, { dryRun = false, log = () => {} } = {}) => {
  const users = db.collection('users');
  const pending = await users
    .find({ $or: [{ roles: { $exists: false } }, { roles: { $size: 0 } }, { status: { $exists: false } }] })
    .project({ username: 1, role: 1, roles: 1, status: 1 })
    .toArray();
  const report = [];
  for (const u of pending) {
    const set = {};
    if (!Array.isArray(u.roles) || u.roles.length === 0) {
      const mapped = LEGACY_ROLE_MAP[u.role];
      if (!mapped) {
        report.push({ username: u.username, from: u.role ?? null, to: null, note: 'no known role; left without access' });
        continue;
      }
      set.roles = [mapped];
    }
    if (!u.status) set.status = 'active';
    if (u.tokenVersion === undefined) set.tokenVersion = 0;
    report.push({ username: u.username, from: u.role ?? null, to: set.roles ?? u.roles, status: set.status ?? u.status });
    if (!dryRun) await users.updateOne({ _id: u._id }, { $set: set });
  }
  for (const r of report) log(`${dryRun ? '[dry run] ' : ''}${r.username}: ${r.from} -> ${JSON.stringify(r.to)}${r.note ? ` (${r.note})` : ''}`);
  log(`${report.length} account(s) ${dryRun ? 'would be' : 'were'} updated.`);
  return report;
};

if (require.main === module) {
  (async () => {
    await mongoose.connect(process.env.MONGO_URI);
    await migrateStaffRoles(mongoose.connection.db, { dryRun: process.argv.includes('--dry-run'), log: (m) => process.stdout.write(`${m}\n`) });
    await mongoose.disconnect();
  })().catch((err) => {
    console.error(err.message);
    process.exit(1);
  });
}

module.exports = { migrateStaffRoles };
