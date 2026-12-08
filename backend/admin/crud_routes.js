const mongoose = require('mongoose');
const { requirePermission } = require('../middleware/auth.middleware');
const { audited, diff } = require('../audit/audit');

// Fields a client may never set directly (mass assignment).
const PROTECTED = new Set(['_id', '__v', 'createdAt', 'updatedAt']);
const cleanBody = (body) => {
  const out = {};
  for (const [k, v] of Object.entries(body || {})) {
    if (!PROTECTED.has(k) && !k.startsWith('$')) out[k] = v;
  }
  return out;
};

// Create / update / delete routes for a simple admin collection, with a
// permission per action and an activity-log entry per change. Responses keep
// the shapes the panel and app already use.
const mountCrudRoutes = (app, { path, Model, resourceType, action, perms, deletedMessage }) => {
  app.post(path, requirePermission(perms.create), async (req, res) => {
    let saved;
    try {
      saved = await new Model(cleanBody(req.body)).save();
    } catch (err) {
      return res.status(400).json({ message: err.message });
    }
    if (!(await audited(req, res, { action: `${action}_CREATED`, resourceType, resourceId: saved._id, after: saved }))) return;
    res.status(201).json(saved);
  });

  app.put(`${path}/:id`, requirePermission(perms.edit), async (req, res) => {
    if (!mongoose.isValidObjectId(req.params.id)) return res.status(404).json({ message: 'Not found' });
    let before;
    let updated;
    try {
      before = await Model.findById(req.params.id).lean();
      if (!before) return res.status(404).json({ message: 'Not found' });
      updated = await Model.findByIdAndUpdate(req.params.id, cleanBody(req.body), { new: true, runValidators: true });
    } catch (err) {
      return res.status(400).json({ message: err.message });
    }
    const changes = diff(before, updated);
    if (!(await audited(req, res, { action: `${action}_UPDATED`, resourceType, resourceId: updated._id, ...changes }))) return;
    res.json(updated);
  });

  app.delete(`${path}/:id`, requirePermission(perms.delete), async (req, res) => {
    if (!mongoose.isValidObjectId(req.params.id)) return res.status(404).json({ message: 'Not found' });
    let removed;
    try {
      removed = await Model.findByIdAndDelete(req.params.id);
    } catch (err) {
      return res.status(500).json({ message: err.message });
    }
    if (!removed) return res.status(404).json({ message: 'Not found' });
    if (!(await audited(req, res, { action: `${action}_DELETED`, resourceType, resourceId: removed._id, before: removed }))) return;
    res.json({ message: deletedMessage });
  });
};

module.exports = { mountCrudRoutes, cleanBody };
