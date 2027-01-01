import { test } from "node:test";
import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { buildCombine } from "./scripts/build-combine.js";
import {
  generateAgeKeypair,
  generateAgeX25519Keypair,
  ageEncrypt,
  ageDecrypt,
} from "./cards/lib/age.js";
import { encodeCard, decodeCard, combineCards } from "./cards/lib/payload.js";
import { split as shamirSplit } from "./cards/vendor/shamir-secret-sharing.js";

test("buildCombine outputs a self-contained HTML file with strict hash-pinned CSP and zero external assets", () => {
  const { html, scriptHash, styleHash, csp, modules } = buildCombine();
  assert.ok(html.length > 100_000, "bundled HTML should contain inlined recovery modules");
  assert.equal(modules.length, 11, "expected 11 bundled modules");
  assert.ok(modules.includes("cards/lib/mlkem768.js"), "must include ML-KEM-768 post-quantum module");
  assert.ok(modules.includes("cards/lib/age.js"), "must include age v1.3 module");

  assert.match(csp, /default-src 'none'/);
  assert.match(csp, /connect-src 'none'/);
  assert.match(csp, /form-action 'none'/);
  assert.ok(csp.includes(`script-src '${scriptHash}'`), "CSP must pin exact script hash");
  assert.ok(csp.includes(`style-src '${styleHash}'`), "CSP must pin exact style hash");
  assert.ok(!html.includes('<link rel="stylesheet"'), "no external stylesheets allowed");
  assert.ok(!/<script[^>]+src=/.test(html), "no external scripts allowed");

  const digest = createHash("sha256").update(html, "utf8").digest("hex");
  console.log(`batonkeys-offline-recovery.html verified (${Buffer.byteLength(html)} bytes, sha256=${digest})`);
});

test("DMS4 post-quantum hybrid (mlkem768x25519) split, combine, and age decrypt round-trip", async () => {
  const kp = generateAgeKeypair();
  const plaintext = new TextEncoder().encode("Post-quantum Baton Keys offline recovery verification payload.");
  const sealed = ageEncrypt(plaintext, kp.publicKey);

  // Split 32-byte PQ seed into 6 shares with threshold 4 (2 inner x 2 shares, 2 outer x 1 share)
  const rawShares = await shamirSplit(kp.secretBytes, 6, 4);
  const inner1 = await encodeCard({ setId: "TESTPQ4A", threshold: 4, publicKey: kp.publicKey, shares: [rawShares[0], rawShares[1]] });
  const inner2 = await encodeCard({ setId: "TESTPQ4A", threshold: 4, publicKey: kp.publicKey, shares: [rawShares[2], rawShares[3]] });
  const outer1 = await encodeCard({ setId: "TESTPQ4A", threshold: 4, publicKey: kp.publicKey, shares: [rawShares[4]] });
  const outer2 = await encodeCard({ setId: "TESTPQ4A", threshold: 4, publicKey: kp.publicKey, shares: [rawShares[5]] });

  assert.ok(inner1.startsWith("DMS4/"));
  const decoded = await decodeCard(inner1);
  assert.equal(decoded.version, "DMS4");

  // 2 inner-circle cards reconstruct exact PQ seed and decrypt ciphertext
  const rec1 = await combineCards([inner1, inner2]);
  assert.equal(rec1.secretKey, kp.secretKey);
  assert.deepEqual(ageDecrypt(sealed, rec1.secretBytes), plaintext);

  // 1 inner + 2 outer reconstruct exact PQ seed and decrypt ciphertext
  const rec2 = await combineCards([inner1, outer1, outer2]);
  assert.equal(rec2.secretKey, kp.secretKey);
  assert.deepEqual(ageDecrypt(sealed, rec2.secretBytes), plaintext);
});

test("DMS3 legacy (X25519) split, combine, and age decrypt round-trip remains backward-compatible", async () => {
  const kp = generateAgeX25519Keypair();
  const plaintext = new TextEncoder().encode("Legacy DMS3 X25519 offline recovery verification payload.");
  const sealed = ageEncrypt(plaintext, kp.publicKey);

  const rawShares = await shamirSplit(kp.secretBytes, 4, 4);
  const inner1 = await encodeCard({ setId: "TEST3G4A", threshold: 4, publicKey: kp.publicKey, shares: [rawShares[0], rawShares[1]], version: "DMS3" });
  const inner2 = await encodeCard({ setId: "TEST3G4A", threshold: 4, publicKey: kp.publicKey, shares: [rawShares[2], rawShares[3]], version: "DMS3" });

  assert.ok(inner1.startsWith("DMS3/"));
  const rec = await combineCards([inner1, inner2]);
  assert.equal(rec.secretKey, kp.secretKey);
  assert.deepEqual(ageDecrypt(sealed, rec.secretBytes), plaintext);
});
