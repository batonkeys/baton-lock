// Zero-dependency FIPS 202 (SHA3-256, SHA3-512, SHAKE128, SHAKE256) and
// FIPS 203 (ML-KEM-768) implementation in plain ESM.
// Works identically in Node.js, HTTPS browsers, and offline file:// contexts
// (batonkeys-offline-recovery.html) with zero third-party dependencies.
//
// Verified byte-for-byte against official `age v1.3.2` (`age-keygen -pq`,
// `age -r age1pq1...`, `age -d`) and NIST FIPS 203 ML-KEM-768 vectors.

// ============================================================================
// FIPS 202: Keccak-f[1600] (32-bit lane halves: lo, hi)
// ============================================================================

const RC_LO = new Uint32Array([
  0x00000001, 0x00008082, 0x0000808a, 0x80008000, 0x0000808b, 0x80000001,
  0x80008081, 0x00008009, 0x0000008a, 0x00000088, 0x80008009, 0x8000000a,
  0x8000808b, 0x0000008b, 0x00008089, 0x00008003, 0x00008002, 0x00000080,
  0x0000800a, 0x8000000a, 0x80008081, 0x00008080, 0x80000001, 0x80008008,
]);
const RC_HI = new Uint32Array([
  0x00000000, 0x00000000, 0x80000000, 0x80000000, 0x00000000, 0x00000000,
  0x80000000, 0x80000000, 0x00000000, 0x00000000, 0x00000000, 0x00000000,
  0x00000000, 0x80000000, 0x80000000, 0x80000000, 0x80000000, 0x80000000,
  0x00000000, 0x80000000, 0x80000000, 0x80000000, 0x00000000, 0x80000000,
]);

const RHO_OFFSETS = new Uint8Array([
  0, 1, 62, 28, 27, 36, 44, 6, 55, 20, 3, 10, 43,
  25, 39, 41, 45, 15, 21, 8, 18, 2, 61, 56, 14,
]);
const PI_LANES = new Uint8Array([
  0, 10, 20, 5, 15, 16, 1, 11, 21, 6, 7, 17, 2,
  12, 22, 23, 8, 18, 3, 13, 14, 24, 9, 19, 4,
]);

function keccakF1600(s) {
  // s is Uint32Array(50): lane i has lo = s[2*i], hi = s[2*i+1]
  const cLo = new Uint32Array(5);
  const cHi = new Uint32Array(5);
  const bLo = new Uint32Array(25);
  const bHi = new Uint32Array(25);

  for (let round = 0; round < 24; round++) {
    // Theta
    for (let x = 0; x < 5; x++) {
      cLo[x] = s[2 * x] ^ s[2 * (x + 5)] ^ s[2 * (x + 10)] ^ s[2 * (x + 15)] ^ s[2 * (x + 20)];
      cHi[x] = s[2 * x + 1] ^ s[2 * (x + 5) + 1] ^ s[2 * (x + 10) + 1] ^ s[2 * (x + 15) + 1] ^ s[2 * (x + 20) + 1];
    }
    for (let x = 0; x < 5; x++) {
      const p = (x + 4) % 5;
      const n = (x + 1) % 5;
      const dLo = cLo[p] ^ ((cLo[n] << 1) | (cHi[n] >>> 31));
      const dHi = cHi[p] ^ ((cHi[n] << 1) | (cLo[n] >>> 31));
      for (let y = 0; y < 25; y += 5) {
        s[2 * (x + y)] ^= dLo;
        s[2 * (x + y) + 1] ^= dHi;
      }
    }
    // Rho and Pi
    for (let i = 0; i < 25; i++) {
      const lo = s[2 * i];
      const hi = s[2 * i + 1];
      const r = RHO_OFFSETS[i];
      const dst = PI_LANES[i];
      if (r === 0) {
        bLo[dst] = lo;
        bHi[dst] = hi;
      } else if (r < 32) {
        bLo[dst] = (lo << r) | (hi >>> (32 - r));
        bHi[dst] = (hi << r) | (lo >>> (32 - r));
      } else {
        const r2 = r - 32;
        bLo[dst] = (hi << r2) | (lo >>> (32 - r2));
        bHi[dst] = (lo << r2) | (hi >>> (32 - r2));
      }
    }
    // Chi
    for (let y = 0; y < 25; y += 5) {
      for (let x = 0; x < 5; x++) {
        const i0 = y + x;
        const i1 = y + ((x + 1) % 5);
        const i2 = y + ((x + 2) % 5);
        s[2 * i0] = bLo[i0] ^ ((~bLo[i1]) & bLo[i2]);
        s[2 * i0 + 1] = bHi[i0] ^ ((~bHi[i1]) & bHi[i2]);
      }
    }
    // Iota
    s[0] ^= RC_LO[round];
    s[1] ^= RC_HI[round];
  }
}

class KeccakSponge {
  constructor(rateBytes, domainByte) {
    this.rate = rateBytes;
    this.domain = domainByte;
    this.state = new Uint32Array(50);
    this.pos = 0;
    this.squeezing = false;
  }

  absorb(data) {
    if (this.squeezing) throw new Error('cannot absorb after squeezing');
    const st = new Uint8Array(this.state.buffer, this.state.byteOffset, 200);
    let offset = 0;
    while (offset < data.length) {
      const take = Math.min(this.rate - this.pos, data.length - offset);
      for (let i = 0; i < take; i++) {
        st[this.pos + i] ^= data[offset + i];
      }
      this.pos += take;
      offset += take;
      if (this.pos === this.rate) {
        keccakF1600(this.state);
        this.pos = 0;
      }
    }
  }

  squeeze(outLen) {
    const st = new Uint8Array(this.state.buffer, this.state.byteOffset, 200);
    if (!this.squeezing) {
      st[this.pos] ^= this.domain;
      st[this.rate - 1] ^= 0x80;
      keccakF1600(this.state);
      this.pos = 0;
      this.squeezing = true;
    }
    const out = new Uint8Array(outLen);
    let offset = 0;
    while (offset < outLen) {
      if (this.pos === this.rate) {
        keccakF1600(this.state);
        this.pos = 0;
      }
      const take = Math.min(this.rate - this.pos, outLen - offset);
      out.set(st.subarray(this.pos, this.pos + take), offset);
      this.pos += take;
      offset += take;
    }
    return out;
  }

  zeroize() {
    this.state.fill(0);
  }
}

export function sha3_256(data) {
  const sp = new KeccakSponge(136, 0x06);
  sp.absorb(data);
  const out = sp.squeeze(32);
  sp.zeroize();
  return out;
}

export function sha3_512(data) {
  const sp = new KeccakSponge(72, 0x06);
  sp.absorb(data);
  const out = sp.squeeze(64);
  sp.zeroize();
  return out;
}

export function shake128(data, outLen) {
  const sp = new KeccakSponge(168, 0x1f);
  sp.absorb(data);
  const out = sp.squeeze(outLen);
  sp.zeroize();
  return out;
}

export function shake256(data, outLen) {
  const sp = new KeccakSponge(136, 0x1f);
  sp.absorb(data);
  const out = sp.squeeze(outLen);
  sp.zeroize();
  return out;
}

// ============================================================================
// FIPS 203: ML-KEM-768 (n=256, k=3, q=3329, eta1=2, eta2=2, du=10, dv=4)
// ============================================================================

const Q = 3329;
const N = 256;
const K = 3;
export const MLKEM768_EK_BYTES = 1184;
export const MLKEM768_DK_BYTES = 2400;
export const MLKEM768_CT_BYTES = 1088;
export const MLKEM768_SEED_BYTES = 64;
export const MLKEM768_SS_BYTES = 32;

function bitRev7(x) {
  let r = 0;
  for (let i = 0; i < 7; i++) {
    r = (r << 1) | ((x >>> i) & 1);
  }
  return r;
}

function modPow(base, exp, mod) {
  let r = 1;
  let b = base % mod;
  let e = exp;
  while (e > 0) {
    if (e & 1) r = (r * b) % mod;
    b = (b * b) % mod;
    e >>>= 1;
  }
  return r;
}

// Precomputed zetas for NTT (zeta^BitRev7(i) mod q) and BaseCaseMultiply (zeta^(2*BitRev7(i)+1) mod q).
const ZETAS = new Int32Array(128);
const GAMMAS = new Int32Array(128);
for (let i = 0; i < 128; i++) {
  const br = bitRev7(i);
  ZETAS[i] = modPow(17, br, Q);
  GAMMAS[i] = modPow(17, 2 * br + 1, Q);
}

function modQ(x) {
  const r = x % Q;
  return r < 0 ? r + Q : r;
}

function ntt(fIn) {
  const f = Int32Array.from(fIn);
  let i = 1;
  for (let len = 128; len >= 2; len >>>= 1) {
    for (let start = 0; start < 256; start += 2 * len) {
      const zeta = ZETAS[i++];
      for (let j = start; j < start + len; j++) {
        const t = (zeta * f[j + len]) % Q;
        f[j + len] = modQ(f[j] - t);
        f[j] = modQ(f[j] + t);
      }
    }
  }
  return f;
}

function invNtt(fIn) {
  const f = Int32Array.from(fIn);
  let i = 127;
  for (let len = 2; len <= 128; len <<= 1) {
    for (let start = 0; start < 256; start += 2 * len) {
      const zeta = ZETAS[i--];
      for (let j = start; j < start + len; j++) {
        const t = f[j];
        f[j] = modQ(t + f[j + len]);
        f[j + len] = (zeta * modQ(f[j + len] - t)) % Q;
      }
    }
  }
  // Multiply by 128^-1 mod 3329 = 3303
  for (let j = 0; j < 256; j++) {
    f[j] = (f[j] * 3303) % Q;
  }
  return f;
}

function multiplyNtts(a, b) {
  const c = new Int32Array(N);
  for (let i = 0; i < 128; i++) {
    const a0 = a[2 * i];
    const a1 = a[2 * i + 1];
    const b0 = b[2 * i];
    const b1 = b[2 * i + 1];
    const g = GAMMAS[i];
    c[2 * i] = modQ(a0 * b0 + ((a1 * b1) % Q) * g);
    c[2 * i + 1] = modQ(a0 * b1 + a1 * b0);
  }
  return c;
}

function polyAdd(a, b) {
  const c = new Int32Array(N);
  for (let i = 0; i < N; i++) c[i] = modQ(a[i] + b[i]);
  return c;
}

function polySub(a, b) {
  const c = new Int32Array(N);
  for (let i = 0; i < N; i++) c[i] = modQ(a[i] - b[i]);
  return c;
}

// Exact FIPS 203 Compress_d / Decompress_d (Algorithm 4)
function compress(x, d) {
  const mask = (1 << d) - 1;
  return Math.floor(((x << d) + 1664) / Q) & mask;
}

function decompress(y, d) {
  return (y * Q + (1 << (d - 1))) >>> d;
}

function byteEncode(f, d) {
  const out = new Uint8Array(32 * d);
  let bitPos = 0;
  for (let i = 0; i < N; i++) {
    let a = f[i];
    for (let j = 0; j < d; j++) {
      if (a & 1) out[bitPos >>> 3] |= 1 << (bitPos & 7);
      a >>>= 1;
      bitPos++;
    }
  }
  return out;
}

function byteDecode(bytes, d, checkModQ = false) {
  const f = new Int32Array(N);
  let bitPos = 0;
  for (let i = 0; i < N; i++) {
    let val = 0;
    for (let j = 0; j < d; j++) {
      val |= ((bytes[bitPos >>> 3] >>> (bitPos & 7)) & 1) << j;
      bitPos++;
    }
    if (checkModQ && val >= Q) {
      throw new Error('ML-KEM-768 encapsulation key coefficient out of range (>= 3329)');
    }
    f[i] = val;
  }
  return f;
}

function sampleNTT(rho, jByte, iByte) {
  const seed = new Uint8Array(34);
  seed.set(rho, 0);
  seed[32] = jByte;
  seed[33] = iByte;
  const sp = new KeccakSponge(168, 0x1f);
  sp.absorb(seed);
  const a = new Int32Array(N);
  let idx = 0;
  while (idx < N) {
    const buf = sp.squeeze(168);
    for (let p = 0; p + 2 < buf.length && idx < N; p += 3) {
      const d1 = buf[p] | ((buf[p + 1] & 0x0f) << 8);
      const d2 = (buf[p + 1] >>> 4) | (buf[p + 2] << 4);
      if (d1 < Q) a[idx++] = d1;
      if (d2 < Q && idx < N) a[idx++] = d2;
    }
  }
  sp.zeroize();
  return a;
}

function samplePolyCBD2(sigma, nonce) {
  const input = new Uint8Array(33);
  input.set(sigma, 0);
  input[32] = nonce;
  const buf = shake256(input, 128);
  const f = new Int32Array(N);
  for (let i = 0; i < N; i++) {
    const byteIdx = i >>> 1;
    const shift = (i & 1) * 4;
    const nibble = (buf[byteIdx] >>> shift) & 0x0f;
    const x = (nibble & 1) + ((nibble >>> 1) & 1);
    const y = ((nibble >>> 2) & 1) + ((nibble >>> 3) & 1);
    f[i] = modQ(x - y);
  }
  input.fill(0);
  buf.fill(0);
  return f;
}

function concatBytes(...parts) {
  let total = 0;
  for (const p of parts) total += p.length;
  const out = new Uint8Array(total);
  let pos = 0;
  for (const p of parts) {
    out.set(p, pos);
    pos += p.length;
  }
  return out;
}

function kpkeEncrypt(ek, m, r) {
  const tHat = [];
  for (let i = 0; i < K; i++) {
    tHat.push(byteDecode(ek.subarray(i * 384, (i + 1) * 384), 12, true));
  }
  const rho = ek.subarray(384 * K, 384 * K + 32);

  let n = 0;
  const y = [];
  for (let i = 0; i < K; i++) y.push(samplePolyCBD2(r, n++));
  const e1 = [];
  for (let i = 0; i < K; i++) e1.push(samplePolyCBD2(r, n++));
  const e2 = samplePolyCBD2(r, n++);

  const yHat = y.map(ntt);
  const u = [];
  for (let i = 0; i < K; i++) {
    let acc = new Int32Array(N);
    for (let j = 0; j < K; j++) {
      // A^T[i][j] = A[j][i] = SampleNTT(rho || i || j)
      const aji = sampleNTT(rho, i, j);
      acc = polyAdd(acc, multiplyNtts(aji, yHat[j]));
    }
    u.push(polyAdd(invNtt(acc), e1[i]));
  }

  let vAcc = new Int32Array(N);
  for (let i = 0; i < K; i++) {
    vAcc = polyAdd(vAcc, multiplyNtts(tHat[i], yHat[i]));
  }
  const muBits = byteDecode(m, 1);
  const mu = new Int32Array(N);
  for (let i = 0; i < N; i++) mu[i] = decompress(muBits[i], 1);
  const v = polyAdd(polyAdd(invNtt(vAcc), e2), mu);

  const c1Parts = u.map((poly) => {
    const comp = new Int32Array(N);
    for (let i = 0; i < N; i++) comp[i] = compress(poly[i], 10);
    return byteEncode(comp, 10);
  });
  const vComp = new Int32Array(N);
  for (let i = 0; i < N; i++) vComp[i] = compress(v[i], 4);
  const c2 = byteEncode(vComp, 4);
  return concatBytes(...c1Parts, c2);
}

function kpkeDecrypt(dkPke, c) {
  const u = [];
  for (let i = 0; i < K; i++) {
    const raw = byteDecode(c.subarray(i * 320, (i + 1) * 320), 10);
    const poly = new Int32Array(N);
    for (let j = 0; j < N; j++) poly[j] = decompress(raw[j], 10);
    u.push(poly);
  }
  const vRaw = byteDecode(c.subarray(320 * K, 320 * K + 128), 4);
  const v = new Int32Array(N);
  for (let j = 0; j < N; j++) v[j] = decompress(vRaw[j], 4);

  const sHat = [];
  for (let i = 0; i < K; i++) {
    sHat.push(byteDecode(dkPke.subarray(i * 384, (i + 1) * 384), 12));
  }
  let acc = new Int32Array(N);
  for (let i = 0; i < K; i++) {
    acc = polyAdd(acc, multiplyNtts(sHat[i], ntt(u[i])));
  }
  const w = polySub(v, invNtt(acc));
  const bits = new Int32Array(N);
  for (let i = 0; i < N; i++) bits[i] = compress(w[i], 1);
  return byteEncode(bits, 1);
}

export function mlkem768KeyGen(seed64) {
  if (!(seed64 instanceof Uint8Array) || seed64.length !== MLKEM768_SEED_BYTES) {
    throw new TypeError('ML-KEM-768 seed must be 64 bytes (d || z)');
  }
  const d = seed64.subarray(0, 32);
  const z = seed64.subarray(32, 64);

  // FIPS 203 Algorithm 13: (rho, sigma) = G(d || k) with k = 3
  const dWithK = new Uint8Array(33);
  dWithK.set(d, 0);
  dWithK[32] = K;
  const g = sha3_512(dWithK);
  const rho = g.subarray(0, 32);
  const sigma = g.subarray(32, 64);

  let n = 0;
  const s = [];
  for (let i = 0; i < K; i++) s.push(samplePolyCBD2(sigma, n++));
  const e = [];
  for (let i = 0; i < K; i++) e.push(samplePolyCBD2(sigma, n++));

  const sHat = s.map(ntt);
  const eHat = e.map(ntt);
  const tHat = [];
  for (let i = 0; i < K; i++) {
    let acc = new Int32Array(N);
    for (let j = 0; j < K; j++) {
      const aij = sampleNTT(rho, j, i);
      acc = polyAdd(acc, multiplyNtts(aij, sHat[j]));
    }
    tHat.push(polyAdd(acc, eHat[i]));
  }

  const ek = concatBytes(...tHat.map((p) => byteEncode(p, 12)), rho);
  const dkPke = concatBytes(...sHat.map((p) => byteEncode(p, 12)));
  const hEk = sha3_256(ek);
  const dk = concatBytes(dkPke, ek, hEk, z);

  dWithK.fill(0);
  g.fill(0);
  return { encapsulationKey: ek, decapsulationKey: dk };
}

export function mlkem768ValidateEK(ek) {
  if (!(ek instanceof Uint8Array) || ek.length !== MLKEM768_EK_BYTES) {
    throw new Error('ML-KEM-768 encapsulation key must be 1184 bytes');
  }
  for (let i = 0; i < K; i++) {
    byteDecode(ek.subarray(i * 384, (i + 1) * 384), 12, true);
  }
}

export function mlkem768Encaps(ek, randomness32) {
  mlkem768ValidateEK(ek);
  const m = randomness32 ?? (() => {
    const out = new Uint8Array(32);
    globalThis.crypto.getRandomValues(out);
    return out;
  })();
  if (!(m instanceof Uint8Array) || m.length !== 32) {
    throw new TypeError('ML-KEM-768 encaps randomness must be 32 bytes');
  }
  const hEk = sha3_256(ek);
  const g = sha3_512(concatBytes(m, hEk));
  const sharedSecret = g.slice(0, 32);
  const r = g.subarray(32, 64);
  const ciphertext = kpkeEncrypt(ek, m, r);
  g.fill(0);
  return { sharedSecret, ciphertext };
}

export function mlkem768Decaps(dk, ct) {
  if (!(dk instanceof Uint8Array) || dk.length !== MLKEM768_DK_BYTES) {
    throw new Error('ML-KEM-768 decapsulation key must be 2400 bytes');
  }
  if (!(ct instanceof Uint8Array) || ct.length !== MLKEM768_CT_BYTES) {
    throw new Error('ML-KEM-768 ciphertext must be 1088 bytes');
  }
  const dkPke = dk.subarray(0, 384 * K);
  const ek = dk.subarray(384 * K, 384 * K + MLKEM768_EK_BYTES);
  const hEk = dk.subarray(384 * K + MLKEM768_EK_BYTES, 384 * K + MLKEM768_EK_BYTES + 32);
  const z = dk.subarray(384 * K + MLKEM768_EK_BYTES + 32, MLKEM768_DK_BYTES);

  const mPrime = kpkeDecrypt(dkPke, ct);
  const g = sha3_512(concatBytes(mPrime, hEk));
  const kPrime = g.subarray(0, 32);
  const rPrime = g.subarray(32, 64);
  const kBar = shake256(concatBytes(z, ct), 32);
  const cPrime = kpkeEncrypt(ek, mPrime, rPrime);

  // Constant-time select between kPrime (if c == cPrime) and kBar (implicit rejection)
  let diff = 0;
  for (let i = 0; i < ct.length; i++) diff |= ct[i] ^ cPrime[i];
  const mask = ((diff | -diff) >>> 31) - 1; // 0xFFFFFFFF if equal, 0x00000000 if different
  const out = new Uint8Array(32);
  for (let i = 0; i < 32; i++) {
    out[i] = (kPrime[i] & mask) | (kBar[i] & ~mask);
  }
  mPrime.fill(0);
  g.fill(0);
  kBar.fill(0);
  return out;
}
