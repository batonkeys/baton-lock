// DMS4 (post-quantum hybrid `mlkem768x25519`) and DMS3 (legacy `X25519`) card
// payload codec and combiner for Baton Keys `age` vaults.
// Plain ESM; works identically in Node.js, HTTPS browsers, and offline file://.
//
// Payload: DMS4/<SETID>/<T>/<V>/<SHARE>.<SHARE>…/<CHECK>
//   (Legacy DMS3/<SETID>/<T>/<V>/<SHARE>.<SHARE>…/<CHECK> remains supported for recovery.)
//   SETID  8 Crockford base32 chars
//   T      decimal threshold, 2–255, no leading zero
//   V      secret verifier: first 10 Crockford base32 chars of
//          SHA-256(UTF-8("DMS4-verifier|" + SETID + "|" + agePQPublicKey))  [DMS4]
//          SHA-256(UTF-8("DMS3-verifier|" + SETID + "|" + agePublicKey))    [DMS3]
//          derived one-way from the 32-byte secret key's public key
//   SHARE  Crockford base32 of the 33-byte shamir-secret-sharing share
//          (32-byte secret seed/scalar share + 1-byte x-coordinate)
//   CHECK  first 6 Crockford base32 chars of SHA-256 over UTF-8 before the last "/"
//
// CHECK catches typos and misreads. V makes combining trustworthy: a recovered
// 32-byte private key is accepted only if its derived public key reproduces V.
// Only QR alphanumeric characters appear.

import { combine } from '../vendor/shamir-secret-sharing.js';
import { encodeBase32, decodeBase32 } from './crockford.js';
import { sha256Pure as sha256Bytes } from './sha256.js';
import {
  agePublicKeyFromSecretBytes,
  encodeAgeSecretKey,
  isValidAgePublicKey,
  isValidAgePQPublicKey,
  isValidAgeX25519PublicKey,
} from './age.js';

export const VERSION = 'DMS4';
export const LEGACY_VERSION = 'DMS3';
export const SUPPORTED_VERSIONS = Object.freeze([VERSION, LEGACY_VERSION]);
export const SECRET_BYTES = 32;
export const SHARE_BYTES = SECRET_BYTES + 1;
const CHECK_LENGTH = 6;
const VERIFIER_LENGTH = 10;
const VERIFIER = /^[0-9A-HJKMNP-TV-Z]{10}$/;
const SET_ID = /^[0-9A-HJKMNP-TV-Z]{8}$/;
const THRESHOLD = /^[1-9][0-9]{0,2}$/;
const BASE32 = /^[0-9A-HJKMNP-TV-Z]+$/;

export const sha256Pure = sha256Bytes;

export class CardError extends Error {
  // code: bad_format | bad_version | bad_checksum | mixed_sets | conflicting_cards | combine_failed
  constructor(code, message) {
    super(message);
    this.name = 'CardError';
    this.code = code;
  }
}

async function sha256Base32(text, length) {
  const bytes = new TextEncoder().encode(text);
  const digest = globalThis.crypto?.subtle
    ? new Uint8Array(await globalThis.crypto.subtle.digest('SHA-256', bytes))
    : sha256Bytes(bytes);
  bytes.fill(0);
  return encodeBase32(digest).slice(0, length);
}

const checksum = (body) => sha256Base32(body, CHECK_LENGTH);

// The verifier every card of a set carries (computed from the set's non-secret
// `age1pq1...` or legacy `age1...` public key, derived one-way from the 32-byte secret).
export async function cardVerifier(setId, publicKey) {
  if (typeof setId !== 'string' || !SET_ID.test(setId)) {
    throw new TypeError('setId must be 8 uppercase Crockford base32 characters');
  }
  if (typeof publicKey !== 'string' || !isValidAgePublicKey(publicKey)) {
    throw new TypeError('publicKey must be a valid age1pq1... or age1... recipient public key');
  }
  const prefix = isValidAgePQPublicKey(publicKey) ? 'DMS4-verifier' : 'DMS3-verifier';
  return sha256Base32(`${prefix}|${setId}|${publicKey}`, VERIFIER_LENGTH);
}

// Constant-time comparison of two equal-length ASCII strings.
function sameText(a, b) {
  if (a.length !== b.length) return false;
  let diff = 0;
  for (let i = 0; i < a.length; i++) diff |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return diff === 0;
}

function normalize(text) {
  return text.toUpperCase().replace(/[\s-]+/g, '').replace(/O/g, '0').replace(/[IL]/g, '1');
}

function sameBytes(a, b) {
  return a.length === b.length && a.every((v, i) => v === b[i]);
}

// Every DMS3 share is exactly 33 bytes (32-byte X25519 scalar share + x-coord).
function shareProblem(shares) {
  if (shares.length === 0) return 'no shares';
  const xs = new Set();
  for (const s of shares) {
    if (s.length !== SHARE_BYTES) return `share must be ${SHARE_BYTES} bytes`;
    const x = s[s.length - 1];
    if (x === 0) return 'share has x-coordinate 0';
    if (xs.has(x)) return 'duplicate share x-coordinate';
    xs.add(x);
  }
  return null;
}

// Needs either `publicKey` (`age1pq1...` or legacy `age1...`) or precomputed `verifier` (exactly one).
export async function encodeCard({ setId, threshold, shares, publicKey, verifier, version }) {
  if (typeof setId !== 'string' || !SET_ID.test(setId)) {
    throw new TypeError('setId must be 8 uppercase Crockford base32 characters');
  }
  if (!Number.isInteger(threshold) || threshold < 2 || threshold > 255) {
    throw new TypeError('threshold must be an integer from 2 to 255');
  }
  if (!Array.isArray(shares) || !shares.every((s) => s instanceof Uint8Array)) {
    throw new TypeError('shares must be an array of Uint8Array');
  }
  const problem = shareProblem(shares);
  if (problem) throw new TypeError(`invalid shares: ${problem}`);
  if ((publicKey === undefined) === (verifier === undefined)) {
    throw new TypeError('give exactly one of publicKey or verifier');
  }
  let ver = version;
  if (publicKey !== undefined) {
    if (typeof publicKey !== 'string' || !isValidAgePublicKey(publicKey)) {
      throw new TypeError('publicKey must be a valid age1pq1... or age1... recipient public key');
    }
    const inferred = isValidAgeX25519PublicKey(publicKey) ? LEGACY_VERSION : VERSION;
    if (ver === undefined) ver = inferred;
    else if (ver !== inferred) throw new TypeError(`version ${ver} does not match publicKey format`);
  } else {
    ver = ver ?? VERSION;
  }
  if (!SUPPORTED_VERSIONS.includes(ver)) {
    throw new TypeError(`version must be one of ${SUPPORTED_VERSIONS.join(', ')}`);
  }
  const v = verifier ?? await cardVerifier(setId, publicKey);
  if (typeof v !== 'string' || !VERIFIER.test(v)) {
    throw new TypeError('verifier must be 10 uppercase Crockford base32 characters');
  }
  const body = `${ver}/${setId}/${threshold}/${v}/${shares.map(encodeBase32).join('.')}`;
  return `${body}/${await checksum(body)}`;
}

export async function decodeCard(text) {
  if (typeof text !== 'string') throw new CardError('bad_format', 'This is not key text.');
  const norm = normalize(text);
  const parts = norm.split('/');
  if (!parts[0].startsWith('DMS')) {
    throw new CardError('bad_format', 'This does not look like a key: it should start with DMS4 (or DMS3).');
  }
  if (parts[0] === 'DMS1' || parts[0] === 'DMS2') {
    throw new CardError('bad_version',
      `This key uses the older ${parts[0]} format, which is no longer supported. Current Baton Keys recovery keys start with DMS4 (or DMS3 for earlier vaults).`);
  }
  if (!SUPPORTED_VERSIONS.includes(parts[0])) {
    if (SUPPORTED_VERSIONS.some((v) => parts[0].startsWith(v))) {
      throw new CardError('bad_format', 'Part of this key is missing or extra; check it was copied completely.');
    }
    throw new CardError('bad_version', `This key uses format ${parts[0].slice(0, 12)}, which this page does not understand.`);
  }
  const version = parts[0];
  if (parts.length !== 6 || parts[5].length !== CHECK_LENGTH) {
    throw new CardError('bad_format', 'Part of this key is missing or extra; check it was copied completely.');
  }
  const body = norm.slice(0, norm.lastIndexOf('/'));
  if ((await checksum(body)) !== parts[5]) {
    throw new CardError('bad_checksum', 'This key has a typo or misread character somewhere; check it carefully.');
  }
  const [, setId, t, verifier, shareText] = parts;
  if (!SET_ID.test(setId)) throw new CardError('bad_format', 'The key set ID is not valid.');
  if (!VERIFIER.test(verifier)) throw new CardError('bad_format', "The key's check code is not valid.");
  const threshold = Number(t);
  if (!THRESHOLD.test(t) || threshold < 2 || threshold > 255) {
    throw new CardError('bad_format', 'The number of shares needed is not valid.');
  }
  const shares = [];
  for (const piece of shareText.split('.')) {
    if (!BASE32.test(piece)) throw new CardError('bad_format', 'A share on this key is not valid.');
    try {
      shares.push(decodeBase32(piece));
    } catch {
      throw new CardError('bad_format', 'A share on this key is not valid.');
    }
  }
  const problem = shareProblem(shares);
  if (problem) throw new CardError('bad_format', `The shares on this key are not valid (${problem}).`);
  return { version, setId, threshold, verifier, shares };
}

export async function combineCards(cardTexts) {
  if (!Array.isArray(cardTexts) || cardTexts.length === 0) {
    throw new CardError('bad_format', 'No keys have been entered.');
  }
  const cards = [];
  for (let i = 0; i < cardTexts.length; i++) {
    try {
      cards.push(await decodeCard(cardTexts[i]));
    } catch (err) {
      if (err instanceof CardError) err.cardIndex = i;
      throw err;
    }
  }

  const { version, setId, threshold, verifier } = cards[0];
  const byX = new Map();
  for (let i = 0; i < cards.length; i++) {
    const card = cards[i];
    if (card.setId !== setId) {
      const err = new CardError('mixed_sets',
        `This key belongs to set ${card.setId}, the others to ${setId}. Only keys from the same set can be combined.`);
      err.cardIndex = i;
      throw err;
    }
    if (card.version !== version) {
      const err = new CardError('conflicting_cards',
        `Keys of set ${setId} disagree on format (${version} and ${card.version}).`);
      err.cardIndex = i;
      throw err;
    }
    if (card.threshold !== threshold) {
      const err = new CardError('conflicting_cards',
        `Keys of set ${setId} disagree on how many shares are needed (${threshold} and ${card.threshold}).`);
      err.cardIndex = i;
      throw err;
    }
    if (card.verifier !== verifier) {
      const err = new CardError('conflicting_cards',
        `Keys of set ${setId} disagree on their check code: they cannot all be genuine keys of one set.`);
      err.cardIndex = i;
      throw err;
    }
    for (const share of card.shares) {
      const x = share[share.length - 1];
      const seen = byX.get(x);
      if (seen === undefined) byX.set(x, share);
      else if (!sameBytes(seen, share)) {
        const err = new CardError('conflicting_cards', `Two keys of set ${setId} hold different versions of the same share.`);
        err.cardIndex = i;
        throw err;
      }
    }
  }

  const unique = [...byX.values()];
  if (shareProblem(unique)) {
    throw new CardError('conflicting_cards', `Keys of set ${setId} hold shares that do not fit together.`);
  }
  const result = { version, setId, needed: threshold, have: unique.length };
  if (unique.length < threshold) return result;

  const keyKind = version === LEGACY_VERSION ? 'x25519' : 'pq';
  let secretBytes = null;
  let publicKey = null;
  try {
    const recovered = await combine(unique);
    if (recovered instanceof Uint8Array && recovered.length === SECRET_BYTES) {
      secretBytes = recovered;
      publicKey = agePublicKeyFromSecretBytes(secretBytes, keyKind);
    } else if (recovered instanceof Uint8Array) {
      recovered.fill(0);
    }
  } catch {
    if (secretBytes) secretBytes.fill(0);
    secretBytes = null;
    publicKey = null;
  }

  const verified = Boolean(
    secretBytes
    && publicKey
    && sameText(await cardVerifier(setId, publicKey), verifier),
  );
  if (!verified) {
    if (secretBytes) secretBytes.fill(0);
    throw new CardError('combine_failed',
      'These keys did not produce a valid recovery key. One of them may be damaged or not genuine.');
  }
  const secretKey = encodeAgeSecretKey(secretBytes, keyKind);
  return { ...result, secretBytes, secretKey, publicKey };
}
