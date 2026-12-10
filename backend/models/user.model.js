const mongoose = require('mongoose');
const bcrypt = require('bcryptjs');
const { ROLE_KEYS, legacyRoleFor, effectiveRoles } = require('../rbac/roles');

const STAFF_STATUSES = ['active', 'disabled', 'pending_invitation'];
const LEGACY_ROLES = ['super_admin', 'shop_manager', 'staff', 'kyc_reviewer'];

// Staff accounts for the admin panel (customers are AppUser).
const userSchema = new mongoose.Schema({
    username: {
        type: String,
        required: true,
        unique: true,
        trim: true
    },
    // Empty only while an invitation is pending: the invitee sets it.
    password: {
        type: String,
        required: function () { return this.status !== 'pending_invitation'; }
    },
    name: { type: String, trim: true, maxlength: 120 },
    email: { type: String, trim: true, lowercase: true, maxlength: 254 },

    // Multi-role access. `role` is the pre-RBAC single role, kept in step with
    // `roles` so a rollback to older code still finds a sensible value.
    roles: {
        type: [{ type: String, enum: ROLE_KEYS }],
        default: undefined
    },
    role: {
        type: String,
        enum: LEGACY_ROLES
    },

    status: { type: String, enum: STAFF_STATUSES, default: 'active' },
    // Branches this person works in. Owners, and accounts with allBranches, see every branch.
    assignedBranches: [{ type: mongoose.Schema.Types.ObjectId, ref: 'Shop' }],
    allBranches: { type: Boolean, default: false },

    // Bumped to sign the account out everywhere (disable, role change, password set).
    tokenVersion: { type: Number, default: 0 },
    lastLoginAt: Date,
    disabledAt: Date,
    disabledBy: { type: mongoose.Schema.Types.ObjectId, ref: 'User' },
    createdBy: { type: mongoose.Schema.Types.ObjectId, ref: 'User' },

    failedLoginCount: { type: Number, default: 0 },
    lockedUntil: Date,

    // One-time link for an invitation or a password reset: only the SHA-256 of the token is stored.
    setPasswordTokenHash: { type: String, select: false },
    setPasswordTokenExpires: { type: Date, select: false },
    setPasswordPurpose: { type: String, enum: ['invite', 'reset'], select: false }
}, {
    timestamps: true
});

userSchema.index({ email: 1 }, { unique: true, partialFilterExpression: { email: { $type: 'string' } } });
userSchema.index({ status: 1 });
userSchema.index({ roles: 1 });
userSchema.index({ setPasswordTokenHash: 1 }, { sparse: true });

// Hash password before saving; keep the legacy role in step with roles.
userSchema.pre('save', async function (next) {
    if (Array.isArray(this.roles) && this.roles.length) {
        this.role = legacyRoleFor(this.roles);
    }
    if (!this.isModified('password') || !this.password) return next();

    try {
        const salt = await bcrypt.genSalt(12);
        this.password = await bcrypt.hash(this.password, salt);
        next();
    } catch (error) {
        next(error);
    }
});

// Method to check password
userSchema.methods.comparePassword = async function (candidatePassword) {
    if (!this.password || typeof candidatePassword !== 'string') return false;
    return await bcrypt.compare(candidatePassword, this.password);
};

userSchema.methods.effectiveRoles = function () {
    return effectiveRoles(this);
};

// Never send secrets to a client, whatever the caller selected.
userSchema.set('toJSON', {
    transform: (doc, ret) => {
        delete ret.password;
        delete ret.setPasswordTokenHash;
        delete ret.setPasswordTokenExpires;
        delete ret.setPasswordPurpose;
        delete ret.failedLoginCount;
        delete ret.tokenVersion;
        delete ret.__v;
        return ret;
    }
});

const User = mongoose.model('User', userSchema);
User.STAFF_STATUSES = STAFF_STATUSES;

module.exports = User;
