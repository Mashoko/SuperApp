const { branchScope } = require('../rbac/branch_scope');
const jwt = require('jsonwebtoken');

// Bearer header only. No cookie auth: there is no cookie-parser, and cookies would need CSRF protection.
const getToken = (req) => req.headers.authorization?.split(' ')[1];

// Staff tokens carry the account id and its tokenVersion. Roles are not trusted
// from the token: every request reloads the account (see authenticateStaff).
const signAdminToken = (user) =>
    jwt.sign(
        { id: user._id, username: user.username, tv: user.tokenVersion || 0, aud: 'admin' },
        process.env.JWT_SECRET,
        { expiresIn: '1d' }
    );

const signAppToken = (appUser) =>
    jwt.sign(
        { sub: String(appUser._id), username: appUser.sipUsername, aud: 'app' },
        process.env.JWT_SECRET,
        { expiresIn: '7d' }
    );

// Returns { id, username } for a valid app-audience token, otherwise null.
const verifyAppToken = (token) => {
    if (!token) return null;
    try {
        const decoded = jwt.verify(token, process.env.JWT_SECRET);
        if (decoded.aud !== 'app' || !decoded.sub) return null;
        return { id: String(decoded.sub), username: decoded.username };
    } catch (error) {
        return null;
    }
};

const unauthorized = (res, message = 'Authentication failed: Invalid token') =>
    res.status(401).json({ message });

// Signed-in, active staff account whose token has not been revoked. Sets
// req.staff (the account) and req.user ({ id, username, roles, permissions }).
const authenticateStaff = async (req, res, next) => {
    if (req.staff && req.user?.permissions) return next(); // already checked on this request
    const token = getToken(req);
    if (!token) return unauthorized(res, 'Authentication failed: No token provided');
    let decoded;
    try {
        decoded = jwt.verify(token, process.env.JWT_SECRET);
    } catch (error) {
        return unauthorized(res);
    }
    if (decoded.aud !== 'admin' || !decoded.id) return unauthorized(res);

    // Required lazily: the model pulls in the role matrix.
    const User = require('../models/user.model');
    const { effectiveRoles, permissionsForRoles } = require('../rbac/roles');
    let staff;
    try {
        staff = await User.findById(decoded.id);
    } catch (error) {
        return unauthorized(res);
    }
    if (!staff) return unauthorized(res);
    // Accounts from before statuses existed have none: they are active.
    if ((staff.status || 'active') !== 'active') return unauthorized(res, 'This account is not active.');
    if ((decoded.tv || 0) !== (staff.tokenVersion || 0)) {
        return unauthorized(res, 'Your session has ended. Sign in again.');
    }

    const roles = effectiveRoles(staff);
    req.staff = staff;
    req.user = {
        id: String(staff._id),
        username: staff.username,
        roles,
        permissions: permissionsForRoles(roles),
        branchScope: branchScope(staff, roles),
    };
    next();
};

const forbidden = (res) => res.status(403).json({ message: 'You do not have permission to do this.' });

// Needs every listed permission.
const requirePermission = (...perms) => [
    authenticateStaff,
    (req, res, next) => (perms.every((p) => req.user.permissions.has(p)) ? next() : forbidden(res)),
];

// Needs at least one of the listed permissions.
const requireAnyPermission = (...perms) => [
    authenticateStaff,
    (req, res, next) => (perms.some((p) => req.user.permissions.has(p)) ? next() : forbidden(res)),
];

const requireAppUser = (req, res, next) => {
    const token = getToken(req);
    if (!token) {
        return res.status(401).json({ message: 'Authentication failed: No token provided' });
    }
    const appUser = verifyAppToken(token);
    if (!appUser) {
        return res.status(401).json({ message: 'Authentication failed: Invalid token' });
    }
    req.appUser = appUser;
    next();
};

module.exports = {
    getToken,
    authenticateStaff,
    requirePermission,
    requireAnyPermission,
    requireAppUser,
    signAdminToken,
    signAppToken,
    verifyAppToken,
};
