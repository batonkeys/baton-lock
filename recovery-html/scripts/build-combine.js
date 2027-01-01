// Builds dist/combine-standalone.html: the combine page (cards/combine.html,
// spec §6.8) as one self-contained file that works from file:// with no
// server and no network. Matt keeps it next to the archive and gives it to
// the fallback contact; the app offers it for download (Task 11).
//
// Inlines all of the page's CSS into one <style> and all of its JS (the ES
// module graph from cards/combine.js, including the vendored jsQR, Shamir and
// the EFF wordlist) into one <script type="module">, and adds a CSP <meta>
// that allows exactly those two by hash: no 'unsafe-inline', no other source.
//
// The bundler is deliberately tiny and strict. It handles only the import and
// export forms this fixed module graph uses, and throws on anything else
// (dynamic import, re-exports, import.meta, `export {…}`, `export let/var`,
// `export const a = 1, b = 2`, top-level await), so a change that it can't
// bundle faithfully fails the build instead of producing a broken page. The
// finished bundle is also compiled once (not run) to catch any syntax error.
// Each module becomes an IIFE that returns its exports; modules run once, in
// dependency order, as the browser would run them.
//
// Usage: node scripts/build-combine.js [out-file]   (npm run build:combine)

import { readFileSync, writeFileSync, mkdirSync } from 'node:fs';
import { createHash } from 'node:crypto';
import { Script } from 'node:vm';
import { dirname, relative, resolve, sep } from 'node:path';
import { fileURLToPath } from 'node:url';

const ROOT = fileURLToPath(new URL('..', import.meta.url));
export const DEFAULT_OUT = resolve(ROOT, 'dist', 'combine-standalone.html');

const IDENT = '[A-Za-z_$][\\w$]*';
const LICENSES = [
  ['jsQR 1.4.0', 'cards/vendor/licenses/jsqr-LICENSE'],
  ['shamir-secret-sharing 0.0.4', 'cards/vendor/licenses/shamir-secret-sharing-LICENSE'],
];

const read = (file) => readFileSync(file, 'utf8').replace(/\r\n?/g, '\n');
const rel = (root, file) => relative(root, file).split(sep).join('/');

export const sha256 = (text) => `sha256-${createHash('sha256').update(text, 'utf8').digest('base64')}`;

export function cspFor(scriptHash, styleHash) {
  return `default-src 'none'; script-src '${scriptHash}'; style-src '${styleHash}'; img-src data: blob:; ` +
    "media-src blob:; connect-src 'none'; form-action 'none'; base-uri 'none'";
}

// --- the bundler ---

const IMPORT_FROM = new RegExp(String.raw`^import\s+([^'";]*?)\s+from\s*(['"])([^'"]+)\2[ \t]*;?`, 'gm');
const IMPORT_BARE = /^import\s*(['"])([^'"]+)\1[ \t]*;?/gm;

function fail(file, why) {
  throw new Error(`build-combine: ${file}: ${why}`);
}

// True if the declaration starting at `from` (just after `export const NAME`)
// declares more than one name: a comma outside brackets, strings and comments
// before its closing `;`. Throws if there is no closing `;`.
function multiDeclaration(file, src, from) {
  let depth = 0;
  for (let i = from; i < src.length; i++) {
    const c = src[i];
    if (c === '"' || c === "'" || c === '`') {
      for (i++; i < src.length && src[i] !== c; i++) if (src[i] === '\\') i++;
    } else if (c === '/' && src[i + 1] === '/') {
      while (i < src.length && src[i] !== '\n') i++;
    } else if (c === '/' && src[i + 1] === '*') {
      i = src.indexOf('*/', i + 2);
      if (i < 0) break;
      i++;
    } else if ('([{'.includes(c)) depth++;
    else if (')]}'.includes(c)) depth--;
    else if (depth === 0 && c === ',') return true;
    else if (depth === 0 && c === ';') return false;
  }
  fail(file, 'an exported declaration must end with ";"');
}

// Local names bound by an import clause: "x", "{ a, b as c }", "x, { a }", "* as ns".
function bindings(file, clause, ref) {
  const out = [];
  let m;
  if ((m = clause.match(new RegExp(`^\\*\\s+as\\s+(${IDENT})$`)))) return [`const ${m[1]} = ${ref};`];
  m = clause.match(new RegExp(`^(?:(${IDENT})\\s*(?:,\\s*)?)?(?:\\{([^}]*)\\})?$`));
  if (!m || (!m[1] && m[2] === undefined)) fail(file, `unsupported import clause: ${clause}`);
  if (m[1]) out.push(`const ${m[1]} = ${ref}.default;`);
  if (m[2] !== undefined) {
    const names = m[2].split(',').map((s) => s.trim()).filter(Boolean).map((spec) => {
      const n = spec.match(new RegExp(`^(${IDENT})(?:\\s+as\\s+(${IDENT}))?$`));
      if (!n) fail(file, `unsupported import specifier: ${spec}`);
      return n[2] ? `${n[1]}: ${n[2]}` : n[1];
    });
    if (names.length) out.push(`const { ${names.join(', ')} } = ${ref};`);
  }
  return out;
}

// The relative imports of a module, resolved to files under cards/.
function importsOf(root, file, src) {
  const specs = [...src.matchAll(IMPORT_FROM)].map((m) => m[3]).concat([...src.matchAll(IMPORT_BARE)].map((m) => m[2]));
  return specs.map((spec) => {
    if (!spec.startsWith('./') && !spec.startsWith('../')) fail(rel(root, file), `non-relative import: ${spec}`);
    const target = resolve(dirname(file), spec);
    if (!target.startsWith(resolve(root, 'cards') + sep)) fail(rel(root, file), `import outside cards/: ${spec}`);
    return target;
  });
}

// Modules in dependency order (each after everything it imports), entry last.
function moduleOrder(root, entry) {
  const order = [];
  const state = new Map(); // file -> 'visiting' | 'done'
  const visit = (file, from) => {
    if (state.get(file) === 'done') return;
    if (state.get(file) === 'visiting') fail(rel(root, from), `import cycle through ${rel(root, file)}`);
    state.set(file, 'visiting');
    let src;
    try {
      src = read(file);
    } catch {
      fail(rel(root, from ?? file), `cannot read ${rel(root, file)}`);
    }
    for (const dep of importsOf(root, file, src)) visit(dep, file);
    state.set(file, 'done');
    order.push({ file, src });
  };
  visit(entry, null);
  return order;
}

// One module's source with its imports and exports rewritten, wrapped as an
// IIFE that returns its exports.
function wrapModule(root, { file, src }, refOf, isEntry) {
  const name = rel(root, file);
  let body = src.replace(/^\/\/# sourceMappingURL=.*$/gm, '');
  body = body.replace(IMPORT_FROM, (_, clause, __, spec) =>
    bindings(name, clause.trim(), refOf(resolve(dirname(file), spec))).join(' '));
  body = body.replace(IMPORT_BARE, '');
  if (/^\s*import\b(?!\s*\()/m.test(body)) fail(name, 'an import statement the bundler does not understand');
  if (/\bimport\s*\(/.test(body)) fail(name, 'dynamic import() is not supported');
  if (/\bimport\.meta\b/.test(body)) fail(name, 'import.meta is not supported');

  // `let`/`var` exports could be reassigned (live bindings), which the copy-out can't model.
  if (/^export\s+(let|var)\b/m.test(body)) fail(name, 'export let/var is not supported: export a const');

  const exported = [];
  body = body.replace(new RegExp(`^export\\s+((?:async\\s+)?function\\s*\\*?\\s*|class\\s+|const\\s+)(${IDENT})`, 'gm'),
    (match, kind, id, offset, whole) => {
      if (kind.startsWith('const') && multiDeclaration(name, whole, offset + match.length)) {
        fail(name, `export const ${id} declares more than one name: export each on its own line`);
      }
      exported.push(id);
      return `${kind}${id}`;
    });
  body = body.replace(/^export\s+default\s+(?!(?:async\s+)?function\b|class\b)/gm, () => {
    exported.push('default');
    return 'const __dms_default = ';
  });
  if (/^\s*export\b/m.test(body)) fail(name, 'an export form the bundler does not understand');
  if (isEntry && exported.length) fail(name, 'the entry module must not export anything');
  // Compile (don't run) the module as the IIFE body it becomes. Top-level
  // await can't run inside that (non-async) function, so name it clearly.
  try {
    new Script(`'use strict';(() => {\n${body}\n})`, { filename: name });
  } catch (err) {
    if (/\bawait\b/.test(err.message)) fail(name, 'top-level await is not supported');
    fail(name, `does not compile: ${err.message}`);
  }
  if (new Set(exported).size !== exported.length) fail(name, 'duplicate export');

  const ret = exported.map((id) => (id === 'default' ? 'default: __dms_default' : id));
  const head = `// ---- module: ${name} ----`;
  if (isEntry) return `${head}\n(() => {\n${body.trimEnd()}\n})();\n`;
  return `${head}\nconst ${refOf(file)} = (() => {\n${body.trimEnd()}\nreturn Object.freeze({ __proto__: null${ret.map((r) => `, ${r}`).join('')} });\n})();\n`;
}

export function bundle(root, entryRel) {
  const entry = resolve(root, entryRel);
  const order = moduleOrder(root, entry);
  const refs = new Map(order.map(({ file }, i) => [file, `__dms_m${i}`]));
  const refOf = (file) => refs.get(file);
  const parts = order.map((m) => wrapModule(root, m, refOf, m.file === entry));
  return { script: `\n${parts.join('\n')}`, modules: order.map(({ file }) => rel(root, file)) };
}

// --- the page ---

export function buildCombine({ root = ROOT } = {}) {
  const cards = resolve(root, 'cards');
  let page = read(resolve(cards, 'combine.html'));

  const sheets = [...page.matchAll(/^<link rel="stylesheet" href="([^"]+)">\n/gm)].map((m) => m[1]);
  if (sheets.length === 0) fail('cards/combine.html', 'no stylesheet links');
  const style = `\n${sheets.map((href) => read(resolve(cards, href)).trimEnd()).join('\n')}\n`;
  if (/<\/style/i.test(style)) fail('css', 'contains </style');

  const scripts = [...page.matchAll(/<script\b[^>]*>/g)];
  const entry = page.match(/^<script type="module" src="([^"]+)"><\/script>\n/m);
  if (scripts.length !== 1 || !entry) fail('cards/combine.html', 'expected exactly one <script type="module" src="…">');
  const { script, modules } = bundle(root, `cards/${entry[1]}`);
  // Text that would end or confuse an inline <script> element.
  if (/<\/script|<!--|<script/i.test(script)) fail('bundle', 'contains </script, <script or <!--');
  // Compile (don't run) the bundle, strict like a module, to catch syntax errors at build time.
  try {
    new Script(`'use strict';${script}`, { filename: 'combine-standalone.js' });
  } catch (err) {
    fail('bundle', `does not compile: ${err.message}`);
  }

  const scriptHash = sha256(script);
  const styleHash = sha256(style);
  const csp = cspFor(scriptHash, styleHash);

  let first = true;
  page = page.replace(/^<link rel="stylesheet" href="[^"]+">\n/gm, () => {
    if (!first) return '';
    first = false;
    return `<style>${style}</style>\n`;
  });
  page = page.replace(entry[0], () => `<script type="module">${script}</script>\n`);
  const charset = '<meta charset="utf-8">\n';
  if (!page.includes(charset)) fail('cards/combine.html', 'no <meta charset="utf-8">');
  page = page.replace(charset, () => `${charset}<meta http-equiv="Content-Security-Policy" content="${csp}">\n` +
    '<!-- Built by scripts/build-combine.js from cards/combine.html. Everything this page needs is in this one file; it works offline. -->\n');

  const notices = LICENSES.map(([what, file]) => {
    const text = read(resolve(root, file));
    if (/--!?>|<!--/.test(text)) fail(file, 'cannot go inside an HTML comment');
    return `${what} is used under this licence:\n\n${text.trimEnd()}`;
  });
  const footer = '<!--\nThird-party notices. The EFF large wordlist is by the Electronic Frontier Foundation, CC BY 3.0 US.\n\n' +
    `${notices.join('\n\n')}\n-->\n`;
  if (!page.includes('</body>')) fail('cards/combine.html', 'no </body>');
  page = page.replace('</body>', () => `${footer}</body>`);

  return { html: page, script, style, scriptHash, styleHash, csp, modules };
}

function main() {
  const out = resolve(process.argv[2] || DEFAULT_OUT);
  const { html, scriptHash, styleHash, modules } = buildCombine();
  mkdirSync(dirname(out), { recursive: true });
  writeFileSync(out, html);
  console.log(`Wrote ${out} (${Buffer.byteLength(html)} bytes, ${modules.length} modules)`);
  console.log(`script ${scriptHash}\nstyle  ${styleHash}`);
}

if (process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url)) main();
