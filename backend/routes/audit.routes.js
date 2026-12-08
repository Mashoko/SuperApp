const express = require('express');
const mongoose = require('mongoose');
const { requirePermission } = require('../middleware/auth.middleware');
const { AuditLog } = require('../audit/audit');

const router = express.Router();
const wrap = (fn) => (req, res, next) => Promise.resolve(fn(req, res, next)).catch(next);

const ACTION = /^[A-Z_]{3,60}$/;
const RESOURCE = /^[a-z_]{2,40}$/;

const parseDate = (value, endOfDay) => {
  if (typeof value !== 'string' || !/^\d{4}-\d{2}-\d{2}$/.test(value)) return null;
  const d = new Date(`${value}T${endOfDay ? '23:59:59.999' : '00:00:00.000'}Z`);
  return Number.isNaN(d.getTime()) ? null : d;
};

// GET /api/admin/audit?actor=&action=&resourceType=&resourceId=&branch=&from=YYYY-MM-DD&to=YYYY-MM-DD&page=&limit=
router.get(
  '/',
  requirePermission('audit.view'),
  wrap(async (req, res) => {
    const page = Math.max(1, parseInt(req.query.page, 10) || 1);
    const limit = Math.min(100, Math.max(1, parseInt(req.query.limit, 10) || 50));
    const filter = {};
    if (mongoose.isValidObjectId(req.query.actor)) filter.actorId = new mongoose.Types.ObjectId(String(req.query.actor));
    if (typeof req.query.action === 'string' && ACTION.test(req.query.action)) filter.action = req.query.action;
    if (typeof req.query.resourceType === 'string' && RESOURCE.test(req.query.resourceType)) filter.resourceType = req.query.resourceType;
    if (typeof req.query.resourceId === 'string' && req.query.resourceId.length <= 64) filter.resourceId = req.query.resourceId;
    if (mongoose.isValidObjectId(req.query.branch)) filter.branchId = new mongoose.Types.ObjectId(String(req.query.branch));
    const from = parseDate(req.query.from, false);
    const to = parseDate(req.query.to, true);
    if (from || to) filter.timestamp = { ...(from && { $gte: from }), ...(to && { $lte: to }) };

    const [items, total] = await Promise.all([
      AuditLog.find(filter).sort({ timestamp: -1, _id: -1 }).skip((page - 1) * limit).limit(limit).lean(),
      AuditLog.countDocuments(filter),
    ]);
    res.set('Cache-Control', 'no-store');
    res.json({ items, page, limit, total, totalPages: Math.max(1, Math.ceil(total / limit)) });
  })
);

// Values for the filter menus, taken from what is actually in the log.
router.get(
  '/facets',
  requirePermission('audit.view'),
  wrap(async (req, res) => {
    const [actions, resourceTypes, actors] = await Promise.all([
      AuditLog.distinct('action'),
      AuditLog.distinct('resourceType'),
      AuditLog.aggregate([
        { $match: { actorId: { $ne: null } } },
        { $group: { _id: '$actorId', username: { $last: '$actorUsername' } } },
        { $sort: { username: 1 } },
        { $limit: 500 },
      ]),
    ]);
    res.set('Cache-Control', 'no-store');
    res.json({
      actions: actions.sort(),
      resourceTypes: resourceTypes.sort(),
      actors: actors.map((a) => ({ id: String(a._id), username: a.username })),
    });
  })
);

module.exports = router;
