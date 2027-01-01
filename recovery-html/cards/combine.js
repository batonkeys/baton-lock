// The combine & decrypt page (DMS3 + age v1 X25519).
// Family members enter their recovery keys (camera, photo, or typed DMS3 text).
// Once enough shares are entered, the 32-byte X25519 private key is
// reconstructed in memory and verified. They can then drop/choose the
// encrypted `.zip.age` vault right here to decrypt it locally into a standard
// `.zip` that macOS Finder and Windows Explorer open natively—zero network,
// zero storage, zero extra software.

import jsQR from './vendor/jsqr.js';
import { initialState, startOver, addCard, cardLabel, progressText } from './lib/combine-state.js';
import { ageDecrypt } from './lib/age.js';

const $ = (id) => document.getElementById(id);

let state = initialState();
let queue = Promise.resolve();
let epoch = 0;

const UNEXPECTED = 'Something went wrong reading that key. Try again, or choose “Start over”.';

function render() {
  const status = $('c-status');
  status.className = `status${state.message && state.message.kind !== 'error' ? ` ${state.message.kind}` : ''}`;
  status.textContent = state.message ? state.message.text : '';
  $('c-progress').textContent = progressText(state);
  $('c-list').replaceChildren(...state.cards.map((card, i) => {
    const li = document.createElement('li');
    li.textContent = cardLabel(card, i);
    return li;
  }));
  const done = Boolean(state.secretKey);
  $('c-add').hidden = done;
  $('c-result').hidden = !done;
  const adv = $('c-advanced');
  if (adv) adv.hidden = Boolean(state.directKey);
  $('c-secret-key').textContent = done ? state.secretKey : '';
  if (!done) {
    $('c-copy-status').textContent = '';
    $('c-decrypt-status').textContent = '';
  }
  $('c-start-over').hidden = state.cards.length === 0 && !done;
}

function say(text, kind = 'error') {
  state = { ...state, message: { kind, text } };
  render();
}

function run(step) {
  const mine = epoch;
  queue = queue.then(() => step(mine)).catch(() => {
    if (mine === epoch) say(UNEXPECTED);
  });
  return queue;
}

function enter(text) {
  let kind = null;
  return run(async (mine) => {
    const next = await addCard(state, text);
    if (mine !== epoch) {
      next.secretBytes?.fill(0);
      return;
    }
    state = next;
    kind = state.message?.kind ?? null;
    render();
    if (state.secretKey) {
      stopCamera();
      $('c-result').scrollIntoView?.({ block: 'start' });
    }
  }).then(() => kind);
}

let downloadUrl = null;
let downloadUrlTimer = null;
function revokeDownloadUrl() {
  clearTimeout(downloadUrlTimer);
  downloadUrlTimer = null;
  if (downloadUrl) URL.revokeObjectURL(downloadUrl);
  downloadUrl = null;
}

function reset() {
  epoch += 1;
  stopCamera();
  dropPhoto();
  revokeDownloadUrl();
  state = startOver(state);
  $('c-text').value = '';
  $('c-secret-key').replaceChildren();
  $('c-decrypt-status').textContent = '';
  document.getSelection?.()?.removeAllRanges();
  render();
}

// --- typed text ---

$('c-text-add').addEventListener('click', async () => {
  const field = $('c-text');
  const text = field.value;
  const kind = await enter(text);
  if ((kind === 'ok' || kind === 'info') && field.value === text) field.value = '';
});

// --- QR decoding ---

function decodeImage(source, width, height, max, inversion) {
  const k = Math.min(1, max / Math.max(width, height));
  const w = Math.max(1, Math.round(width * k));
  const h = Math.max(1, Math.round(height * k));
  const canvas = document.createElement('canvas');
  canvas.width = w;
  canvas.height = h;
  const g = canvas.getContext('2d', { willReadFrequently: true });
  g.drawImage(source, 0, 0, w, h);
  const data = g.getImageData(0, 0, w, h);
  const code = jsQR(data.data, w, h, { inversionAttempts: inversion });
  data.data.fill(0);
  canvas.width = 0;
  return code ? code.data : null;
}

// --- camera ---

let camera = null;

function stopCamera() {
  if (!camera) return;
  clearTimeout(camera.timer);
  for (const track of camera.stream.getTracks()) track.stop();
  camera = null;
  const video = $('c-video');
  video.srcObject = null;
  video.hidden = true;
  $('c-camera-hint').hidden = true;
  $('c-camera').hidden = false;
  $('c-camera-stop').hidden = true;
}

async function startCamera() {
  if (camera) return;
  const mine = epoch;
  if (!navigator.mediaDevices?.getUserMedia) {
    say('This browser can’t use the camera on this page. Choose a photo of the key, or type its text, instead.');
    return;
  }
  let stream;
  try {
    stream = await navigator.mediaDevices.getUserMedia({ video: { facingMode: { ideal: 'environment' } }, audio: false });
  } catch {
    if (mine === epoch) say('The camera couldn’t be opened (or permission was refused). Choose a photo of the key, or type its text, instead.');
    return;
  }
  if (mine !== epoch || camera || state.secretKey || document.visibilityState === 'hidden') {
    for (const track of stream.getTracks()) track.stop();
    return;
  }
  const cam = { stream, timer: null, seen: new Set() };
  camera = cam;
  const video = $('c-video');
  video.srcObject = stream;
  video.hidden = false;
  $('c-camera-hint').hidden = false;
  $('c-camera').hidden = true;
  $('c-camera-stop').hidden = false;
  await video.play().catch(() => {});
  if (camera !== cam) return;
  const tick = async () => {
    if (camera !== cam) return;
    if (video.videoWidth) {
      let text;
      try {
        text = decodeImage(video, video.videoWidth, video.videoHeight, 1000, 'dontInvert');
      } catch {
        stopCamera();
        say('The camera picture couldn’t be read. Try the camera again, choose a photo of the key, or type its text.');
        return;
      }
      if (text && !cam.seen.has(text)) {
        cam.seen.add(text);
        await enter(text);
      }
    }
    if (camera === cam) cam.timer = setTimeout(tick, 250);
  };
  tick();
}

$('c-camera').addEventListener('click', startCamera);
$('c-camera-stop').addEventListener('click', stopCamera);
document.addEventListener('visibilitychange', () => {
  if (document.visibilityState === 'hidden') stopCamera();
});

// --- photo ---

let photo = null;
let photoSeq = 0;

function dropPhoto() {
  const p = photo;
  photo = null;
  p?.close();
}

async function openImage(file, mine) {
  try {
    const bitmap = await createImageBitmap(file);
    if (mine !== epoch) {
      bitmap.close();
      return null;
    }
    return { source: bitmap, width: bitmap.width, height: bitmap.height, close: () => bitmap.close() };
  } catch {
    if (mine !== epoch) return null;
    const url = URL.createObjectURL(file);
    const img = document.createElement('img');
    const close = () => {
      img.removeAttribute('src');
      URL.revokeObjectURL(url);
    };
    const mineOpen = { close };
    dropPhoto();
    photo = mineOpen;
    try {
      img.src = url;
      await img.decode();
    } catch {
      if (photo === mineOpen) photo = null;
      close();
      return null;
    }
    if (photo !== mineOpen) {
      close();
      return null;
    }
    photo = null;
    if (mine !== epoch) {
      close();
      return null;
    }
    return { source: img, width: img.naturalWidth, height: img.naturalHeight, close };
  }
}

$('c-photo').addEventListener('change', async (e) => {
  const input = e.target;
  const file = input.files?.[0];
  input.value = '';
  if (!file) return;
  const mine = epoch;
  const seq = ++photoSeq;
  say('Looking for the code in the photo…', 'info');
  const image = await openImage(file, mine);
  if (mine !== epoch || seq !== photoSeq) {
    image?.close();
    return;
  }
  if (!image) {
    say('That photo couldn’t be opened. Try another photo, or type the key’s text instead.');
    return;
  }
  let text = null;
  try {
    for (const max of [1600, 1000, 2400]) {
      text = decodeImage(image.source, image.width, image.height, max, 'attemptBoth');
      if (text) break;
    }
  } catch {
    if (mine === epoch && seq === photoSeq) say('That photo couldn’t be read. Try another photo, or type the key’s text instead.');
    return;
  } finally {
    image.close();
  }
  if (mine !== epoch || seq !== photoSeq) return;
  if (text) await enter(text);
  else say('No key code was found in that photo. Try a closer, sharper photo of one key in good light, or type the key’s text instead.');
});

// --- In-browser `.zip.age` vault decryption -> plain `.zip` download ---

function decryptedFileName(rawName) {
  const base = String(rawName || 'baton-vault.zip.age').replace(/^.*[\\/]/, '');
  if (base.toLowerCase().endsWith('.age') && base.length > 4) {
    return base.slice(0, -4);
  }
  return base.toLowerCase().endsWith('.zip') ? base : `${base}.zip`;
}

const MAX_BROWSER_DECRYPT = 512 * 1024 * 1024; // 512 MiB browser RAM ceiling

$('c-vault-file').addEventListener('change', async (e) => {
  const input = e.target;
  const file = input.files?.[0];
  input.value = '';
  if (!file || !state.secretBytes) return;

  const mine = epoch;
  const decStatus = $('c-decrypt-status');
  if (file.size > MAX_BROWSER_DECRYPT) {
    decStatus.className = 'status';
    decStatus.textContent = 'This vault is over 512 MB—too large to decrypt safely in browser memory. Expand the decryption key below and unlock it with Baton Lock or the command-line tool.';
    return;
  }
  decStatus.className = 'status info';
  decStatus.textContent = 'Decrypting vault on this device…';

  try {
    const raw = new Uint8Array(await file.arrayBuffer());
    if (mine !== epoch || !state.secretBytes) {
      raw.fill(0);
      return;
    }
    const plain = ageDecrypt(raw, state.secretBytes);
    raw.fill(0);
    if (mine !== epoch) {
      plain.fill(0);
      return;
    }
    revokeDownloadUrl();
    const outName = decryptedFileName(file.name);
    downloadUrl = URL.createObjectURL(new Blob([plain], { type: 'application/zip' }));
    plain.fill(0);
    const a = document.createElement('a');
    a.href = downloadUrl;
    a.download = outName;
    a.hidden = true;
    document.body.append(a);
    a.click();
    a.remove();
    downloadUrlTimer = setTimeout(revokeDownloadUrl, 60_000);
    decStatus.className = 'status ok';
    decStatus.textContent = `Unlocked and downloaded ${outName}. Double-click it to open your files.`;
  } catch {
    if (mine !== epoch) return;
    decStatus.className = 'status';
    decStatus.textContent = 'That file could not be unlocked with these keys. Check that you chose the matching .zip.age vault for this key set.';
  }
});

// --- copy raw age secret key (advanced fallback) ---

$('c-copy').addEventListener('click', async () => {
  if (!state.secretKey) return;
  const status = $('c-copy-status');
  try {
    await navigator.clipboard.writeText(state.secretKey);
    status.className = 'status ok';
    status.textContent = 'Copied. Paste it into Baton Lock, Baton Recover, or a temporary key file for age -d.';
  } catch {
    document.getSelection?.()?.selectAllChildren($('c-secret-key'));
    status.className = 'status';
    status.textContent = 'It couldn’t be copied automatically. The key is now selected: press Ctrl+C (Cmd+C on a Mac) to copy it.';
  }
});

$('c-start-over').addEventListener('click', reset);

globalThis.addEventListener('pagehide', reset);
globalThis.addEventListener('pageshow', (e) => {
  if (e.persisted) reset();
});

render();
