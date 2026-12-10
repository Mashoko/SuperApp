// Which branches a staff member can work in. Owners and accounts with allBranches see
// every branch; everyone else sees only their assignedBranches. Records with no branch
// belong to the head office.
const mongoose = require('mongoose');
const { OWNER_ROLE } = require('./roles');

const branchScope = (staff, roles) => {
  if ((roles || []).includes(OWNER_ROLE) || (staff && staff.allBranches)) return { all: true, ids: new Set() };
  return { all: false, ids: new Set(((staff && staff.assignedBranches) || []).map(String)) };
};

const inScope = (scope, branchId) => !!scope && (scope.all || (branchId != null && scope.ids.has(String(branchId))));

// Mongo filter limiting a query to the scope. headOfficeId lets records without a
// branch count as head office records.
const scopeFilter = (scope, headOfficeId, field = 'branchId') => {
  if (scope.all) return {};
  const ids = [...scope.ids].filter((id) => mongoose.isValidObjectId(id)).map((id) => new mongoose.Types.ObjectId(id));
  const or = [{ [field]: { $in: ids } }];
  if (headOfficeId && scope.ids.has(String(headOfficeId))) or.push({ [field]: null });
  return { $or: or };
};

// The branch a record belongs to, treating "no branch" as the head office.
const branchOf = (record, headOfficeId) => (record && record.branchId ? String(record.branchId) : headOfficeId ? String(headOfficeId) : null);

module.exports = { branchScope, inScope, scopeFilter, branchOf };
