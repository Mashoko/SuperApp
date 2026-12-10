const mongoose = require('mongoose');

// A branch of the shop. Stored in the original `shops` collection (model name Shop) so
// existing records and references keep working; the admin panel calls these Branches.
const shopSchema = new mongoose.Schema({
    name: {
        type: String,
        required: true,
        trim: true,
        maxlength: 120,
    },
    // Short unique label, for example HRE-01. Optional.
    code: {
        type: String,
        trim: true,
        uppercase: true,
        maxlength: 20,
    },
    location: {
        type: String,
        required: true,
        trim: true,
        maxlength: 300,
    },
    phone: {
        type: String,
        trim: true,
        maxlength: 40,
    },
    // Name of the person in charge, as free text.
    manager: {
        type: String,
        required: false,
        trim: true,
        maxlength: 120,
    },
    // Active branches can take new products. Inactive ones keep their history.
    isAvailable: {
        type: Boolean,
        default: true
    },
    // Exactly one branch is the head office: records with no branch belong to it.
    isHeadOffice: {
        type: Boolean,
        default: false,
    },
}, {
    timestamps: true
});

shopSchema.index({ isHeadOffice: 1 }, { unique: true, partialFilterExpression: { isHeadOffice: true } });
shopSchema.index({ code: 1 }, { unique: true, partialFilterExpression: { code: { $type: 'string' } } });

const Shop = mongoose.model('Shop', shopSchema);

// Returns the head office, creating it on first use. Safe to call concurrently: the
// unique index allows only one, and a losing insert reads the winner.
Shop.headOffice = async () => {
    const existing = await Shop.findOne({ isHeadOffice: true });
    if (existing) return existing;
    try {
        return await Shop.findOneAndUpdate(
            { isHeadOffice: true },
            { $setOnInsert: { name: 'Head office', location: 'Not set yet', isAvailable: true, isHeadOffice: true } },
            { upsert: true, new: true }
        );
    } catch (err) {
        if (err && err.code === 11000) return Shop.findOne({ isHeadOffice: true });
        throw err;
    }
};

module.exports = Shop;
