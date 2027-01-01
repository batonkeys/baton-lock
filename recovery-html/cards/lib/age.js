// Zero-dependency `age` v1 / v1.3 implementation (age-encryption.org/v1):
//   - Hybrid post-quantum `mlkem768x25519` (X-Wing: FIPS 203 ML-KEM-768 + X25519
//     + RFC 9180 HPKE Base Mode) — default for new Baton Keys vaults (`age1pq1…`)
//   - Classical `X25519` (`age1…`) — retained for backward-compatible recovery
//
// Plain ESM; works identically in Node.js, HTTPS browsers, and offline file://
// contexts (batonkeys-offline-recovery.html) without requiring Web Crypto
// subtle APIs or third-party dependencies.
//
// Primitives implemented directly to RFC / NIST / C2SP specifications:
//   - Bech32 (BIP-173; length cap relaxed for 1,959-char `age1pq1…` recipients)
//   - X25519 (RFC 7748) Montgomery ladder over GF(2^255 - 19)
//   - ML-KEM-768 (FIPS 203) + SHA3-256/512 + SHAKE128/256 (FIPS 202) in ./mlkem768.js
//   - X-Wing KEM combiner + RFC 9180 HPKE Base Mode (suite 0x647a / 0x0001 / 0x0003)
//   - HMAC-SHA256 & HKDF-SHA256 (RFC 2104 / RFC 5869) over pure-JS SHA-256
//   - ChaCha20-Poly1305 (RFC 8439) AEAD
//   - age v1 header + 64 KiB STREAM payload encryption & decryption

import { sha256Pure } from './sha256.js';
import {
  sha3_256,
  shake256,
  mlkem768KeyGen,
  mlkem768ValidateEK,
  mlkem768Encaps,
  mlkem768Decaps,
  MLKEM768_EK_BYTES,
  MLKEM768_CT_BYTES,
} from './mlkem768.js';

const AGE_VERSION_LINE = 'age-encryption.org/v1';
const X25519_INFO = new TextEncoder().encode('age-encryption.org/v1/X25519');
const PQ_HPKE_INFO = new TextEncoder().encode('age-encryption.org/mlkem768x25519');
const HEADER_INFO = new TextEncoder().encode('header');
const PAYLOAD_INFO = new TextEncoder().encode('payload');
const ZERO_NONCE_12 = new Uint8Array(12);
const XWING_LABEL = new Uint8Array([0x5c, 0x2e, 0x2f, 0x2f, 0x5e, 0x5c]); // \./ + /^\
const HPKE_V1_PREFIX = new TextEncoder().encode('HPKE-v1');
// RFC 9180 suite_id: "HPKE" || KEM_ID(0x647a) || KDF_ID(0x0001) || AEAD_ID(0x0003)
const HPKE_SUITE_ID = new Uint8Array([0x48, 0x50, 0x4b, 0x45, 0x64, 0x7a, 0x00, 0x01, 0x00, 0x03]);
const HPKE_EMPTY = new Uint8Array(0);
const HPKE_LABEL_PSK_ID_HASH = new TextEncoder().encode('psk_id_hash');
const HPKE_LABEL_INFO_HASH = new TextEncoder().encode('info_hash');
const HPKE_LABEL_SECRET = new TextEncoder().encode('secret');
const HPKE_LABEL_KEY = new TextEncoder().encode('key');
const HPKE_LABEL_BASE_NONCE = new TextEncoder().encode('base_nonce');
const XWING_PK_BYTES = MLKEM768_EK_BYTES + 32; // 1216
const XWING_ENC_BYTES = MLKEM768_CT_BYTES + 32; // 1120
export const AGE_CHUNK_SIZE = 65536;
export const AGE_TAG_SIZE = 16;
export const AGE_ENC_CHUNK_SIZE = AGE_CHUNK_SIZE + AGE_TAG_SIZE;

// --- Constant-time helpers ---

function ctEqual(a, b) {
  if (a.length !== b.length) return false;
  let diff = 0;
  for (let i = 0; i < a.length; i++) diff |= a[i] ^ b[i];
  return diff === 0;
}

function isAllZero(bytes) {
  let acc = 0;
  for (let i = 0; i < bytes.length; i++) acc |= bytes[i];
  return acc === 0;
}

function zeroize(...arrs) {
  for (const a of arrs) {
    if (a && typeof a.fill === 'function') a.fill(0);
  }
}

function randomBytes(len) {
  const out = new Uint8Array(len);
  globalThis.crypto.getRandomValues(out);
  return out;
}

// --- HMAC-SHA256 & HKDF-SHA256 ---

export function hmacSha256(key, msg) {
  const blockSize = 64;
  const k = new Uint8Array(blockSize);
  if (key.length > blockSize) {
    k.set(sha256Pure(key));
  } else {
    k.set(key);
  }
  const ipad = new Uint8Array(blockSize + msg.length);
  const opad = new Uint8Array(blockSize + 32);
  for (let i = 0; i < blockSize; i++) {
    ipad[i] = k[i] ^ 0x36;
    opad[i] = k[i] ^ 0x5c;
  }
  ipad.set(msg, blockSize);
  const inner = sha256Pure(ipad);
  opad.set(inner, blockSize);
  const out = sha256Pure(opad);
  zeroize(k, ipad, opad, inner);
  return out;
}

function hkdfSha256Expand(prk, info, len) {
  if (len <= 0 || len > 32 * 255) throw new RangeError('invalid HKDF length');
  const out = new Uint8Array(len);
  let prev = new Uint8Array(0);
  let pos = 0;
  let counter = 1;
  while (pos < len) {
    const input = new Uint8Array(prev.length + info.length + 1);
    input.set(prev, 0);
    input.set(info, prev.length);
    input[prev.length + info.length] = counter++;
    const block = hmacSha256(prk, input);
    zeroize(input, prev);
    const take = Math.min(block.length, len - pos);
    out.set(block.subarray(0, take), pos);
    pos += take;
    prev = block;
  }
  zeroize(prev);
  return out;
}

export function hkdfSha256(ikm, salt, info, len = 32) {
  if (len <= 0 || len > 32 * 255) throw new RangeError('invalid HKDF length');
  const s = salt && salt.length > 0 ? salt : new Uint8Array(32);
  const prk = hmacSha256(s, ikm);
  try {
    return hkdfSha256Expand(prk, info, len);
  } finally {
    zeroize(prk);
  }
}

// --- Strict unpadded standard Base64 (RFC 4648) ---

const B64_ALPHA = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
const B64_REV = new Int8Array(128).fill(-1);
for (let i = 0; i < B64_ALPHA.length; i++) B64_REV[B64_ALPHA.charCodeAt(i)] = i;

export function base64NoPadEncode(bytes) {
  let out = '';
  let i = 0;
  for (; i + 2 < bytes.length; i += 3) {
    const n = (bytes[i] << 16) | (bytes[i + 1] << 8) | bytes[i + 2];
    out += B64_ALPHA[(n >>> 18) & 63] + B64_ALPHA[(n >>> 12) & 63] + B64_ALPHA[(n >>> 6) & 63] + B64_ALPHA[n & 63];
  }
  const rem = bytes.length - i;
  if (rem === 1) {
    const n = bytes[i];
    out += B64_ALPHA[(n >>> 2) & 63] + B64_ALPHA[(n << 4) & 63];
  } else if (rem === 2) {
    const n = (bytes[i] << 8) | bytes[i + 1];
    out += B64_ALPHA[(n >>> 10) & 63] + B64_ALPHA[(n >>> 4) & 63] + B64_ALPHA[(n << 2) & 63];
  }
  return out;
}

export function base64NoPadDecode(str) {
  if (typeof str !== 'string') throw new Error('invalid base64');
  const len = str.length;
  if (len % 4 === 1) throw new Error('invalid base64 length');
  const outLen = Math.floor((len * 3) / 4);
  const out = new Uint8Array(outLen);
  let pos = 0;
  let i = 0;
  const val = (idx) => {
    const c = str.charCodeAt(idx);
    if (c >= 128) throw new Error('invalid base64 char');
    const v = B64_REV[c];
    if (v < 0) throw new Error('invalid base64 char');
    return v;
  };
  for (; i + 3 < len; i += 4) {
    const n = (val(i) << 18) | (val(i + 1) << 12) | (val(i + 2) << 6) | val(i + 3);
    out[pos++] = (n >>> 16) & 255;
    out[pos++] = (n >>> 8) & 255;
    out[pos++] = n & 255;
  }
  const rem = len - i;
  if (rem === 2) {
    const a = val(i), b = val(i + 1);
    if ((b & 0x0f) !== 0) throw new Error('non-canonical base64');
    out[pos++] = (a << 2) | (b >>> 4);
  } else if (rem === 3) {
    const a = val(i), b = val(i + 1), c = val(i + 2);
    if ((c & 0x03) !== 0) throw new Error('non-canonical base64');
    out[pos++] = (a << 2) | (b >>> 4);
    out[pos++] = ((b & 0x0f) << 4) | (c >>> 2);
  }
  return out;
}

// --- Bech32 (BIP-173) ---

const BECH32_CHARSET = 'qpzry9x8gf2tvdw0s3jn54khce6mua7l';
const BECH32_GEN = [0x3b6a57b2, 0x26508e6d, 0x1ea119fa, 0x3d4233dd, 0x2a1462b3];

function bech32Polymod(values) {
  let chk = 1;
  for (const v of values) {
    const b = chk >>> 25;
    chk = ((chk & 0x1ffffff) << 5) ^ v;
    for (let i = 0; i < 5; i++) {
      if ((b >>> i) & 1) chk ^= BECH32_GEN[i];
    }
  }
  return chk;
}

function bech32HrpExpand(hrp) {
  const out = [];
  for (let i = 0; i < hrp.length; i++) out.push(hrp.charCodeAt(i) >>> 5);
  out.push(0);
  for (let i = 0; i < hrp.length; i++) out.push(hrp.charCodeAt(i) & 31);
  return out;
}

function convertBits(data, fromBits, toBits, pad) {
  let acc = 0;
  let bits = 0;
  const ret = [];
  const maxv = (1 << toBits) - 1;
  for (const value of data) {
    if (value < 0 || (value >>> fromBits) !== 0) throw new Error('invalid bit value');
    acc = (acc << fromBits) | value;
    bits += fromBits;
    while (bits >= toBits) {
      bits -= toBits;
      ret.push((acc >>> bits) & maxv);
    }
  }
  if (pad) {
    if (bits > 0) ret.push((acc << (toBits - bits)) & maxv);
  } else if (bits >= fromBits || ((acc << (toBits - bits)) & maxv) !== 0) {
    throw new Error('invalid bech32 padding');
  }
  return ret;
}

function bech32Encode(hrp, bytes) {
  const data = convertBits(bytes, 8, 5, true);
  const values = [...bech32HrpExpand(hrp), ...data, 0, 0, 0, 0, 0, 0];
  const mod = bech32Polymod(values) ^ 1;
  const checksum = [];
  for (let i = 0; i < 6; i++) checksum.push((mod >>> (5 * (5 - i))) & 31);
  return `${hrp}1${[...data, ...checksum].map((d) => BECH32_CHARSET[d]).join('')}`;
}

function bech32Decode(str) {
  // age v1.3 drops BIP-173's 90-char cap so 1,959-char `age1pq1…` recipients decode cleanly.
  if (typeof str !== 'string' || str.length < 8 || str.length > 2500) {
    throw new Error('invalid bech32 length');
  }
  let hasLower = false, hasUpper = false;
  for (let i = 0; i < str.length; i++) {
    const c = str.charCodeAt(i);
    if (c < 33 || c > 126) throw new Error('invalid bech32 character');
    if (c >= 97 && c <= 122) hasLower = true;
    if (c >= 65 && c <= 90) hasUpper = true;
  }
  if (hasLower && hasUpper) throw new Error('mixed-case bech32');
  const lower = str.toLowerCase();
  const sep = lower.lastIndexOf('1');
  if (sep < 1 || sep + 7 > lower.length) throw new Error('invalid bech32 separator');
  const hrp = lower.slice(0, sep);
  const data = [];
  for (let i = sep + 1; i < lower.length; i++) {
    const d = BECH32_CHARSET.indexOf(lower[i]);
    if (d < 0) throw new Error('invalid bech32 data char');
    data.push(d);
  }
  if (bech32Polymod([...bech32HrpExpand(hrp), ...data]) !== 1) {
    throw new Error('invalid bech32 checksum');
  }
  const bytes = Uint8Array.from(convertBits(data.slice(0, -6), 5, 8, false));
  return { hrp, bytes };
}

// --- X25519 (RFC 7748) over GF(2^255 - 19) ---

const P25519 = (1n << 255n) - 19n;
const A24 = 121665n;

function modP(x) {
  const r = x % P25519;
  return r >= 0n ? r : r + P25519;
}

function powP(base, exp) {
  let result = 1n;
  let b = modP(base);
  let e = exp;
  while (e > 0n) {
    if (e & 1n) result = (result * b) % P25519;
    b = (b * b) % P25519;
    e >>= 1n;
  }
  return result;
}

function decodeLE256(bytes) {
  let n = 0n;
  for (let i = 31; i >= 0; i--) n = (n << 8n) | BigInt(bytes[i]);
  return n;
}

function encodeLE256(n) {
  const out = new Uint8Array(32);
  let x = modP(n);
  for (let i = 0; i < 32; i++) {
    out[i] = Number(x & 0xffn);
    x >>= 8n;
  }
  return out;
}

export function x25519(scalarBytes, uBytes) {
  if (!(scalarBytes instanceof Uint8Array) || scalarBytes.length !== 32) {
    throw new TypeError('X25519 scalar must be 32 bytes');
  }
  if (!(uBytes instanceof Uint8Array) || uBytes.length !== 32) {
    throw new TypeError('X25519 u-coordinate must be 32 bytes');
  }
  const clamped = new Uint8Array(scalarBytes);
  clamped[0] &= 248;
  clamped[31] &= 127;
  clamped[31] |= 64;
  const k = decodeLE256(clamped);
  clamped.fill(0);

  const uCopy = new Uint8Array(uBytes);
  uCopy[31] &= 127; // RFC 7748 §5: mask the most significant bit
  const x1 = modP(decodeLE256(uCopy));

  let x2 = 1n, z2 = 0n;
  let x3 = x1, z3 = 1n;
  let swap = 0n;

  for (let t = 254; t >= 0; t--) {
    const kt = (k >> BigInt(t)) & 1n;
    swap ^= kt;
    if (swap) {
      [x2, x3] = [x3, x2];
      [z2, z3] = [z3, z2];
    }
    swap = kt;

    const A = modP(x2 + z2);
    const AA = modP(A * A);
    const B = modP(x2 - z2);
    const BB = modP(B * B);
    const E = modP(AA - BB);
    const C = modP(x3 + z3);
    const D = modP(x3 - z3);
    const DA = modP(D * A);
    const CB = modP(C * B);
    const x3p = modP(DA + CB);
    x3 = modP(x3p * x3p);
    const z3p = modP(DA - CB);
    z3 = modP(x1 * modP(z3p * z3p));
    x2 = modP(AA * BB);
    z2 = modP(E * modP(AA + modP(A24 * E)));
  }
  if (swap) {
    [x2, x3] = [x3, x2];
    [z2, z3] = [z3, z2];
  }
  const out = encodeLE256(modP(x2 * powP(z2, P25519 - 2n)));
  return out;
}

const X25519_BASEPOINT = new Uint8Array(32);
X25519_BASEPOINT[0] = 9;

export function x25519PublicKey(secretBytes) {
  return x25519(secretBytes, X25519_BASEPOINT);
}

// --- ChaCha20-Poly1305 (RFC 8439) ---

function rotl32(v, n) {
  return ((v << n) | (v >>> (32 - n))) >>> 0;
}

function quarterRound(s, a, b, c, d) {
  s[a] = (s[a] + s[b]) >>> 0; s[d] = rotl32(s[d] ^ s[a], 16);
  s[c] = (s[c] + s[d]) >>> 0; s[b] = rotl32(s[b] ^ s[c], 12);
  s[a] = (s[a] + s[b]) >>> 0; s[d] = rotl32(s[d] ^ s[a], 8);
  s[c] = (s[c] + s[d]) >>> 0; s[b] = rotl32(s[b] ^ s[c], 7);
}

function chacha20Block(key, counter, nonce) {
  const kv = new DataView(key.buffer, key.byteOffset, 32);
  const nv = new DataView(nonce.buffer, nonce.byteOffset, 12);
  const init = new Uint32Array([
    0x61707865, 0x3320646e, 0x79622d32, 0x6b206574,
    kv.getUint32(0, true), kv.getUint32(4, true), kv.getUint32(8, true), kv.getUint32(12, true),
    kv.getUint32(16, true), kv.getUint32(20, true), kv.getUint32(24, true), kv.getUint32(28, true),
    counter >>> 0,
    nv.getUint32(0, true), nv.getUint32(4, true), nv.getUint32(8, true),
  ]);
  const s = new Uint32Array(init);
  for (let i = 0; i < 10; i++) {
    quarterRound(s, 0, 4, 8, 12);
    quarterRound(s, 1, 5, 9, 13);
    quarterRound(s, 2, 6, 10, 14);
    quarterRound(s, 3, 7, 11, 15);
    quarterRound(s, 0, 5, 10, 15);
    quarterRound(s, 1, 6, 11, 12);
    quarterRound(s, 2, 7, 8, 13);
    quarterRound(s, 3, 4, 9, 14);
  }
  const out = new Uint8Array(64);
  const ov = new DataView(out.buffer);
  for (let i = 0; i < 16; i++) ov.setUint32(i * 4, (s[i] + init[i]) >>> 0, true);
  init.fill(0);
  s.fill(0);
  return out;
}

function chacha20Xor(key, counter, nonce, input) {
  const out = new Uint8Array(input.length);
  let ctr = counter >>> 0;
  for (let off = 0; off < input.length; off += 64) {
    const block = chacha20Block(key, ctr, nonce);
    ctr = (ctr + 1) >>> 0;
    const end = Math.min(64, input.length - off);
    for (let i = 0; i < end; i++) out[off + i] = input[off + i] ^ block[i];
    block.fill(0);
  }
  return out;
}

const POLY_P = (1n << 130n) - 5n;

function poly1305Tag(otk32, ciphertext) {
  const rBytes = new Uint8Array(otk32.subarray(0, 16));
  rBytes[3] &= 15; rBytes[7] &= 15; rBytes[11] &= 15; rBytes[15] &= 15;
  rBytes[4] &= 252; rBytes[8] &= 252; rBytes[12] &= 252;
  let r = 0n, s = 0n;
  for (let i = 15; i >= 0; i--) {
    r = (r << 8n) | BigInt(rBytes[i]);
    s = (s << 8n) | BigInt(otk32[16 + i]);
  }
  rBytes.fill(0);

  let acc = 0n;
  const feed = (buf) => {
    for (let off = 0; off < buf.length; off += 16) {
      const end = Math.min(off + 16, buf.length);
      let n = 1n;
      for (let i = end - 1; i >= off; i--) n = (n << 8n) | BigInt(buf[i]);
      acc = ((acc + n) * r) % POLY_P;
    }
  };

  // age always uses empty AAD: macData = ciphertext || pad16(ciphertext) || u64le(0) || u64le(ctLen)
  const padLen = (16 - (ciphertext.length % 16)) % 16;
  const tail = new Uint8Array(padLen + 16);
  const tv = new DataView(tail.buffer);
  const ctLen = BigInt(ciphertext.length);
  tv.setUint32(padLen + 8, Number(ctLen & 0xffffffffn), true);
  tv.setUint32(padLen + 12, Number((ctLen >> 32n) & 0xffffffffn), true);

  if (ciphertext.length > 0) {
    const full = ciphertext.length - (ciphertext.length % 16);
    if (full > 0) feed(ciphertext.subarray(0, full));
    const remLen = ciphertext.length - full;
    if (remLen > 0) {
      const block = new Uint8Array(16);
      block.set(ciphertext.subarray(full));
      feed(block);
    }
  }
  feed(tail.subarray(padLen));

  const tagVal = (acc + s) & ((1n << 128n) - 1n);
  const tag = new Uint8Array(16);
  let x = tagVal;
  for (let i = 0; i < 16; i++) {
    tag[i] = Number(x & 0xffn);
    x >>= 8n;
  }
  return tag;
}

export function chacha20Poly1305Seal(key, nonce, plaintext) {
  const otkBlock = chacha20Block(key, 0, nonce);
  const otk = otkBlock.subarray(0, 32);
  const ct = chacha20Xor(key, 1, nonce, plaintext);
  const tag = poly1305Tag(otk, ct);
  otkBlock.fill(0);
  const out = new Uint8Array(ct.length + 16);
  out.set(ct, 0);
  out.set(tag, ct.length);
  return out;
}

export function chacha20Poly1305Open(key, nonce, sealed) {
  if (sealed.length < 16) throw new Error('ciphertext too short');
  const ct = sealed.subarray(0, sealed.length - 16);
  const tag = sealed.subarray(sealed.length - 16);
  const otkBlock = chacha20Block(key, 0, nonce);
  const otk = otkBlock.subarray(0, 32);
  const expected = poly1305Tag(otk, ct);
  otkBlock.fill(0);
  if (!ctEqual(tag, expected)) {
    expected.fill(0);
    throw new Error('authentication failed');
  }
  expected.fill(0);
  return chacha20Xor(key, 1, nonce, ct);
}

// --- X-Wing KEM (ML-KEM-768 + X25519) & RFC 9180 HPKE Base Mode ---

function hpkeLabeledExtract(salt, label, ikm) {
  const labeled = new Uint8Array(HPKE_V1_PREFIX.length + HPKE_SUITE_ID.length + label.length + ikm.length);
  let p = 0;
  labeled.set(HPKE_V1_PREFIX, p); p += HPKE_V1_PREFIX.length;
  labeled.set(HPKE_SUITE_ID, p); p += HPKE_SUITE_ID.length;
  labeled.set(label, p); p += label.length;
  labeled.set(ikm, p);
  const s = salt && salt.length > 0 ? salt : new Uint8Array(32);
  try {
    return hmacSha256(s, labeled);
  } finally {
    zeroize(labeled);
  }
}

function hpkeLabeledExpand(prk, label, info, len) {
  const labeled = new Uint8Array(2 + HPKE_V1_PREFIX.length + HPKE_SUITE_ID.length + label.length + info.length);
  let p = 0;
  labeled[p++] = (len >>> 8) & 0xff;
  labeled[p++] = len & 0xff;
  labeled.set(HPKE_V1_PREFIX, p); p += HPKE_V1_PREFIX.length;
  labeled.set(HPKE_SUITE_ID, p); p += HPKE_SUITE_ID.length;
  labeled.set(label, p); p += label.length;
  labeled.set(info, p);
  try {
    return hkdfSha256Expand(prk, labeled, len);
  } finally {
    zeroize(labeled);
  }
}

function hpkeKeyScheduleBase(sharedSecret, info) {
  const pskIdHash = hpkeLabeledExtract(HPKE_EMPTY, HPKE_LABEL_PSK_ID_HASH, HPKE_EMPTY);
  const infoHash = hpkeLabeledExtract(HPKE_EMPTY, HPKE_LABEL_INFO_HASH, info);
  const ksContext = new Uint8Array(1 + pskIdHash.length + infoHash.length);
  ksContext[0] = 0x00; // mode_base
  ksContext.set(pskIdHash, 1);
  ksContext.set(infoHash, 1 + pskIdHash.length);
  const secret = hpkeLabeledExtract(sharedSecret, HPKE_LABEL_SECRET, HPKE_EMPTY);
  try {
    const key = hpkeLabeledExpand(secret, HPKE_LABEL_KEY, ksContext, 32);
    const nonce = hpkeLabeledExpand(secret, HPKE_LABEL_BASE_NONCE, ksContext, 12);
    return { key, nonce };
  } finally {
    zeroize(pskIdHash, infoHash, ksContext, secret);
  }
}

function xwingCombiner(ssPQ, ssT, ctT, ekT) {
  const buf = new Uint8Array(32 + 32 + 32 + 32 + XWING_LABEL.length);
  buf.set(ssPQ, 0);
  buf.set(ssT, 32);
  buf.set(ctT, 64);
  buf.set(ekT, 96);
  buf.set(XWING_LABEL, 128);
  try {
    return sha3_256(buf);
  } finally {
    zeroize(buf);
  }
}

function xwingExpandSeed(seed32) {
  if (!(seed32 instanceof Uint8Array) || seed32.length !== 32) {
    throw new TypeError('X-Wing seed must be 32 bytes');
  }
  const expanded = shake256(seed32, 96);
  const seedPQ = expanded.subarray(0, 64);
  const skT = new Uint8Array(expanded.subarray(64, 96));
  const { encapsulationKey: ekPQ, decapsulationKey: dkPQ } = mlkem768KeyGen(seedPQ);
  zeroize(expanded);
  const ekT = x25519PublicKey(skT);
  const pkR = new Uint8Array(XWING_PK_BYTES);
  pkR.set(ekPQ, 0);
  pkR.set(ekT, MLKEM768_EK_BYTES);
  return { ekPQ, dkPQ, skT, ekT, pkR };
}

export function xwingPublicKey(seed32) {
  const { dkPQ, skT, pkR } = xwingExpandSeed(seed32);
  zeroize(dkPQ, skT);
  return pkR;
}

function xwingEncap(pkR) {
  if (!(pkR instanceof Uint8Array) || pkR.length !== XWING_PK_BYTES) {
    throw new TypeError('X-Wing public key must be 1216 bytes');
  }
  const ekPQ = pkR.subarray(0, MLKEM768_EK_BYTES);
  const ekT = pkR.subarray(MLKEM768_EK_BYTES, XWING_PK_BYTES);
  mlkem768ValidateEK(ekPQ);
  const pqRand = randomBytes(32);
  const skE = randomBytes(32);
  let ctPQ, ssPQ, ctT, ssT;
  try {
    ({ ciphertext: ctPQ, sharedSecret: ssPQ } = mlkem768Encaps(ekPQ, pqRand));
    ctT = x25519PublicKey(skE);
    ssT = x25519(skE, ekT);
    if (isAllZero(ssT)) throw new Error('low-order X25519 recipient key');
    const ss = xwingCombiner(ssPQ, ssT, ctT, ekT);
    const enc = new Uint8Array(XWING_ENC_BYTES);
    enc.set(ctPQ, 0);
    enc.set(ctT, MLKEM768_CT_BYTES);
    return { enc, ss };
  } finally {
    zeroize(pqRand, skE, ssPQ, ssT);
  }
}

function xwingDecap(enc, seed32) {
  if (!(enc instanceof Uint8Array) || enc.length !== XWING_ENC_BYTES) {
    throw new Error('invalid X-Wing encapsulated key length');
  }
  const { dkPQ, skT, ekT } = xwingExpandSeed(seed32);
  const ctPQ = enc.subarray(0, MLKEM768_CT_BYTES);
  const ctT = enc.subarray(MLKEM768_CT_BYTES, XWING_ENC_BYTES);
  let ssPQ, ssT;
  try {
    ssPQ = mlkem768Decaps(dkPQ, ctPQ);
    ssT = x25519(skT, ctT);
    if (isAllZero(ssT)) throw new Error('low-order X25519 ephemeral key');
    return xwingCombiner(ssPQ, ssT, ctT, ekT);
  } finally {
    zeroize(dkPQ, skT, ssPQ, ssT);
  }
}

// --- Public age identity / recipient helpers ---

export function encodeAgePQPublicKey(pubBytes) {
  if (!(pubBytes instanceof Uint8Array) || pubBytes.length !== XWING_PK_BYTES) {
    throw new TypeError('PQ public key must be 1216 bytes');
  }
  return bech32Encode('age1pq', pubBytes);
}

export function decodeAgePQPublicKey(recipient) {
  if (typeof recipient !== 'string' || recipient !== recipient.toLowerCase()) {
    throw new Error('invalid age PQ public key');
  }
  const { hrp, bytes } = bech32Decode(recipient);
  if (hrp !== 'age1pq' || bytes.length !== XWING_PK_BYTES) {
    throw new Error('invalid age PQ public key');
  }
  mlkem768ValidateEK(bytes.subarray(0, MLKEM768_EK_BYTES));
  return bytes;
}

export function isValidAgePQPublicKey(recipient) {
  try {
    decodeAgePQPublicKey(recipient);
    return true;
  } catch {
    return false;
  }
}

export function encodeAgeX25519PublicKey(pubBytes) {
  if (!(pubBytes instanceof Uint8Array) || pubBytes.length !== 32) {
    throw new TypeError('X25519 public key must be 32 bytes');
  }
  return bech32Encode('age', pubBytes);
}

export function decodeAgeX25519PublicKey(recipient) {
  if (typeof recipient !== 'string' || recipient !== recipient.toLowerCase()) {
    throw new Error('invalid age X25519 public key');
  }
  const { hrp, bytes } = bech32Decode(recipient);
  if (hrp !== 'age' || bytes.length !== 32) throw new Error('invalid age X25519 public key');
  return bytes;
}

export function isValidAgeX25519PublicKey(recipient) {
  try {
    decodeAgeX25519PublicKey(recipient);
    return true;
  } catch {
    return false;
  }
}

export function encodeAgePublicKey(pubBytes) {
  if (pubBytes instanceof Uint8Array && pubBytes.length === XWING_PK_BYTES) {
    return encodeAgePQPublicKey(pubBytes);
  }
  if (pubBytes instanceof Uint8Array && pubBytes.length === 32) {
    return encodeAgeX25519PublicKey(pubBytes);
  }
  throw new TypeError('public key must be 1216 bytes (PQ) or 32 bytes (X25519)');
}

export function decodeAgePublicKey(recipient) {
  if (typeof recipient !== 'string' || recipient !== recipient.toLowerCase()) {
    throw new Error('invalid age public key');
  }
  const { hrp, bytes } = bech32Decode(recipient);
  if (hrp === 'age1pq' && bytes.length === XWING_PK_BYTES) {
    mlkem768ValidateEK(bytes.subarray(0, MLKEM768_EK_BYTES));
    return bytes;
  }
  if (hrp === 'age' && bytes.length === 32) return bytes;
  throw new Error('invalid age public key');
}

export function isValidAgePublicKey(recipient) {
  try {
    decodeAgePublicKey(recipient);
    return true;
  } catch {
    return false;
  }
}

export function encodeAgePQSecretKey(seedBytes) {
  if (!(seedBytes instanceof Uint8Array) || seedBytes.length !== 32) {
    throw new TypeError('PQ secret seed must be 32 bytes');
  }
  return bech32Encode('age-secret-key-pq-', seedBytes).toUpperCase();
}

export function decodeAgePQSecretKey(identity) {
  if (typeof identity !== 'string' || identity !== identity.toUpperCase()) {
    throw new Error('invalid age PQ secret key');
  }
  const { hrp, bytes } = bech32Decode(identity);
  if (hrp !== 'age-secret-key-pq-' || bytes.length !== 32) {
    throw new Error('invalid age PQ secret key');
  }
  return bytes;
}

export function isValidAgePQSecretKey(identity) {
  try {
    decodeAgePQSecretKey(identity);
    return true;
  } catch {
    return false;
  }
}

export function encodeAgeX25519SecretKey(secretBytes) {
  if (!(secretBytes instanceof Uint8Array) || secretBytes.length !== 32) {
    throw new TypeError('X25519 secret key must be 32 bytes');
  }
  return bech32Encode('age-secret-key-', secretBytes).toUpperCase();
}

export function decodeAgeX25519SecretKey(identity) {
  if (typeof identity !== 'string' || identity !== identity.toUpperCase()) {
    throw new Error('invalid age X25519 secret key');
  }
  const { hrp, bytes } = bech32Decode(identity);
  if (hrp !== 'age-secret-key-' || bytes.length !== 32) {
    throw new Error('invalid age X25519 secret key');
  }
  return bytes;
}

export function parseAgeSecretKey(identity) {
  if (typeof identity !== 'string' || identity !== identity.toUpperCase()) {
    throw new Error('invalid age secret key');
  }
  const { hrp, bytes } = bech32Decode(identity);
  if (hrp === 'age-secret-key-pq-' && bytes.length === 32) {
    return { kind: 'pq', secretBytes: bytes };
  }
  if (hrp === 'age-secret-key-' && bytes.length === 32) {
    return { kind: 'x25519', secretBytes: bytes };
  }
  throw new Error('invalid age secret key');
}

export function encodeAgeSecretKey(secretBytes, kind = 'pq') {
  return kind === 'x25519'
    ? encodeAgeX25519SecretKey(secretBytes)
    : encodeAgePQSecretKey(secretBytes);
}

export function decodeAgeSecretKey(identity) {
  return parseAgeSecretKey(identity).secretBytes;
}

export function isValidAgeSecretKey(identity) {
  try {
    decodeAgeSecretKey(identity);
    return true;
  } catch {
    return false;
  }
}

export function agePQPublicKeyFromSecretBytes(seedBytes) {
  return encodeAgePQPublicKey(xwingPublicKey(seedBytes));
}

export function ageX25519PublicKeyFromSecretBytes(secretBytes) {
  return encodeAgeX25519PublicKey(x25519PublicKey(secretBytes));
}

export function agePublicKeyFromSecretBytes(secretBytes, kind = 'pq') {
  return kind === 'x25519'
    ? ageX25519PublicKeyFromSecretBytes(secretBytes)
    : agePQPublicKeyFromSecretBytes(secretBytes);
}

export function generateAgeX25519Keypair() {
  const secretBytes = randomBytes(32);
  const publicBytes = x25519PublicKey(secretBytes);
  return {
    kind: 'x25519',
    secretBytes,
    publicKey: encodeAgeX25519PublicKey(publicBytes),
    secretKey: encodeAgeX25519SecretKey(secretBytes),
  };
}

export function generateAgeKeypair() {
  const secretBytes = randomBytes(32);
  const publicBytes = xwingPublicKey(secretBytes);
  return {
    kind: 'pq',
    secretBytes,
    publicKey: encodeAgePQPublicKey(publicBytes),
    secretKey: encodeAgePQSecretKey(secretBytes),
  };
}

// --- age v1 / v1.3 header & STREAM encrypt / decrypt ---

function makeStreamNonce(counter, isFinal) {
  const n = new Uint8Array(12);
  let c = BigInt(counter);
  for (let i = 10; i >= 0; i--) {
    n[i] = Number(c & 0xffn);
    c >>= 8n;
  }
  if (c !== 0n) throw new Error('STREAM chunk counter overflow');
  n[11] = isFinal ? 1 : 0;
  return n;
}

export function ageEncrypt(plaintext, recipientPublicKey) {
  if (!(plaintext instanceof Uint8Array)) throw new TypeError('plaintext must be Uint8Array');
  const recipientPub = decodeAgePublicKey(recipientPublicKey);
  const isPQ = recipientPub.length === XWING_PK_BYTES;
  const fileKey = randomBytes(16);
  let ephemeralSecret, shared, salt, wrapKey, wrapNonce, hmacKey, payloadKey;

  try {
    let headerNoMac;
    if (isPQ) {
      const encap = xwingEncap(recipientPub);
      shared = encap.ss;
      const ks = hpkeKeyScheduleBase(shared, PQ_HPKE_INFO);
      wrapKey = ks.key;
      wrapNonce = ks.nonce;
      const wrappedFileKey = chacha20Poly1305Seal(wrapKey, wrapNonce, fileKey);
      headerNoMac = `${AGE_VERSION_LINE}\n-> mlkem768x25519 ${base64NoPadEncode(encap.enc)}\n${base64NoPadEncode(wrappedFileKey)}\n---`;
    } else {
      ephemeralSecret = randomBytes(32);
      const ephemeralPub = x25519PublicKey(ephemeralSecret);
      shared = x25519(ephemeralSecret, recipientPub);
      if (isAllZero(shared)) throw new Error('low-order X25519 recipient key');

      salt = new Uint8Array(64);
      salt.set(ephemeralPub, 0);
      salt.set(recipientPub, 32);
      wrapKey = hkdfSha256(shared, salt, X25519_INFO, 32);
      const wrappedFileKey = chacha20Poly1305Seal(wrapKey, ZERO_NONCE_12, fileKey);
      headerNoMac = `${AGE_VERSION_LINE}\n-> X25519 ${base64NoPadEncode(ephemeralPub)}\n${base64NoPadEncode(wrappedFileKey)}\n---`;
    }

    hmacKey = hkdfSha256(fileKey, null, HEADER_INFO, 32);
    const mac = hmacSha256(hmacKey, new TextEncoder().encode(headerNoMac));
    const headerBytes = new TextEncoder().encode(`${headerNoMac} ${base64NoPadEncode(mac)}\n`);

    const streamNonce = randomBytes(16);
    payloadKey = hkdfSha256(fileKey, streamNonce, PAYLOAD_INFO, 32);

    const chunkCount = plaintext.length === 0 ? 1 : Math.ceil(plaintext.length / AGE_CHUNK_SIZE);
    const out = new Uint8Array(headerBytes.length + 16 + plaintext.length + chunkCount * AGE_TAG_SIZE);
    let outPos = 0;
    out.set(headerBytes, outPos); outPos += headerBytes.length;
    out.set(streamNonce, outPos); outPos += 16;

    if (plaintext.length === 0) {
      const enc = chacha20Poly1305Seal(payloadKey, makeStreamNonce(0, true), new Uint8Array(0));
      out.set(enc, outPos);
    } else {
      let chunkIndex = 0;
      for (let off = 0; off < plaintext.length; off += AGE_CHUNK_SIZE) {
        const end = Math.min(off + AGE_CHUNK_SIZE, plaintext.length);
        const isFinal = end === plaintext.length;
        const enc = chacha20Poly1305Seal(payloadKey, makeStreamNonce(chunkIndex++, isFinal), plaintext.subarray(off, end));
        out.set(enc, outPos);
        outPos += enc.length;
      }
    }
    return out;
  } finally {
    zeroize(fileKey, ephemeralSecret, shared, salt, wrapKey, wrapNonce, hmacKey, payloadKey);
  }
}

// Parses an age v1 header from a Uint8Array (either a full file or a head slice).
// Returns { stanzas, mac, headerNoMacBytes, payloadOffset }.
export function parseAgeHeader(bytes) {
  if (!(bytes instanceof Uint8Array) || bytes.length < 32) {
    throw new Error('not an age file');
  }
  // Scan ASCII lines up to the `--- <mac>\n` line (cap at 64 KiB).
  const limit = Math.min(bytes.length, 65536);
  const lines = [];
  let pos = 0;
  let macLineStart = -1;
  let payloadOffset = -1;

  while (pos < limit) {
    const nl = bytes.indexOf(0x0a, pos);
    if (nl < 0 || nl >= limit) break;
    // Reject CR or non-printable ASCII in age header.
    for (let i = pos; i < nl; i++) {
      if (bytes[i] < 0x20 || bytes[i] > 0x7e) throw new Error('invalid age header characters');
    }
    const line = new TextDecoder('ascii').decode(bytes.subarray(pos, nl));
    lines.push(line);
    if (line.startsWith('--- ')) {
      macLineStart = pos;
      payloadOffset = nl + 1;
      break;
    }
    pos = nl + 1;
  }
  if (payloadOffset < 0 || lines.length < 4) throw new Error('incomplete age header');
  if (lines[0] !== AGE_VERSION_LINE) throw new Error('unsupported age version');

  const macLine = lines[lines.length - 1];
  const macB64 = macLine.slice(4);
  if (macB64.length !== 43) throw new Error('invalid age header MAC');
  const mac = base64NoPadDecode(macB64);
  if (mac.length !== 32) throw new Error('invalid age header MAC length');

  // Parse stanzas (`-> <type> <args...>` followed by base64 body lines, final line < 64 chars).
  const stanzas = [];
  let i = 1;
  while (i < lines.length - 1) {
    const head = lines[i];
    if (!head.startsWith('-> ')) throw new Error('invalid age stanza header');
    const args = head.slice(3).split(' ');
    if (args.length === 0 || args.some((a) => a.length === 0)) throw new Error('invalid age stanza args');
    i++;
    const bodyLines = [];
    while (i < lines.length - 1 && !lines[i].startsWith('-> ')) {
      const bl = lines[i];
      if (bl.length > 64) throw new Error('age stanza line too long');
      bodyLines.push(bl);
      i++;
      if (bl.length < 64) break;
    }
    if (bodyLines.length === 0 || bodyLines[bodyLines.length - 1].length === 64) {
      throw new Error('unterminated age stanza');
    }
    const body = base64NoPadDecode(bodyLines.join(''));
    stanzas.push({ type: args[0], args: args.slice(1), body });
  }
  if (stanzas.length === 0) throw new Error('no age stanzas');

  // Header bytes up to and including `---` (without the space and MAC).
  const headerNoMacBytes = bytes.subarray(0, macLineStart + 3);
  return { stanzas, mac, headerNoMacBytes, payloadOffset };
}

export function ageDecrypt(ciphertext, secretKeyOrBytes) {
  if (!(ciphertext instanceof Uint8Array)) throw new TypeError('ciphertext must be Uint8Array');
  let secretBytes;
  let keyKind = null; // 'pq' | 'x25519' | null (raw 32-byte key tries matching stanza types)
  if (typeof secretKeyOrBytes === 'string') {
    const parsed = parseAgeSecretKey(secretKeyOrBytes);
    secretBytes = parsed.secretBytes;
    keyKind = parsed.kind;
  } else {
    secretBytes = new Uint8Array(secretKeyOrBytes);
  }
  if (!(secretBytes instanceof Uint8Array) || secretBytes.length !== 32) {
    throw new TypeError('secret key must be 32 bytes or AGE-SECRET-KEY-(PQ-)1...');
  }

  let recipientPubX25519, fileKey, hmacKey, payloadKey;
  try {
    const { stanzas, mac, headerNoMacBytes, payloadOffset } = parseAgeHeader(ciphertext);

    for (const stanza of stanzas) {
      if (stanza.type === 'mlkem768x25519' && (keyKind === null || keyKind === 'pq')) {
        if (stanza.args.length !== 1 || stanza.body.length !== 32) continue;
        let enc;
        try {
          enc = base64NoPadDecode(stanza.args[0]);
        } catch {
          continue;
        }
        if (enc.length !== XWING_ENC_BYTES) continue;
        let shared, wrapKey, wrapNonce;
        try {
          shared = xwingDecap(enc, secretBytes);
          const ks = hpkeKeyScheduleBase(shared, PQ_HPKE_INFO);
          wrapKey = ks.key;
          wrapNonce = ks.nonce;
          const unwrapped = chacha20Poly1305Open(wrapKey, wrapNonce, stanza.body);
          if (unwrapped.length === 16) {
            fileKey = unwrapped;
            break;
          }
          zeroize(unwrapped);
        } catch {
          // Stanza not for this identity.
        } finally {
          zeroize(shared, wrapKey, wrapNonce);
        }
      } else if (stanza.type === 'X25519' && (keyKind === null || keyKind === 'x25519')) {
        if (stanza.args.length !== 1 || stanza.body.length !== 32) continue;
        let epk;
        try {
          epk = base64NoPadDecode(stanza.args[0]);
        } catch {
          continue;
        }
        if (epk.length !== 32) continue;
        if (!recipientPubX25519) recipientPubX25519 = x25519PublicKey(secretBytes);
        let shared, salt, wrapKey;
        try {
          shared = x25519(secretBytes, epk);
          if (isAllZero(shared)) continue;
          salt = new Uint8Array(64);
          salt.set(epk, 0);
          salt.set(recipientPubX25519, 32);
          wrapKey = hkdfSha256(shared, salt, X25519_INFO, 32);
          const unwrapped = chacha20Poly1305Open(wrapKey, ZERO_NONCE_12, stanza.body);
          if (unwrapped.length === 16) {
            fileKey = unwrapped;
            break;
          }
          zeroize(unwrapped);
        } catch {
          // Stanza not for this identity.
        } finally {
          zeroize(shared, salt, wrapKey);
        }
      }
    }
    if (!fileKey) throw new Error('no matching age identity');

    hmacKey = hkdfSha256(fileKey, null, HEADER_INFO, 32);
    const expectedMac = hmacSha256(hmacKey, headerNoMacBytes);
    const macOk = ctEqual(mac, expectedMac);
    zeroize(expectedMac);
    if (!macOk) throw new Error('age header MAC mismatch');

    if (ciphertext.length < payloadOffset + 16 + AGE_TAG_SIZE) {
      throw new Error('truncated age payload');
    }
    const streamNonce = ciphertext.subarray(payloadOffset, payloadOffset + 16);
    payloadKey = hkdfSha256(fileKey, streamNonce, PAYLOAD_INFO, 32);

    const payload = ciphertext.subarray(payloadOffset + 16);
    const chunks = [];
    let totalPlain = 0;
    let pos = 0;
    let chunkIndex = 0;

    while (pos < payload.length) {
      const remaining = payload.length - pos;
      const isLast = remaining <= AGE_ENC_CHUNK_SIZE;
      const chunkLen = isLast ? remaining : AGE_ENC_CHUNK_SIZE;
      const chunk = payload.subarray(pos, pos + chunkLen);

      let plain;
      if (isLast) {
        // Try final flag first; if remaining === AGE_ENC_CHUNK_SIZE it MUST be final because no bytes follow.
        plain = chacha20Poly1305Open(payloadKey, makeStreamNonce(chunkIndex, true), chunk);
        if (chunkIndex > 0 && plain.length === 0) {
          zeroize(plain);
          throw new Error('invalid empty final age STREAM chunk');
        }
      } else {
        plain = chacha20Poly1305Open(payloadKey, makeStreamNonce(chunkIndex, false), chunk);
      }
      chunks.push(plain);
      totalPlain += plain.length;
      pos += chunkLen;
      chunkIndex++;
    }

    const out = new Uint8Array(totalPlain);
    let outPos = 0;
    for (const c of chunks) {
      out.set(c, outPos);
      outPos += c.length;
      c.fill(0);
    }
    return out;
  } finally {
    zeroize(secretBytes, recipientPubX25519, fileKey, hmacKey, payloadKey);
  }
}
