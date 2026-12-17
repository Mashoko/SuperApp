// File checks and metadata removal for chat attachments. No native tools:
// everything here works on bytes, so it runs on any server.
//
// - The type is decided from the file's first bytes, never from the name or
//   the client's Content-Type.
// - Photos lose EXIF/XMP/comments (GPS, camera, owner). JPEG keeps only the
//   orientation tag, rebuilt from scratch, so photos are not shown sideways.
// - PNG loses its text, EXIF and time chunks.
// - MP4/MOV (videos and voice notes) have their metadata boxes (udta, meta)
//   renamed to "free". The bytes stay in place, so sample offsets are still
//   valid and the file plays as before, but location and device tags are gone.

const fs = require('fs');

const LIMITS = {
  image: 10 * 1024 * 1024,
  video: 50 * 1024 * 1024,
  voice: 10 * 1024 * 1024,
  file: 25 * 1024 * 1024,
};
const MAX_UPLOAD = Math.max(...Object.values(LIMITS));
const KINDS = Object.keys(LIMITS);

class MediaError extends Error {
  constructor(status, message, code = 'BAD_FILE') {
    super(message);
    this.status = status;
    this.code = code;
  }
}

const extOf = (name) => {
  const m = /\.([A-Za-z0-9]{1,8})$/.exec(name || '');
  return m ? m[1].toLowerCase() : '';
};

const OFFICE_ZIP = {
  docx: 'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
  xlsx: 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
  pptx: 'application/vnd.openxmlformats-officedocument.presentationml.presentation',
  odt: 'application/vnd.oasis.opendocument.text',
  ods: 'application/vnd.oasis.opendocument.spreadsheet',
  zip: 'application/zip',
};
const OFFICE_OLE = { doc: 'application/msword', xls: 'application/vnd.ms-excel', ppt: 'application/vnd.ms-powerpoint' };
const TEXT = { txt: 'text/plain; charset=utf-8', csv: 'text/csv; charset=utf-8' };

const isFtyp = (h) => h.length >= 12 && h.toString('latin1', 4, 8) === 'ftyp';
const brandOf = (h) => h.toString('latin1', 8, 12);

// The detected MIME type for this kind, or a MediaError.
const sniff = (kind, head, name) => {
  const ext = extOf(name);
  switch (kind) {
    case 'image':
      if (head[0] === 0xff && head[1] === 0xd8 && head[2] === 0xff) return 'image/jpeg';
      if (head.slice(0, 8).equals(Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]))) return 'image/png';
      throw new MediaError(415, 'Photos must be JPEG or PNG.');
    case 'video':
      if (isFtyp(head)) {
        const brand = brandOf(head);
        if (brand.startsWith('M4A') || brand.startsWith('M4B')) break;
        return brand === 'qt  ' ? 'video/quicktime' : 'video/mp4';
      }
      throw new MediaError(415, 'Videos must be MP4 or MOV.');
    case 'voice':
      if (isFtyp(head)) return 'audio/mp4';
      if (head.toString('latin1', 0, 4) === 'OggS') return 'audio/ogg';
      if (head.toString('latin1', 0, 4) === 'RIFF' && head.toString('latin1', 8, 12) === 'WAVE') return 'audio/wav';
      throw new MediaError(415, 'Voice messages must be M4A, OGG or WAV.');
    case 'file':
      if (head.toString('latin1', 0, 5) === '%PDF-') return 'application/pdf';
      if (head.slice(0, 4).equals(Buffer.from([0x50, 0x4b, 0x03, 0x04]))) {
        return OFFICE_ZIP[ext] || 'application/zip';
      }
      if (head.slice(0, 8).equals(Buffer.from([0xd0, 0xcf, 0x11, 0xe0, 0xa1, 0xb1, 0x1a, 0xe1]))) {
        if (OFFICE_OLE[ext]) return OFFICE_OLE[ext];
        break;
      }
      if (TEXT[ext]) return TEXT[ext]; // checked as UTF-8 text in prepare()
      break;
    default:
      throw new MediaError(400, 'Unknown attachment kind.', 'BAD_INPUT');
  }
  throw new MediaError(415, 'This type of file cannot be sent. Send PDF, Word, Excel, PowerPoint, ZIP, TXT or CSV.');
};

// ---------------------------------------------------------------- JPEG

const exifOrientation = (app1) => {
  // app1 is the segment payload after the length: "Exif\0\0" + TIFF.
  if (app1.toString('latin1', 0, 6) !== 'Exif\0\0') return 1;
  const t = app1.subarray(6);
  if (t.length < 8) return 1;
  const le = t.toString('latin1', 0, 2) === 'II';
  const u16 = (o) => (le ? t.readUInt16LE(o) : t.readUInt16BE(o));
  const u32 = (o) => (le ? t.readUInt32LE(o) : t.readUInt32BE(o));
  const ifd = u32(4);
  if (ifd + 2 > t.length) return 1;
  const count = u16(ifd);
  for (let i = 0; i < count; i += 1) {
    const e = ifd + 2 + i * 12;
    if (e + 12 > t.length) break;
    if (u16(e) === 0x0112) {
      const v = u16(e + 8);
      return v >= 1 && v <= 8 ? v : 1;
    }
  }
  return 1;
};

const orientationSegment = (orientation) => {
  const body = Buffer.alloc(32);
  body.write('Exif\0\0', 0, 'latin1');
  body.write('MM', 6, 'latin1');
  body.writeUInt16BE(0x002a, 8);
  body.writeUInt32BE(8, 10); // IFD0 right after the header
  body.writeUInt16BE(1, 14); // one entry
  body.writeUInt16BE(0x0112, 16); // Orientation
  body.writeUInt16BE(3, 18); // SHORT
  body.writeUInt32BE(1, 20); // count
  body.writeUInt16BE(orientation, 24);
  body.writeUInt32BE(0, 28); // no next IFD
  const head = Buffer.from([0xff, 0xe1, 0, 0]);
  head.writeUInt16BE(body.length + 2, 2);
  return Buffer.concat([head, body]);
};

const SOF = new Set([0xc0, 0xc1, 0xc2, 0xc3, 0xc5, 0xc6, 0xc7, 0xc9, 0xca, 0xcb, 0xcd, 0xce, 0xcf]);

const stripJpeg = (buf) => {
  if (buf[0] !== 0xff || buf[1] !== 0xd8) throw new MediaError(415, 'Not a JPEG file.');
  const parts = [buf.subarray(0, 2)];
  let orientation = 1;
  let width = null;
  let height = null;
  let insertAt = 1; // after SOI, or after APP0 when there is one
  let i = 2;
  while (i < buf.length) {
    if (buf[i] !== 0xff) throw new MediaError(415, 'The photo file is damaged.');
    const marker = buf[i + 1];
    if (marker === 0xff) {
      i += 1;
      continue;
    }
    if (marker === 0xd9 || marker === 0xda) {
      // End of image, or start of scan: the rest is image data.
      parts.push(buf.subarray(i));
      break;
    }
    if ((marker >= 0xd0 && marker <= 0xd7) || marker === 0x01) {
      parts.push(buf.subarray(i, i + 2));
      i += 2;
      continue;
    }
    if (i + 4 > buf.length) throw new MediaError(415, 'The photo file is damaged.');
    const len = buf.readUInt16BE(i + 2);
    const end = i + 2 + len;
    if (len < 2 || end > buf.length) throw new MediaError(415, 'The photo file is damaged.');
    const payload = buf.subarray(i + 4, end);
    let keep = true;
    if (marker === 0xe1) {
      orientation = Math.max(orientation, exifOrientation(payload));
      keep = false;
    } else if (marker === 0xe2) {
      keep = payload.toString('latin1', 0, 12) === 'ICC_PROFILE\0'; // colour profile only
    } else if ((marker >= 0xe3 && marker <= 0xed) || marker === 0xef || marker === 0xfe) {
      keep = false; // other APPn (incl. IPTC/Photoshop) and comments
    }
    if (SOF.has(marker) && payload.length >= 5) {
      height = payload.readUInt16BE(1);
      width = payload.readUInt16BE(3);
    }
    if (keep) {
      parts.push(buf.subarray(i, end));
      if (marker === 0xe0 && parts.length === 2) insertAt = 2;
    }
    i = end;
  }
  if (orientation > 1) parts.splice(insertAt, 0, orientationSegment(orientation));
  // Orientations 5-8 rotate by 90 degrees: the shown size is swapped.
  if (orientation >= 5 && width && height) [width, height] = [height, width];
  return { data: Buffer.concat(parts), width, height };
};

// ---------------------------------------------------------------- PNG

const PNG_DROP = new Set(['eXIf', 'tEXt', 'iTXt', 'zTXt', 'tIME']);

const stripPng = (buf) => {
  const parts = [buf.subarray(0, 8)];
  let width = null;
  let height = null;
  let i = 8;
  while (i + 12 <= buf.length) {
    const len = buf.readUInt32BE(i);
    const type = buf.toString('latin1', i + 4, i + 8);
    const end = i + 12 + len;
    if (end > buf.length) throw new MediaError(415, 'The photo file is damaged.');
    if (type === 'IHDR') {
      width = buf.readUInt32BE(i + 8);
      height = buf.readUInt32BE(i + 12);
    }
    if (!PNG_DROP.has(type)) parts.push(buf.subarray(i, end));
    i = end;
    if (type === 'IEND') break;
  }
  return { data: Buffer.concat(parts), width, height };
};

// ---------------------------------------------------------------- MP4 / MOV

const readAt = (fd, pos, len) => {
  const b = Buffer.alloc(len);
  const n = fs.readSync(fd, b, 0, len, pos);
  return b.subarray(0, n);
};

// Calls fn(type, start, headerSize, size) for each box in [start, end).
const eachBox = (fd, start, end, fn) => {
  let pos = start;
  while (pos + 8 <= end) {
    const h = readAt(fd, pos, 16);
    if (h.length < 8) break;
    let size = h.readUInt32BE(0);
    const type = h.toString('latin1', 4, 8);
    let header = 8;
    if (size === 1) {
      if (h.length < 16) break;
      size = Number(h.readBigUInt64BE(8));
      header = 16;
    } else if (size === 0) {
      size = end - pos;
    }
    if (size < header || pos + size > end) break;
    fn(type, pos, header, size);
    pos += size;
  }
};

// Renames udta/meta boxes in moov and its tracks to "free"; returns the duration in ms.
const neutraliseMp4 = (path) => {
  const fd = fs.openSync(path, 'r+');
  try {
    const total = fs.fstatSync(fd).size;
    let durationMs = null;
    const free = Buffer.from('free', 'latin1');
    const neutralise = (type, pos) => {
      if (type === 'udta' || type === 'meta') fs.writeSync(fd, free, 0, 4, pos + 4);
    };
    eachBox(fd, 0, total, (type, pos, header, size) => {
      if (type !== 'moov') return;
      eachBox(fd, pos + header, pos + size, (t, p, hd, sz) => {
        neutralise(t, p);
        if (t === 'mvhd') {
          const b = readAt(fd, p + hd, 32);
          const v1 = b[0] === 1;
          const timescale = v1 ? b.readUInt32BE(20) : b.readUInt32BE(12);
          const duration = v1 ? Number(b.readBigUInt64BE(24)) : b.readUInt32BE(16);
          if (timescale > 0) durationMs = Math.round((duration / timescale) * 1000);
        }
        if (t === 'trak') eachBox(fd, p + hd, p + sz, (tt, pp) => neutralise(tt, pp));
      });
    });
    return { durationMs };
  } finally {
    fs.closeSync(fd);
  }
};

// ---------------------------------------------------------------- entry point

const isUtf8Text = (buf) => {
  if (buf.includes(0)) return false;
  try {
    new TextDecoder('utf-8', { fatal: true }).decode(buf);
    return true;
  } catch {
    return false;
  }
};

// WAV: keeps only the format and sample chunks (dropping LIST/INFO, id3, bext
// and other metadata chunks) and reads the duration from the byte rate.
const stripWav = (buf) => {
  let fmt = null;
  let data = null;
  for (let at = 12; at + 8 <= buf.length; ) {
    const id = buf.toString('latin1', at, at + 4);
    const len = buf.readUInt32LE(at + 4);
    const body = buf.subarray(at + 8, Math.min(at + 8 + len, buf.length));
    if (id === 'fmt ' && !fmt) fmt = body;
    else if (id === 'data' && !data) data = body;
    at += 8 + len + (len % 2);
  }
  if (!fmt || fmt.length < 16 || !data) throw new MediaError(415, 'This voice note could not be read.');
  const byteRate = fmt.readUInt32LE(8);
  const chunk = (id, body) => {
    const head = Buffer.alloc(8);
    head.write(id, 0, 'latin1');
    head.writeUInt32LE(body.length, 4);
    return Buffer.concat(body.length % 2 ? [head, body, Buffer.alloc(1)] : [head, body]);
  };
  const chunks = Buffer.concat([chunk('fmt ', fmt), chunk('data', data)]);
  const riff = Buffer.alloc(12);
  riff.write('RIFF', 0, 'latin1');
  riff.writeUInt32LE(4 + chunks.length, 4);
  riff.write('WAVE', 8, 'latin1');
  return { data: Buffer.concat([riff, chunks]), durationMs: byteRate > 0 ? Math.round((data.length / byteRate) * 1000) : null };
};

// Checks the uploaded file at `path` and removes its metadata in place.
// Returns { mime, size, width, height, durationMs }.
const prepare = (kind, path, originalName) => {
  if (!KINDS.includes(kind)) throw new MediaError(400, 'Unknown attachment kind.', 'BAD_INPUT');
  const size = fs.statSync(path).size;
  if (size === 0) throw new MediaError(400, 'The file is empty.');
  if (size > LIMITS[kind]) {
    throw new MediaError(413, `This file is too large. The limit is ${LIMITS[kind] / 1024 / 1024} MB.`, 'TOO_LARGE');
  }
  const fd = fs.openSync(path, 'r');
  const head = readAt(fd, 0, 64);
  fs.closeSync(fd);
  const mime = sniff(kind, head, originalName);
  const out = { mime, size, width: null, height: null, durationMs: null };

  if (mime === 'image/jpeg' || mime === 'image/png') {
    const { data, width, height } = (mime === 'image/jpeg' ? stripJpeg : stripPng)(fs.readFileSync(path));
    fs.writeFileSync(path, data);
    Object.assign(out, { size: data.length, width, height });
  } else if (mime === 'video/mp4' || mime === 'video/quicktime' || mime === 'audio/mp4') {
    out.durationMs = neutraliseMp4(path).durationMs;
  } else if (mime === 'audio/wav') {
    const { data, durationMs } = stripWav(fs.readFileSync(path));
    fs.writeFileSync(path, data);
    Object.assign(out, { size: data.length, durationMs });
  } else if (mime.startsWith('text/')) {
    if (!isUtf8Text(fs.readFileSync(path))) throw new MediaError(415, 'Text files must be plain UTF-8 text.');
  }
  return out;
};

// A display-safe file name: no folders, control characters or quotes.
const safeName = (name) => {
  const base = String(name || '').split(/[\\/]/).pop();
  // eslint-disable-next-line no-control-regex
  const clean = base.replace(/[\u0000-\u001f\u007f"<>|*?:]/g, '').trim();
  if (!clean) return 'file';
  return clean.length > 120 ? `${clean.slice(0, 100)}…${clean.slice(-19)}` : clean;
};

module.exports = { LIMITS, MAX_UPLOAD, KINDS, MediaError, prepare, sniff, stripJpeg, stripPng, stripWav, neutraliseMp4, safeName, exifOrientation };
