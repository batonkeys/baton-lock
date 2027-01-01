// ESM wrapper for the unmodified jsQR 1.4.0 UMD build (jsQR.umd.js), which ships no ESM build.
// Loaded as a module, the UMD finds no `exports`/`define` and attaches itself to `self.jsQR`
// (browser `self` is the window). Node has no `self`; tests set `globalThis.self = globalThis`
// before importing this file. See VERSIONS.md.
import './jsQR.umd.js';

const jsQR = globalThis.self && globalThis.self.jsQR;
if (typeof jsQR !== 'function') throw new Error('jsQR failed to load');
export default jsQR;
