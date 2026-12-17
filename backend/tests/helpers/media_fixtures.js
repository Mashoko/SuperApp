// Small, structurally valid files for media tests. They are not decodable
// pictures; they only need the container structure the server inspects.

const seg = (marker, payload) => {
  const h = Buffer.from([0xff, marker, 0, 0]);
  h.writeUInt16BE(payload.length + 2, 2);
  return Buffer.concat([h, payload]);
};

// EXIF (big-endian) with Orientation and a fake GPS block whose text is easy to search for.
const exifPayload = (orientation) => {
  const gps = Buffer.from('GPS-SECRET-LAT-17.8252-LON-31.0335', 'latin1');
  const t = Buffer.alloc(8 + 2 + 12 * 2 + 4);
  t.write('MM', 0, 'latin1');
  t.writeUInt16BE(0x2a, 2);
  t.writeUInt32BE(8, 4);
  t.writeUInt16BE(2, 8);
  t.writeUInt16BE(0x0112, 10); // Orientation
  t.writeUInt16BE(3, 12);
  t.writeUInt32BE(1, 14);
  t.writeUInt16BE(orientation, 18);
  t.writeUInt16BE(0x8825, 22); // GPS IFD pointer
  t.writeUInt16BE(4, 24);
  t.writeUInt32BE(1, 26);
  t.writeUInt32BE(t.length, 30);
  return Buffer.concat([Buffer.from('Exif\0\0', 'latin1'), t, gps]);
};

const jpegWithGps = ({ orientation = 6, width = 640, height = 480 } = {}) => {
  const sof = Buffer.alloc(15);
  sof[0] = 8;
  sof.writeUInt16BE(height, 1);
  sof.writeUInt16BE(width, 3);
  sof[5] = 3;
  return Buffer.concat([
    Buffer.from([0xff, 0xd8]),
    seg(0xe0, Buffer.from('JFIF\0\x01\x01\0\0\x01\0\x01\0\0', 'latin1')),
    seg(0xe1, exifPayload(orientation)),
    seg(0xe1, Buffer.from('http://ns.adobe.com/xap/1.0/\0<x:xmpmeta>XMP-SECRET</x:xmpmeta>', 'latin1')),
    seg(0xfe, Buffer.from('COMMENT-SECRET', 'latin1')),
    seg(0xc0, sof),
    seg(0xda, Buffer.from([1, 1, 0, 0, 0x3f, 0])),
    Buffer.from([0x12, 0x34, 0x56, 0x78, 0xff, 0xd9]),
  ]);
};

const crc32 = (buf) => {
  let c = ~0;
  for (const b of buf) {
    c ^= b;
    for (let k = 0; k < 8; k += 1) c = (c >>> 1) ^ (0xedb88320 & -(c & 1));
  }
  return ~c >>> 0;
};
const chunk = (type, data) => {
  const len = Buffer.alloc(4);
  len.writeUInt32BE(data.length);
  const td = Buffer.concat([Buffer.from(type, 'latin1'), data]);
  const crc = Buffer.alloc(4);
  crc.writeUInt32BE(crc32(td));
  return Buffer.concat([len, td, crc]);
};

const pngWithText = () => {
  const ihdr = Buffer.alloc(13);
  ihdr.writeUInt32BE(320, 0);
  ihdr.writeUInt32BE(200, 4);
  ihdr[8] = 8;
  ihdr[9] = 2;
  return Buffer.concat([
    Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]),
    chunk('IHDR', ihdr),
    chunk('tEXt', Buffer.from('Comment\0PNG-TEXT-SECRET', 'latin1')),
    chunk('eXIf', Buffer.from('PNG-EXIF-SECRET', 'latin1')),
    chunk('IDAT', Buffer.from([0x78, 0x9c, 0x63, 0, 0, 0, 1, 0, 1])),
    chunk('IEND', Buffer.alloc(0)),
  ]);
};

const box = (type, ...children) => {
  const body = Buffer.concat(children);
  const h = Buffer.alloc(8);
  h.writeUInt32BE(body.length + 8);
  h.write(type, 4, 'latin1');
  return Buffer.concat([h, body]);
};

const mp4WithLocation = ({ brand = 'isom', durationMs = 5000 } = {}) => {
  const mvhd = Buffer.alloc(100);
  mvhd.writeUInt32BE(1000, 12); // timescale
  mvhd.writeUInt32BE(durationMs, 16); // duration
  const ftyp = box('ftyp', Buffer.from(`${brand}\0\0\x02\0isommp41`, 'latin1'));
  const moov = box(
    'moov',
    box('mvhd', mvhd),
    box('trak', box('tkhd', Buffer.alloc(84)), box('udta', Buffer.from('TRACK-SECRET', 'latin1'))),
    box('udta', box('©xyz', Buffer.from('+17.8252+031.0335/MP4-LOCATION-SECRET', 'latin1'))),
    box('meta', Buffer.from('APPLE-META-SECRET', 'latin1'))
  );
  return Buffer.concat([ftyp, moov, box('mdat', Buffer.alloc(64, 7))]);
};

const pdf = () => Buffer.from('%PDF-1.4\n1 0 obj << >> endobj\ntrailer << >>\n%%EOF\n', 'latin1');
const exe = () => Buffer.concat([Buffer.from('MZ', 'latin1'), Buffer.alloc(200, 0x90)]);

module.exports = { jpegWithGps, pngWithText, mp4WithLocation, pdf, exe };
