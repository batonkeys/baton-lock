import Foundation
import Security

/// Zero-dependency FIPS 202 (SHA3-256, SHA3-512, SHAKE128, SHAKE256) and
/// FIPS 203 (ML-KEM-768) implementation in pure Swift.
///
/// Verified byte-for-byte against official `age v1.3` (`FiloSottile/age`) and
/// `batonkey/cards/lib/mlkem768.js`. Uses no third-party dependencies.
public enum MLKEM768 {
    public static let ekBytes = 1184
    public static let dkBytes = 2400
    public static let ctBytes = 1088
    public static let seedBytes = 64
    public static let ssBytes = 32

    private static let q: Int32 = 3329
    private static let n = 256
    private static let k = 3

    // MARK: - FIPS 202: Keccak-f[1600], SHA3, SHAKE

    private static let keccakRC: [UInt64] = [
        0x0000000000000001, 0x0000000000008082, 0x800000000000808a, 0x8000000080008000,
        0x000000000000808b, 0x0000000080000001, 0x8000000080008081, 0x8000000000008009,
        0x000000000000008a, 0x0000000000000088, 0x0000000080008009, 0x000000008000000a,
        0x000000008000808b, 0x800000000000008b, 0x8000000000008089, 0x8000000000008003,
        0x8000000000008002, 0x8000000000000080, 0x000000000000800a, 0x800000008000000a,
        0x8000000080008081, 0x8000000000008080, 0x0000000080000001, 0x8000000080008008,
    ]

    private static let keccakRot: [Int] = [
         0,  1, 62, 28, 27,
        36, 44,  6, 55, 20,
         3, 10, 43, 25, 39,
        41, 45, 15, 21,  8,
        18,  2, 61, 56, 14,
    ]

    private static let keccakPi: [Int] = [
         0, 10, 20,  5, 15,
        16,  1, 11, 21,  6,
         7, 17,  2, 12, 22,
        23,  8, 18,  3, 13,
        14, 24,  9, 19,  4,
    ]

    @inline(__always)
    private static func rotl64(_ x: UInt64, _ s: Int) -> UInt64 {
        s == 0 ? x : ((x &<< s) | (x &>> (64 - s)))
    }

    private static func keccakF1600(_ st: inout [UInt64]) {
        var c = [UInt64](repeating: 0, count: 5)
        var d = [UInt64](repeating: 0, count: 5)
        var b = [UInt64](repeating: 0, count: 25)

        for round in 0..<24 {
            // Theta
            for x in 0..<5 {
                c[x] = st[x] ^ st[x + 5] ^ st[x + 10] ^ st[x + 15] ^ st[x + 20]
            }
            for x in 0..<5 {
                d[x] = c[(x + 4) % 5] ^ rotl64(c[(x + 1) % 5], 1)
            }
            for i in 0..<25 {
                st[i] ^= d[i % 5]
            }
            // Rho + Pi
            for i in 0..<25 {
                b[keccakPi[i]] = rotl64(st[i], keccakRot[i])
            }
            // Chi
            for y in stride(from: 0, to: 25, by: 5) {
                for x in 0..<5 {
                    st[y + x] = b[y + x] ^ ((~b[y + ((x + 1) % 5)]) & b[y + ((x + 2) % 5)])
                }
            }
            // Iota
            st[0] ^= keccakRC[round]
        }
    }

    @inline(__always)
    private static func loadLE64(_ bytes: [UInt8], at p: Int) -> UInt64 {
        var lane: UInt64 = 0
        for j in 0..<8 {
            lane |= UInt64(bytes[p + j]) &<< (j * 8)
        }
        return lane
    }

    private static func sponge(rate: Int, domainPad: UInt8, input: [UInt8], outLen: Int) -> [UInt8] {
        var st = [UInt64](repeating: 0, count: 25)
        var offset = 0
        while input.count - offset >= rate {
            for i in 0..<(rate / 8) {
                st[i] ^= loadLE64(input, at: offset + i * 8)
            }
            keccakF1600(&st)
            offset += rate
        }

        var block = [UInt8](repeating: 0, count: rate)
        let rem = input.count - offset
        for i in 0..<rem {
            block[i] = input[offset + i]
        }
        block[rem] ^= domainPad
        block[rate - 1] ^= 0x80
        for i in 0..<(rate / 8) {
            st[i] ^= loadLE64(block, at: i * 8)
        }
        keccakF1600(&st)

        var out = [UInt8](repeating: 0, count: outLen)
        var outPos = 0
        while outPos < outLen {
            let take = min(rate, outLen - outPos)
            for i in 0..<take {
                let lane = st[i / 8]
                out[outPos + i] = UInt8((lane >> ((i % 8) * 8)) & 0xff)
            }
            outPos += take
            if outPos < outLen {
                keccakF1600(&st)
            }
        }
        return out
    }

    public static func sha3_256(_ data: [UInt8]) -> [UInt8] {
        sponge(rate: 136, domainPad: 0x06, input: data, outLen: 32)
    }

    public static func sha3_512(_ data: [UInt8]) -> [UInt8] {
        sponge(rate: 72, domainPad: 0x06, input: data, outLen: 64)
    }

    public static func shake128(_ data: [UInt8], outLen: Int) -> [UInt8] {
        sponge(rate: 168, domainPad: 0x1f, input: data, outLen: outLen)
    }

    public static func shake256(_ data: [UInt8], outLen: Int) -> [UInt8] {
        sponge(rate: 136, domainPad: 0x1f, input: data, outLen: outLen)
    }

    // MARK: - FIPS 203 Arithmetic & NTT

    @inline(__always)
    private static func modQ(_ x: Int32) -> Int32 {
        let r = x % q
        return r >= 0 ? r : r + q
    }

    private static func bitRev7(_ v: Int) -> Int {
        var r = 0
        for i in 0..<7 {
            if ((v >> i) & 1) != 0 {
                r |= 1 << (6 - i)
            }
        }
        return r
    }

    private static func powModQ(_ base: Int32, _ exp: Int) -> Int32 {
        var res: Int32 = 1
        var b = modQ(base)
        var e = exp
        while e > 0 {
            if (e & 1) != 0 { res = (res * b) % q }
            b = (b * b) % q
            e >>= 1
        }
        return res
    }

    private static let zetas: [Int32] = (0..<128).map { powModQ(17, bitRev7($0)) }
    private static let gammas: [Int32] = (0..<128).map { powModQ(17, 2 * bitRev7($0) + 1) }
    private static let inv128: Int32 = 3303 // 128^(-1) mod 3329

    private static func ntt(_ fIn: [Int32]) -> [Int32] {
        var f = fIn
        var idx = 1
        var len = 128
        while len >= 2 {
            var start = 0
            while start < n {
                let zeta = zetas[idx]
                idx += 1
                for j in start..<(start + len) {
                    let t = (zeta * f[j + len]) % q
                    f[j + len] = modQ(f[j] - t)
                    f[j] = modQ(f[j] + t)
                }
                start += 2 * len
            }
            len >>= 1
        }
        return f
    }

    private static func invNtt(_ fIn: [Int32]) -> [Int32] {
        var f = fIn
        var idx = 127
        var len = 2
        while len <= 128 {
            var start = 0
            while start < n {
                let zeta = zetas[idx]
                idx -= 1
                for j in start..<(start + len) {
                    let t = f[j]
                    f[j] = modQ(t + f[j + len])
                    f[j + len] = modQ(zeta * modQ(f[j + len] - t))
                }
                start += 2 * len
            }
            len <<= 1
        }
        for i in 0..<n {
            f[i] = (f[i] * inv128) % q
        }
        return f
    }

    private static func multiplyNtts(_ a: [Int32], _ b: [Int32]) -> [Int32] {
        var out = [Int32](repeating: 0, count: n)
        for i in 0..<128 {
            let a0 = a[2 * i], a1 = a[2 * i + 1]
            let b0 = b[2 * i], b1 = b[2 * i + 1]
            let g = gammas[i]
            out[2 * i] = modQ((a0 * b0) % q + (((a1 * b1) % q) * g) % q)
            out[2 * i + 1] = modQ((a0 * b1) % q + (a1 * b0) % q)
        }
        return out
    }

    private static func polyAdd(_ a: [Int32], _ b: [Int32]) -> [Int32] {
        var out = [Int32](repeating: 0, count: n)
        for i in 0..<n { out[i] = modQ(a[i] + b[i]) }
        return out
    }

    private static func polySub(_ a: [Int32], _ b: [Int32]) -> [Int32] {
        var out = [Int32](repeating: 0, count: n)
        for i in 0..<n { out[i] = modQ(a[i] - b[i]) }
        return out
    }

    // MARK: - Compression & Byte Encoding

    @inline(__always)
    private static func compress(_ x: Int32, _ d: Int) -> Int32 {
        let num = (UInt64(modQ(x)) << d) + 1664
        return Int32((num / 3329) & ((UInt64(1) << d) - 1))
    }

    @inline(__always)
    private static func decompress(_ y: Int32, _ d: Int) -> Int32 {
        let num = (UInt64(y) * 3329) + (UInt64(1) << (d - 1))
        return Int32(num >> d)
    }

    private static func byteEncode(_ f: [Int32], d: Int) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: 32 * d)
        var bitPos = 0
        for i in 0..<n {
            var a = UInt32(f[i])
            for _ in 0..<d {
                if (a & 1) != 0 {
                    out[bitPos >> 3] |= UInt8(1 << (bitPos & 7))
                }
                a >>= 1
                bitPos += 1
            }
        }
        return out
    }

    private static func byteDecode(_ bytes: ArraySlice<UInt8>, d: Int, checkModulus: Bool = false) throws -> [Int32] {
        guard bytes.count == 32 * d else {
            throw AgeError.invalidKey("Invalid ML-KEM-768 encoded polynomial length.")
        }
        let base = bytes.startIndex
        var out = [Int32](repeating: 0, count: n)
        var bitPos = 0
        for i in 0..<n {
            var val: Int32 = 0
            for b in 0..<d {
                let bit = Int32((bytes[base + (bitPos >> 3)] >> (bitPos & 7)) & 1)
                val |= bit << b
                bitPos += 1
            }
            if checkModulus && val >= q {
                throw AgeError.invalidKey("ML-KEM-768 encapsulation key coefficient out of range (>= 3329).")
            }
            out[i] = val
        }
        return out
    }

    // MARK: - Sampling (Algorithm 7 & 8)

    private static func sampleNTT(rho: [UInt8], j: UInt8, i: UInt8) -> [Int32] {
        var seed = rho
        seed.append(j)
        seed.append(i)
        // Squeeze 840 bytes (5 SHAKE128 blocks) — overwhelms rejection tail (p < 2^-128).
        var stream = shake128(seed, outLen: 840)
        var a = [Int32](repeating: 0, count: n)
        var count = 0
        var pos = 0
        while count < n {
            if pos + 3 > stream.count {
                stream = shake128(seed, outLen: stream.count + 336)
            }
            let b0 = Int32(stream[pos])
            let b1 = Int32(stream[pos + 1])
            let b2 = Int32(stream[pos + 2])
            pos += 3
            let d1 = b0 | ((b1 & 0x0f) << 8)
            let d2 = (b1 >> 4) | (b2 << 4)
            if d1 < q {
                a[count] = d1
                count += 1
            }
            if d2 < q && count < n {
                a[count] = d2
                count += 1
            }
        }
        return a
    }

    private static func samplePolyCBD2(sigma: [UInt8], nonce: UInt8) -> [Int32] {
        var seed = sigma
        seed.append(nonce)
        let buf = shake256(seed, outLen: 128)
        var f = [Int32](repeating: 0, count: n)
        for i in 0..<n {
            let byteIdx = i >> 1
            let shift = (i & 1) * 4
            let nib = (buf[byteIdx] >> shift) & 0x0f
            let a = Int32((nib & 1) + ((nib >> 1) & 1))
            let b = Int32(((nib >> 2) & 1) + ((nib >> 3) & 1))
            f[i] = modQ(a - b)
        }
        return f
    }

    // MARK: - K-PKE Encrypt / Decrypt (Algorithms 14 & 15)

    private static func kpkeEncrypt(ek: [UInt8], m: [UInt8], r: [UInt8]) throws -> [UInt8] {
        var tHat: [[Int32]] = []
        tHat.reserveCapacity(k)
        for i in 0..<k {
            tHat.append(try byteDecode(ek[(i * 384)..<((i + 1) * 384)], d: 12, checkModulus: true))
        }
        let rho = Array(ek[(384 * k)..<(384 * k + 32)])

        var nonce: UInt8 = 0
        var y: [[Int32]] = []
        for _ in 0..<k { y.append(samplePolyCBD2(sigma: r, nonce: nonce)); nonce += 1 }
        var e1: [[Int32]] = []
        for _ in 0..<k { e1.append(samplePolyCBD2(sigma: r, nonce: nonce)); nonce += 1 }
        let e2 = samplePolyCBD2(sigma: r, nonce: nonce)

        let yHat = y.map(ntt)

        var u: [[Int32]] = []
        for i in 0..<k {
            var acc = [Int32](repeating: 0, count: n)
            for j in 0..<k {
                // Transpose: A^T[i][j] = A[j][i] = sampleNTT(rho, i, j)
                let aji = sampleNTT(rho: rho, j: UInt8(i), i: UInt8(j))
                acc = polyAdd(acc, multiplyNtts(aji, yHat[j]))
            }
            u.append(polyAdd(invNtt(acc), e1[i]))
        }

        let mBits = try byteDecode(m[...], d: 1)
        var mu = [Int32](repeating: 0, count: n)
        for i in 0..<n { mu[i] = decompress(mBits[i], 1) }

        var vHat = [Int32](repeating: 0, count: n)
        for i in 0..<k {
            vHat = polyAdd(vHat, multiplyNtts(tHat[i], yHat[i]))
        }
        let v = polyAdd(polyAdd(invNtt(vHat), e2), mu)

        var ct: [UInt8] = []
        ct.reserveCapacity(ctBytes)
        for i in 0..<k {
            let cu = u[i].map { compress($0, 10) }
            ct.append(contentsOf: byteEncode(cu, d: 10))
        }
        let cv = v.map { compress($0, 4) }
        ct.append(contentsOf: byteEncode(cv, d: 4))
        return ct
    }

    private static func kpkeDecrypt(dkPke: ArraySlice<UInt8>, ct: [UInt8]) throws -> [UInt8] {
        var u: [[Int32]] = []
        for i in 0..<k {
            let c1 = try byteDecode(ct[(i * 320)..<((i + 1) * 320)], d: 10)
            u.append(c1.map { decompress($0, 10) })
        }
        let c2 = try byteDecode(ct[(320 * k)..<ctBytes], d: 4)
        let v = c2.map { decompress($0, 4) }

        var sHat: [[Int32]] = []
        let dkBase = dkPke.startIndex
        for i in 0..<k {
            sHat.append(try byteDecode(dkPke[(dkBase + i * 384)..<(dkBase + (i + 1) * 384)], d: 12))
        }

        var suHat = [Int32](repeating: 0, count: n)
        for i in 0..<k {
            suHat = polyAdd(suHat, multiplyNtts(sHat[i], ntt(u[i])))
        }
        let w = polySub(v, invNtt(suHat))
        let bits = w.map { compress($0, 1) }
        return byteEncode(bits, d: 1)
    }

    // MARK: - ML-KEM-768 Public API (Algorithms 16, 17, 18)

    public static func keyGen(seed64: [UInt8]) throws -> (encapsulationKey: [UInt8], decapsulationKey: [UInt8]) {
        guard seed64.count == seedBytes else {
            throw AgeError.invalidKey("ML-KEM-768 seed must be 64 bytes (d || z).")
        }
        let d = Array(seed64[0..<32])
        let z = Array(seed64[32..<64])

        var dWithK = d
        dWithK.append(UInt8(k))
        var g = sha3_512(dWithK)
        defer {
            ShamirSecretSharing.zeroize(&dWithK)
            ShamirSecretSharing.zeroize(&g)
        }
        let rho = Array(g[0..<32])
        let sigma = Array(g[32..<64])

        var nonce: UInt8 = 0
        var s: [[Int32]] = []
        for _ in 0..<k { s.append(samplePolyCBD2(sigma: sigma, nonce: nonce)); nonce += 1 }
        var e: [[Int32]] = []
        for _ in 0..<k { e.append(samplePolyCBD2(sigma: sigma, nonce: nonce)); nonce += 1 }

        let sHat = s.map(ntt)
        let eHat = e.map(ntt)

        var tHat: [[Int32]] = []
        for i in 0..<k {
            var acc = [Int32](repeating: 0, count: n)
            for j in 0..<k {
                let aij = sampleNTT(rho: rho, j: UInt8(j), i: UInt8(i))
                acc = polyAdd(acc, multiplyNtts(aij, sHat[j]))
            }
            tHat.append(polyAdd(acc, eHat[i]))
        }

        var ek: [UInt8] = []
        ek.reserveCapacity(ekBytes)
        for p in tHat { ek.append(contentsOf: byteEncode(p, d: 12)) }
        ek.append(contentsOf: rho)

        var dkPke: [UInt8] = []
        dkPke.reserveCapacity(384 * k)
        for p in sHat { dkPke.append(contentsOf: byteEncode(p, d: 12)) }

        let hEk = sha3_256(ek)
        var dk: [UInt8] = []
        dk.reserveCapacity(dkBytes)
        dk.append(contentsOf: dkPke)
        dk.append(contentsOf: ek)
        dk.append(contentsOf: hEk)
        dk.append(contentsOf: z)

        return (ek, dk)
    }

    public static func validateEncapsulationKey(_ ek: [UInt8]) throws {
        guard ek.count == ekBytes else {
            throw AgeError.invalidKey("ML-KEM-768 encapsulation key must be \(ekBytes) bytes.")
        }
        for i in 0..<k {
            _ = try byteDecode(ek[(i * 384)..<((i + 1) * 384)], d: 12, checkModulus: true)
        }
    }

    public static func encapsulate(
        encapsulationKey ek: [UInt8],
        randomness32: [UInt8]? = nil
    ) throws -> (ciphertext: [UInt8], sharedSecret: [UInt8]) {
        try validateEncapsulationKey(ek)
        var m: [UInt8]
        if let provided = randomness32 {
            guard provided.count == 32 else {
                throw AgeError.invalidKey("ML-KEM-768 encapsulation randomness must be 32 bytes.")
            }
            m = provided
        } else {
            m = [UInt8](repeating: 0, count: 32)
            let st = SecRandomCopyBytes(kSecRandomDefault, 32, &m)
            precondition(st == errSecSuccess, "SecRandomCopyBytes failed")
        }
        defer { ShamirSecretSharing.zeroize(&m) }

        let hEk = sha3_256(ek)
        var mHash = m
        mHash.append(contentsOf: hEk)
        var g = sha3_512(mHash)
        defer {
            ShamirSecretSharing.zeroize(&mHash)
            ShamirSecretSharing.zeroize(&g)
        }
        let sharedSecret = Array(g[0..<32])
        let r = Array(g[32..<64])
        let ct = try kpkeEncrypt(ek: ek, m: m, r: r)
        return (ct, sharedSecret)
    }

    public static func decapsulate(decapsulationKey dk: [UInt8], ciphertext ct: [UInt8]) throws -> [UInt8] {
        guard dk.count == dkBytes else {
            throw AgeError.invalidKey("ML-KEM-768 decapsulation key must be \(dkBytes) bytes.")
        }
        guard ct.count == ctBytes else {
            throw AgeError.invalidHeader("ML-KEM-768 ciphertext must be \(ctBytes) bytes.")
        }
        let dkPke = dk[0..<(384 * k)]
        let ek = Array(dk[(384 * k)..<(384 * k + ekBytes)])
        let hEk = Array(dk[(384 * k + ekBytes)..<(384 * k + ekBytes + 32)])
        let z = Array(dk[(384 * k + ekBytes + 32)..<dkBytes])

        var mPrime = try kpkeDecrypt(dkPke: dkPke, ct: ct)
        var mHash = mPrime
        mHash.append(contentsOf: hEk)
        var g = sha3_512(mHash)
        var zCt = z
        zCt.append(contentsOf: ct)
        var kBar = shake256(zCt, outLen: 32)
        defer {
            ShamirSecretSharing.zeroize(&mPrime)
            ShamirSecretSharing.zeroize(&mHash)
            ShamirSecretSharing.zeroize(&g)
            ShamirSecretSharing.zeroize(&zCt)
            ShamirSecretSharing.zeroize(&kBar)
        }

        let kPrime = Array(g[0..<32])
        let rPrime = Array(g[32..<64])
        let cPrime = try kpkeEncrypt(ek: ek, m: mPrime, r: rPrime)

        // Constant-time select between kPrime (ct == cPrime) and kBar (implicit rejection).
        var diff: UInt8 = 0
        for i in 0..<ct.count { diff |= ct[i] ^ cPrime[i] }
        var d = diff
        d |= d >> 4
        d |= d >> 2
        d |= d >> 1
        let isZero: UInt8 = (d & 1) ^ 1 // 1 if diff == 0, 0 otherwise
        let mask: UInt8 = 0 &- isZero   // 0xFF if diff == 0, 0x00 otherwise
        var out = [UInt8](repeating: 0, count: 32)
        for i in 0..<32 {
            out[i] = (kPrime[i] & mask) | (kBar[i] & ~mask)
        }
        return out
    }
}
