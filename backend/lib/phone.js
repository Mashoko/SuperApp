// Canonical form of a SIP username, used as the user identity key everywhere.
// Phone numbers become '+' followed by digits, so '263 77-123 4567', '263771234567'
// and '+263771234567' all map to '+263771234567'. Anything else (a non-phone SIP
// username) is returned trimmed but otherwise unchanged.
const canonicalUsername = (raw) => {
  const trimmed = String(raw).trim();
  const compact = trimmed.replace(/[\s\-()]/g, '');
  if (/^\+?\d+$/.test(compact)) return `+${compact.replace(/^\+/, '')}`;
  return trimmed;
};

// Zimbabwean mobile number in the local form Paynow's EcoCash and OneMoney calls use
// (07XXXXXXXX). Accepts spaces, dashes and the +263 / 263 forms. Structural check only,
// as in FirstStreetWiFi: no carrier-prefix table, so a valid number is never refused.
// Returns null for anything else.
const normalizeZimMobile = (input) => {
  if (typeof input !== 'string' || !input) return null;
  const digits = input.replace(/[\s\-()]/g, '');
  if (!/^\+?\d+$/.test(digits)) return null;
  let local = digits;
  if (local.startsWith('+263')) local = `0${local.slice(4)}`;
  else if (local.startsWith('263')) local = `0${local.slice(3)}`;
  return /^07\d{8}$/.test(local) ? local : null;
};

module.exports = { canonicalUsername, normalizeZimMobile };
