// Crockford base32: uppercase, no padding. Plain ESM, no dependencies (browser and Node).
// Every output character is in the QR alphanumeric set.

export const ALPHABET = '0123456789ABCDEFGHJKMNPQRSTVWXYZ';

const VALUES = new Map([...ALPHABET].map((ch, i) => [ch, i]));
// Crockford decoding aliases.
VALUES.set('O', 0);
VALUES.set('I', 1);
VALUES.set('L', 1);

export function encodeBase32(bytes) {
  if (!(bytes instanceof Uint8Array)) throw new TypeError('bytes must be a Uint8Array');
  let out = '';
  let buffer = 0;
  let bits = 0;
  for (const byte of bytes) {
    buffer = (buffer << 8) | byte;
    bits += 8;
    while (bits >= 5) {
      bits -= 5;
      out += ALPHABET[(buffer >> bits) & 31];
    }
    buffer &= (1 << bits) - 1;
  }
  if (bits > 0) out += ALPHABET[(buffer << (5 - bits)) & 31];
  return out;
}

// Accepts lowercase and the aliases O→0, I/L→1. Throws RangeError on any other character,
// on a length no byte string encodes to, or on non-zero padding bits (so encoding is canonical).
export function decodeBase32(text) {
  if (typeof text !== 'string') throw new TypeError('text must be a string');
  const leftover = (text.length * 5) % 8;
  if (leftover >= 5) throw new RangeError('invalid base32 length');
  const out = new Uint8Array(Math.floor((text.length * 5) / 8));
  let buffer = 0;
  let bits = 0;
  let n = 0;
  for (const ch of text.toUpperCase()) {
    const v = VALUES.get(ch);
    if (v === undefined) throw new RangeError(`invalid base32 character ${JSON.stringify(ch)}`);
    buffer = (buffer << 5) | v;
    bits += 5;
    if (bits >= 8) {
      bits -= 8;
      out[n++] = (buffer >> bits) & 0xff;
    }
    buffer &= (1 << bits) - 1;
  }
  if (buffer !== 0) throw new RangeError('non-zero base32 padding bits');
  return out;
}
