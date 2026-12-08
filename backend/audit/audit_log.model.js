const mongoose = require('mongoose');

// Staff activity log. Append-only: the model refuses every update and delete,
// so normal administration (and any route using this model) cannot change history.
const auditLogSchema = new mongoose.Schema(
  {
    actorId: { type: mongoose.Schema.Types.ObjectId, ref: 'User', default: null },
    actorUsername: { type: String, default: null },
    action: { type: String, required: true },
    resourceType: { type: String, required: true },
    resourceId: { type: String, default: null },
    branchId: { type: mongoose.Schema.Types.ObjectId, ref: 'Shop', default: null },
    before: { type: mongoose.Schema.Types.Mixed, default: null },
    after: { type: mongoose.Schema.Types.Mixed, default: null },
    reason: { type: String, default: null, maxlength: 1000 },
    ipAddress: { type: String, default: null },
    userAgent: { type: String, default: null, maxlength: 300 },
    timestamp: { type: Date, default: Date.now, immutable: true },
  },
  { versionKey: false, minimize: false }
);

auditLogSchema.index({ timestamp: -1 });
auditLogSchema.index({ actorId: 1, timestamp: -1 });
auditLogSchema.index({ action: 1, timestamp: -1 });
auditLogSchema.index({ resourceType: 1, resourceId: 1, timestamp: -1 });
auditLogSchema.index({ branchId: 1, timestamp: -1 });

const refuse = function (next) {
  next(new Error('The activity log is append-only.'));
};
auditLogSchema.pre('save', function (next) {
  if (!this.isNew) return refuse(next);
  next();
});
for (const op of [
  'updateOne',
  'updateMany',
  'findOneAndUpdate',
  'replaceOne',
  'findOneAndReplace',
  'deleteOne',
  'deleteMany',
  'findOneAndDelete',
]) {
  auditLogSchema.pre(op, { document: false, query: true }, refuse);
}
auditLogSchema.pre('deleteOne', { document: true, query: false }, refuse);

module.exports = mongoose.model('AuditLog', auditLogSchema);
