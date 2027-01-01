// The combine page's state (DMS3 + age v1 X25519), with no DOM, so Node tests
// run the exact same state machine the browser recovery page does. Plain ESM.
//
// State: { cards, setId, needed, have, secretBytes, secretKey, publicKey, message }
//   cards       [{ text, setId, shares, key }] in the order entered; `text` is
//               kept only in page memory to recombine, never rendered.
//   secretBytes 32-byte Uint8Array X25519 secret key (once threshold is met)
//   secretKey   `AGE-SECRET-KEY-1...` Bech32 identity (once threshold is met)
//   publicKey   `age1...` public key (once threshold is met)
//   message     { kind: 'ok' | 'info' | 'error', text } or null.

import { decodeCard, combineCards } from './payload.js';
import { parseAgeSecretKey, encodeAgeSecretKey, agePublicKeyFromSecretBytes } from './age.js';

export function initialState() {
  return {
    cards: [],
    setId: null,
    needed: null,
    have: 0,
    directKey: false,
    secretBytes: null,
    secretKey: null,
    publicKey: null,
    message: null,
  };
}

// "Start over" wipes any recovered secret bytes and resets state cleanly.
export function startOver(prevState = null) {
  if (prevState?.secretBytes instanceof Uint8Array) prevState.secretBytes.fill(0);
  return initialState();
}

const plural = (n, word) => `${n} ${word}${n === 1 ? '' : 's'}`;
const msg = (kind, text) => ({ kind, text });

export function errorText(code, { setId = null, otherSetId = null } = {}) {
  switch (code) {
    case 'bad_checksum':
      return "That key didn’t read correctly. Check for a typo, or try scanning again.";
    case 'bad_version':
      return "That key is in an older or unrecognised format. Current Baton Keys recovery keys start with DMS4 (or DMS3 for earlier vaults).";
    case 'bad_format':
      return "That doesn’t look like a complete recovery key. Check that all of the text was copied, from DMS4 (or DMS3) at the start to the last group of letters at the end.";
    case 'mixed_sets':
      if (setId && otherSetId) {
        return `This key is from a different set (${setId}) than the others (${otherSetId}). ` +
          'Keys only combine with keys from the same set—look for the set ID printed on each key. ' +
          `To use set ${setId} instead, choose “Start over”.`;
      }
      return 'This key is from a different set than the others. Keys only combine with keys from the same set—look for the set ID printed on each key.';
    case 'conflicting_cards':
      return "This key is from the same set but doesn’t fit with the keys already entered. One of them may be damaged or not genuine. " +
        'Choose “Start over” and enter the keys again, one at a time.';
    case 'combine_failed':
      return "These keys didn’t produce a valid recovery key. One of them may be damaged or not genuine. " +
        'Choose “Start over” and try again, or try other keys.';
    case 'bad_secret_key':
      return "That doesn’t look like a valid decryption key (it should start with AGE-SECRET-KEY-PQ-1… or AGE-SECRET-KEY-1…). Check that the whole key was copied.";
    default:
      return 'Something went wrong reading that key. Try again, or choose “Start over”.';
  }
}

function cardKey(card) {
  const xs = card.shares.map((s) => s[s.length - 1]).sort((a, b) => a - b);
  return `${card.setId}:${xs.join(',')}`;
}

export async function addCard(state, rawText) {
  const text = typeof rawText === 'string' ? rawText.trim() : '';
  if (state.secretKey) {
    return { ...state, message: msg('info', 'Your vault key is already reconstructed below. To enter a different set of keys, choose “Start over”.') };
  }
  if (!text) return { ...state, message: msg('error', 'Type or paste the text from a key first.') };

  // Direct reconstructed age secret key (e.g., combined on another device and copied)
  const compact = text.replace(/\s+/g, '').toUpperCase();
  if (compact.startsWith('AGE-SECRET-KEY')) {
    try {
      const { kind, secretBytes } = parseAgeSecretKey(compact);
      const secretKey = encodeAgeSecretKey(secretBytes, kind);
      const publicKey = agePublicKeyFromSecretBytes(secretBytes, kind);
      return {
        cards: [],
        setId: null,
        needed: 0,
        have: 0,
        directKey: true,
        secretBytes,
        secretKey,
        publicKey,
        message: msg('ok', 'Decryption key accepted. Choose your encrypted vault below to unlock it.'),
      };
    } catch {
      return { ...state, message: msg('error', errorText('bad_secret_key')) };
    }
  }

  let card;
  try {
    card = await decodeCard(text);
  } catch (err) {
    return { ...state, message: msg('error', errorText(err?.code)) };
  }
  const key = cardKey(card);
  const shares = card.shares.length;
  for (const s of card.shares) s.fill(0);

  if (state.setId && card.setId !== state.setId) {
    return { ...state, message: msg('error', errorText('mixed_sets', { setId: card.setId, otherSetId: state.setId })) };
  }

  let result;
  try {
    result = await combineCards([...state.cards.map((c) => c.text), text]);
  } catch (err) {
    return { ...state, message: msg('error', errorText(err?.code)) };
  }
  const dup = state.cards.findIndex((c) => c.key === key);
  if (dup >= 0) {
    result.secretBytes?.fill(0);
    return { ...state, message: msg('info', `That key is already in the list (key ${dup + 1}).`) };
  }
  const cards = [...state.cards, { text, setId: card.setId, shares, key }];
  const n = cards.length;
  const next = {
    cards,
    setId: result.setId,
    needed: result.needed,
    have: result.have,
    directKey: false,
    secretBytes: result.secretBytes ?? null,
    secretKey: result.secretKey ?? null,
    publicKey: result.publicKey ?? null,
  };
  if (next.secretKey) {
    return { ...next, message: msg('ok', `Key ${n} added. That’s enough—drop your encrypted vault below to unlock it.`) };
  }
  return { ...next, message: msg('ok', `Key ${n} added (${plural(shares, 'share')}).`) };
}

export function cardLabel(card, index) {
  return `Key ${index + 1} — ${plural(card.shares, 'share')}, set ${card.setId}`;
}

export function progressText(state) {
  if (state.directKey && state.secretKey) return 'Decryption key entered: ready to unlock the vault.';
  if (state.cards.length === 0) return 'No keys entered yet.';
  if (state.secretKey) {
    return state.have === state.needed
      ? `${state.have} of ${state.needed} shares: enough to unlock the vault.`
      : `${state.have} shares entered, ${state.needed} needed: enough to unlock the vault.`;
  }
  const more = state.needed - state.have;
  return `${state.have} of ${state.needed} shares — need ${more} more share${more === 1 ? '' : 's'}.`;
}
