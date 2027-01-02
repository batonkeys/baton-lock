import CryptoKit
import Foundation
import Security

public enum AgeError: Error, LocalizedError, Equatable {
    case invalidKey(String)
    case invalidHeader(String)
    case noMatchingIdentity
    case headerMacMismatch
    case authenticationFailed
    case truncatedPayload
    case ioError(String)

    public var errorDescription: String? {
        switch self {
        case .ioError(let m):
            return m
        case .invalidKey(let m):
            return "This key can’t be used. Check that all of it is there. (\(m))"
        case .invalidHeader(let m):
            return "This file isn’t a Baton Keys vault, or it’s damaged. Try another copy of the vault. (\(m))"
        case .noMatchingIdentity:
            return "These keys belong to a different vault."
        case .headerMacMismatch:
            return "This vault file is damaged or was changed. Try another copy of the vault."
        case .authenticationFailed:
            return "This vault can’t be opened. Either the keys belong to another vault, or the file is damaged. Try another copy of the vault."
        case .truncatedPayload:
            return "This vault file isn’t complete. Download it again, or try another copy."
        }
    }
}

public enum AgeKeyKind: String, Sendable, Equatable {
    case pq
    case x25519
}

public struct AgeKeypair: Sendable {
    public let kind: AgeKeyKind
    /// Raw 32-byte secret key (X-Wing seed for `.pq`, X25519 scalar for `.x25519`).
    public let secretBytes: [UInt8]
    /// Bech32 `age1pq1...` (PQ) or `age1...` (legacy X25519) public recipient key.
    public let publicKey: String
    /// Bech32 `AGE-SECRET-KEY-PQ-1...` (PQ) or `AGE-SECRET-KEY-1...` (legacy X25519) secret identity.
    public let secretKey: String

    public init(kind: AgeKeyKind = .pq, secretBytes: [UInt8], publicKey: String, secretKey: String) {
        self.kind = kind
        self.secretBytes = secretBytes
        self.publicKey = publicKey
        self.secretKey = secretKey
    }
}

/// Zero-dependency `age` v1 / v1.3 encryption & streaming decryption
/// (`age-encryption.org/v1`):
///   - Hybrid post-quantum `mlkem768x25519` (X-Wing: FIPS 203 ML-KEM-768 + X25519
///     + RFC 9180 HPKE Base Mode) — default for new Baton Keys vaults (`age1pq1…`)
///   - Classical `X25519` (`age1…`) — retained for backward-compatible recovery
///
/// Verified byte-for-byte against official `age v1.3` / `age-keygen -pq` CLI
/// and `batonkey/cards/lib/age.js`.
public enum AgeCrypto {
    public static let versionLine = "age-encryption.org/v1"
    public static let chunkSize = 65_536
    public static let tagSize = 16
    public static let encChunkSize = chunkSize + tagSize
    public static let xwingPublicKeyBytes = MLKEM768.ekBytes + 32 // 1216
    public static let xwingEncBytes = MLKEM768.ctBytes + 32       // 1120

    private static let x25519Info = Data("age-encryption.org/v1/X25519".utf8)
    private static let pqHpkeInfo = Data("age-encryption.org/mlkem768x25519".utf8)
    private static let headerInfo = Data("header".utf8)
    private static let payloadInfo = Data("payload".utf8)
    private static let zeroNonce12 = try! ChaChaPoly.Nonce(data: Data(repeating: 0, count: 12))
    private static let xwingLabel: [UInt8] = [0x5c, 0x2e, 0x2f, 0x2f, 0x5e, 0x5c] // \./ + /^\
    private static let hpkeV1Prefix = Data("HPKE-v1".utf8)
    // RFC 9180 suite_id: "HPKE" || KEM_ID(0x647a) || KDF_ID(0x0001) || AEAD_ID(0x0003)
    private static let hpkeSuiteId = Data([0x48, 0x50, 0x4b, 0x45, 0x64, 0x7a, 0x00, 0x01, 0x00, 0x03])
    private static let hpkeLabelPskIdHash = Data("psk_id_hash".utf8)
    private static let hpkeLabelInfoHash = Data("info_hash".utf8)
    private static let hpkeLabelSecret = Data("secret".utf8)
    private static let hpkeLabelKey = Data("key".utf8)
    private static let hpkeLabelBaseNonce = Data("base_nonce".utf8)

    // MARK: - Bech32 (BIP-173)

    private static let bech32Charset = Array("qpzry9x8gf2tvdw0s3jn54khce6mua7l")
    private static let bech32Gen: [UInt32] = [0x3b6a57b2, 0x26508e6d, 0x1ea119fa, 0x3d4233dd, 0x2a1462b3]

    private static func polymod(_ values: [UInt8]) -> UInt32 {
        var chk: UInt32 = 1
        for v in values {
            let b = chk >> 25
            chk = ((chk & 0x1ffffff) << 5) ^ UInt32(v)
            for i in 0..<5 where ((b >> i) & 1) != 0 {
                chk ^= bech32Gen[i]
            }
        }
        return chk
    }

    private static func hrpExpand(_ hrp: String) -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(hrp.utf8.count * 2 + 1)
        for b in hrp.utf8 { out.append(b >> 5) }
        out.append(0)
        for b in hrp.utf8 { out.append(b & 31) }
        return out
    }

    private static func convertBits(_ data: [UInt8], fromBits: Int, toBits: Int, pad: Bool) throws -> [UInt8] {
        var acc: UInt32 = 0
        var bits = 0
        var ret: [UInt8] = []
        let maxv: UInt32 = (1 << toBits) - 1
        for value in data {
            if UInt32(value) >> fromBits != 0 {
                throw AgeError.invalidKey("Invalid Bech32 bit value.")
            }
            acc = (acc << fromBits) | UInt32(value)
            bits += fromBits
            while bits >= toBits {
                bits -= toBits
                ret.append(UInt8((acc >> bits) & maxv))
            }
        }
        if pad {
            if bits > 0 {
                ret.append(UInt8((acc << (toBits - bits)) & maxv))
            }
        } else if bits >= fromBits || ((acc << (toBits - bits)) & maxv) != 0 {
            throw AgeError.invalidKey("Invalid Bech32 padding.")
        }
        return ret
    }

    private static func bech32Encode(hrp: String, bytes: [UInt8]) throws -> String {
        let data = try convertBits(bytes, fromBits: 8, toBits: 5, pad: true)
        var values = hrpExpand(hrp)
        values.append(contentsOf: data)
        values.append(contentsOf: [0, 0, 0, 0, 0, 0])
        let mod = polymod(values) ^ 1
        var out = hrp + "1"
        for d in data { out.append(bech32Charset[Int(d)]) }
        for i in 0..<6 {
            let idx = Int((mod >> (5 * (5 - i))) & 31)
            out.append(bech32Charset[idx])
        }
        return out
    }

    private static func bech32Decode(_ input: String) throws -> (hrp: String, bytes: [UInt8]) {
        // age v1.3 drops BIP-173's 90-char cap so 1,959-char `age1pq1…` recipients decode cleanly.
        guard input.count >= 8 && input.count <= 2500 else {
            throw AgeError.invalidKey("Invalid Bech32 length.")
        }
        var hasLower = false
        var hasUpper = false
        for b in input.utf8 {
            if b < 33 || b > 126 { throw AgeError.invalidKey("Invalid Bech32 character.") }
            if b >= 97 && b <= 122 { hasLower = true }
            if b >= 65 && b <= 90 { hasUpper = true }
        }
        if hasLower && hasUpper { throw AgeError.invalidKey("Mixed-case Bech32 key.") }
        let lower = input.lowercased()
        guard let sep = lower.lastIndex(of: "1") else {
            throw AgeError.invalidKey("Missing Bech32 separator.")
        }
        let hrp = String(lower[..<sep])
        let payloadPart = String(lower[lower.index(after: sep)...])
        guard !hrp.isEmpty, payloadPart.count >= 6 else {
            throw AgeError.invalidKey("Invalid Bech32 structure.")
        }
        var data: [UInt8] = []
        data.reserveCapacity(payloadPart.count)
        for ch in payloadPart {
            guard let idx = bech32Charset.firstIndex(of: ch) else {
                throw AgeError.invalidKey("Invalid Bech32 data character.")
            }
            data.append(UInt8(idx))
        }
        var check = hrpExpand(hrp)
        check.append(contentsOf: data)
        guard polymod(check) == 1 else {
            throw AgeError.invalidKey("Invalid Bech32 checksum.")
        }
        let bytes = try convertBits(Array(data.dropLast(6)), fromBits: 5, toBits: 8, pad: false)
        return (hrp, bytes)
    }

    // MARK: - Strict Unpadded Base64

    public static func base64NoPadEncode(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "=", with: "")
    }

    public static func base64NoPadDecode(_ str: String) throws -> Data {
        guard !str.contains("="),
              !str.contains(where: { $0.isWhitespace }) else {
            throw AgeError.invalidHeader("Non-canonical base64 in age header.")
        }
        let rem = str.count % 4
        if rem == 1 { throw AgeError.invalidHeader("Invalid base64 length.") }
        let padded = rem == 0 ? str : str + String(repeating: "=", count: 4 - rem)
        guard let data = Data(base64Encoded: padded) else {
            throw AgeError.invalidHeader("Invalid base64 in age header.")
        }
        // Reject non-zero trailing bits by checking round-trip equality.
        guard base64NoPadEncode(data) == str else {
            throw AgeError.invalidHeader("Non-canonical base64 trailing bits.")
        }
        return data
    }

    // MARK: - X-Wing KEM (ML-KEM-768 + X25519) & RFC 9180 HPKE Base Mode

    private static func hkdfSha256Expand(prk: Data, info: Data, length: Int) -> Data {
        let key = SymmetricKey(data: prk)
        var out = Data()
        out.reserveCapacity(length)
        var prev = Data()
        var counter: UInt8 = 1
        while out.count < length {
            var input = Data(capacity: prev.count + info.count + 1)
            input.append(prev)
            input.append(info)
            input.append(counter)
            counter &+= 1
            let block = Data(HMAC<SHA256>.authenticationCode(for: input, using: key))
            let take = min(block.count, length - out.count)
            out.append(block.prefix(take))
            prev = block
        }
        return out
    }

    private static func hpkeLabeledExtract(salt: Data, label: Data, ikm: Data) -> Data {
        var labeled = Data(capacity: hpkeV1Prefix.count + hpkeSuiteId.count + label.count + ikm.count)
        labeled.append(hpkeV1Prefix)
        labeled.append(hpkeSuiteId)
        labeled.append(label)
        labeled.append(ikm)
        let effectiveSalt = salt.isEmpty ? Data(repeating: 0, count: 32) : salt
        return Data(HMAC<SHA256>.authenticationCode(for: labeled, using: SymmetricKey(data: effectiveSalt)))
    }

    private static func hpkeLabeledExpand(prk: Data, label: Data, info: Data, length: Int) -> Data {
        var labeled = Data(capacity: 2 + hpkeV1Prefix.count + hpkeSuiteId.count + label.count + info.count)
        labeled.append(UInt8((length >> 8) & 0xff))
        labeled.append(UInt8(length & 0xff))
        labeled.append(hpkeV1Prefix)
        labeled.append(hpkeSuiteId)
        labeled.append(label)
        labeled.append(info)
        return hkdfSha256Expand(prk: prk, info: labeled, length: length)
    }

    private static func hpkeKeyScheduleBase(sharedSecret: [UInt8], info: Data) throws -> (key: SymmetricKey, nonce: ChaChaPoly.Nonce) {
        let empty = Data()
        let pskIdHash = hpkeLabeledExtract(salt: empty, label: hpkeLabelPskIdHash, ikm: empty)
        let infoHash = hpkeLabeledExtract(salt: empty, label: hpkeLabelInfoHash, ikm: info)
        var ksContext = Data(capacity: 1 + pskIdHash.count + infoHash.count)
        ksContext.append(0x00) // mode_base
        ksContext.append(pskIdHash)
        ksContext.append(infoHash)
        let secret = hpkeLabeledExtract(salt: Data(sharedSecret), label: hpkeLabelSecret, ikm: empty)
        let keyData = hpkeLabeledExpand(prk: secret, label: hpkeLabelKey, info: ksContext, length: 32)
        let nonceData = hpkeLabeledExpand(prk: secret, label: hpkeLabelBaseNonce, info: ksContext, length: 12)
        return (SymmetricKey(data: keyData), try ChaChaPoly.Nonce(data: nonceData))
    }

    private static func xwingCombiner(ssPQ: [UInt8], ssT: [UInt8], ctT: [UInt8], ekT: [UInt8]) -> [UInt8] {
        var buf: [UInt8] = []
        buf.reserveCapacity(32 + 32 + 32 + 32 + xwingLabel.count)
        buf.append(contentsOf: ssPQ)
        buf.append(contentsOf: ssT)
        buf.append(contentsOf: ctT)
        buf.append(contentsOf: ekT)
        buf.append(contentsOf: xwingLabel)
        defer { ShamirSecretSharing.zeroize(&buf) }
        return MLKEM768.sha3_256(buf)
    }

    private static func xwingExpandSeed(_ seed32: [UInt8]) throws -> (
        ekPQ: [UInt8], dkPQ: [UInt8], skT: [UInt8], ekT: [UInt8], pkR: [UInt8]
    ) {
        guard seed32.count == 32 else {
            throw AgeError.invalidKey("X-Wing seed must be 32 bytes.")
        }
        var expanded = MLKEM768.shake256(seed32, outLen: 96)
        defer { ShamirSecretSharing.zeroize(&expanded) }
        let seedPQ = Array(expanded[0..<64])
        let skT = Array(expanded[64..<96])
        let (ekPQ, dkPQ) = try MLKEM768.keyGen(seed64: seedPQ)
        let privT = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: Data(skT))
        let ekT = Array(privT.publicKey.rawRepresentation)
        var pkR: [UInt8] = []
        pkR.reserveCapacity(xwingPublicKeyBytes)
        pkR.append(contentsOf: ekPQ)
        pkR.append(contentsOf: ekT)
        return (ekPQ, dkPQ, skT, ekT, pkR)
    }

    public static func xwingPublicKey(fromSeed seed32: [UInt8]) throws -> [UInt8] {
        var (_, dkPQ, skT, _, pkR) = try xwingExpandSeed(seed32)
        ShamirSecretSharing.zeroize(&dkPQ)
        ShamirSecretSharing.zeroize(&skT)
        return pkR
    }

    private static func xwingEncap(pkR: [UInt8]) throws -> (enc: [UInt8], ss: [UInt8]) {
        guard pkR.count == xwingPublicKeyBytes else {
            throw AgeError.invalidKey("X-Wing public key must be \(xwingPublicKeyBytes) bytes.")
        }
        let ekPQ = Array(pkR[0..<MLKEM768.ekBytes])
        let ekT = Array(pkR[MLKEM768.ekBytes..<xwingPublicKeyBytes])
        try MLKEM768.validateEncapsulationKey(ekPQ)

        var (ctPQ, ssPQ) = try MLKEM768.encapsulate(encapsulationKey: ekPQ)
        defer { ShamirSecretSharing.zeroize(&ssPQ) }

        let recipientT = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: Data(ekT))
        let ephemeralT = Curve25519.KeyAgreement.PrivateKey()
        let ctT = Array(ephemeralT.publicKey.rawRepresentation)
        let sharedT = try ephemeralT.sharedSecretFromKeyAgreement(with: recipientT)
        var ssT = sharedT.withUnsafeBytes { Array($0) }
        defer { ShamirSecretSharing.zeroize(&ssT) }
        guard ssT.contains(where: { $0 != 0 }) else {
            throw AgeError.invalidKey("Low-order X25519 public key.")
        }

        let ss = xwingCombiner(ssPQ: ssPQ, ssT: ssT, ctT: ctT, ekT: ekT)
        var enc: [UInt8] = []
        enc.reserveCapacity(xwingEncBytes)
        enc.append(contentsOf: ctPQ)
        enc.append(contentsOf: ctT)
        return (enc, ss)
    }

    private static func xwingDecap(enc: [UInt8], seed32: [UInt8]) throws -> [UInt8] {
        guard enc.count == xwingEncBytes else {
            throw AgeError.invalidHeader("Invalid X-Wing encapsulated key length.")
        }
        var (_, dkPQ, skT, ekT, _) = try xwingExpandSeed(seed32)
        defer {
            ShamirSecretSharing.zeroize(&dkPQ)
            ShamirSecretSharing.zeroize(&skT)
        }
        let ctPQ = Array(enc[0..<MLKEM768.ctBytes])
        let ctT = Array(enc[MLKEM768.ctBytes..<xwingEncBytes])
        var ssPQ = try MLKEM768.decapsulate(decapsulationKey: dkPQ, ciphertext: ctPQ)
        defer { ShamirSecretSharing.zeroize(&ssPQ) }

        let privT = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: Data(skT))
        let epkT = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: Data(ctT))
        let sharedT = try privT.sharedSecretFromKeyAgreement(with: epkT)
        var ssT = sharedT.withUnsafeBytes { Array($0) }
        defer { ShamirSecretSharing.zeroize(&ssT) }
        guard ssT.contains(where: { $0 != 0 }) else {
            throw AgeError.invalidHeader("Low-order X25519 ephemeral key.")
        }
        return xwingCombiner(ssPQ: ssPQ, ssT: ssT, ctT: ctT, ekT: ekT)
    }

    // MARK: - Keypair & Encoding

    public static func encodePQPublicKey(_ pubBytes: [UInt8]) throws -> String {
        guard pubBytes.count == xwingPublicKeyBytes else {
            throw AgeError.invalidKey("PQ public key must be \(xwingPublicKeyBytes) bytes.")
        }
        return try bech32Encode(hrp: "age1pq", bytes: pubBytes)
    }

    public static func decodePQPublicKey(_ recipient: String) throws -> [UInt8] {
        guard recipient == recipient.lowercased() else {
            throw AgeError.invalidKey("age public key must be lowercase.")
        }
        let (hrp, bytes) = try bech32Decode(recipient)
        guard hrp == "age1pq", bytes.count == xwingPublicKeyBytes else {
            throw AgeError.invalidKey("Invalid age PQ public key.")
        }
        try MLKEM768.validateEncapsulationKey(Array(bytes[0..<MLKEM768.ekBytes]))
        return bytes
    }

    public static func isValidPQPublicKey(_ recipient: String) -> Bool {
        (try? decodePQPublicKey(recipient)) != nil
    }

    public static func encodeX25519PublicKey(_ pubBytes: [UInt8]) throws -> String {
        guard pubBytes.count == 32 else { throw AgeError.invalidKey("X25519 public key must be 32 bytes.") }
        return try bech32Encode(hrp: "age", bytes: pubBytes)
    }

    public static func decodeX25519PublicKey(_ recipient: String) throws -> [UInt8] {
        guard recipient == recipient.lowercased() else {
            throw AgeError.invalidKey("age public key must be lowercase.")
        }
        let (hrp, bytes) = try bech32Decode(recipient)
        guard hrp == "age", bytes.count == 32 else {
            throw AgeError.invalidKey("Invalid age X25519 public key.")
        }
        return bytes
    }

    public static func isValidX25519PublicKey(_ recipient: String) -> Bool {
        (try? decodeX25519PublicKey(recipient)) != nil
    }

    public static func encodePublicKey(_ pubBytes: [UInt8]) throws -> String {
        if pubBytes.count == xwingPublicKeyBytes {
            return try encodePQPublicKey(pubBytes)
        }
        if pubBytes.count == 32 {
            return try encodeX25519PublicKey(pubBytes)
        }
        throw AgeError.invalidKey("Public key must be \(xwingPublicKeyBytes) bytes (PQ) or 32 bytes (X25519).")
    }

    public static func decodePublicKey(_ recipient: String) throws -> [UInt8] {
        guard recipient == recipient.lowercased() else {
            throw AgeError.invalidKey("age public key must be lowercase.")
        }
        let (hrp, bytes) = try bech32Decode(recipient)
        if hrp == "age1pq", bytes.count == xwingPublicKeyBytes {
            try MLKEM768.validateEncapsulationKey(Array(bytes[0..<MLKEM768.ekBytes]))
            return bytes
        }
        if hrp == "age", bytes.count == 32 {
            return bytes
        }
        throw AgeError.invalidKey("Invalid age public key.")
    }

    public static func isValidPublicKey(_ recipient: String) -> Bool {
        (try? decodePublicKey(recipient)) != nil
    }

    public static func encodePQSecretKey(_ seedBytes: [UInt8]) throws -> String {
        guard seedBytes.count == 32 else { throw AgeError.invalidKey("PQ secret seed must be 32 bytes.") }
        return try bech32Encode(hrp: "age-secret-key-pq-", bytes: seedBytes).uppercased()
    }

    public static func decodePQSecretKey(_ identity: String) throws -> [UInt8] {
        guard identity == identity.uppercased() else {
            throw AgeError.invalidKey("age secret key must be uppercase.")
        }
        let (hrp, bytes) = try bech32Decode(identity)
        guard hrp == "age-secret-key-pq-", bytes.count == 32 else {
            throw AgeError.invalidKey("Invalid age PQ secret key.")
        }
        return bytes
    }

    public static func encodeX25519SecretKey(_ secretBytes: [UInt8]) throws -> String {
        guard secretBytes.count == 32 else { throw AgeError.invalidKey("Secret key must be 32 bytes.") }
        return try bech32Encode(hrp: "age-secret-key-", bytes: secretBytes).uppercased()
    }

    public static func decodeX25519SecretKey(_ identity: String) throws -> [UInt8] {
        guard identity == identity.uppercased() else {
            throw AgeError.invalidKey("age secret key must be uppercase.")
        }
        let (hrp, bytes) = try bech32Decode(identity)
        guard hrp == "age-secret-key-", bytes.count == 32 else {
            throw AgeError.invalidKey("Invalid age X25519 secret key.")
        }
        return bytes
    }

    public static func parseSecretKey(_ identity: String) throws -> (kind: AgeKeyKind, secretBytes: [UInt8]) {
        guard identity == identity.uppercased() else {
            throw AgeError.invalidKey("age secret key must be uppercase.")
        }
        let (hrp, bytes) = try bech32Decode(identity)
        if hrp == "age-secret-key-pq-", bytes.count == 32 {
            return (.pq, bytes)
        }
        if hrp == "age-secret-key-", bytes.count == 32 {
            return (.x25519, bytes)
        }
        throw AgeError.invalidKey("Invalid age secret key.")
    }

    public static func encodeSecretKey(_ secretBytes: [UInt8], kind: AgeKeyKind = .pq) throws -> String {
        switch kind {
        case .pq: return try encodePQSecretKey(secretBytes)
        case .x25519: return try encodeX25519SecretKey(secretBytes)
        }
    }

    public static func decodeSecretKey(_ identity: String) throws -> [UInt8] {
        try parseSecretKey(identity).secretBytes
    }

    public static func isValidSecretKey(_ identity: String) -> Bool {
        (try? parseSecretKey(identity)) != nil
    }

    public static func publicKey(fromSecretBytes secretBytes: [UInt8], kind: AgeKeyKind = .pq) throws -> String {
        guard secretBytes.count == 32 else { throw AgeError.invalidKey("Secret key must be 32 bytes.") }
        switch kind {
        case .pq:
            let pkR = try xwingPublicKey(fromSeed: secretBytes)
            return try encodePQPublicKey(pkR)
        case .x25519:
            let priv = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: Data(secretBytes))
            return try encodeX25519PublicKey(Array(priv.publicKey.rawRepresentation))
        }
    }

    public static func generateKeypair() throws -> AgeKeypair {
        var secretBytes = [UInt8](repeating: 0, count: 32)
        let st = SecRandomCopyBytes(kSecRandomDefault, 32, &secretBytes)
        precondition(st == errSecSuccess, "SecRandomCopyBytes failed")
        let pub = try publicKey(fromSecretBytes: secretBytes, kind: .pq)
        let sec = try encodePQSecretKey(secretBytes)
        return AgeKeypair(kind: .pq, secretBytes: secretBytes, publicKey: pub, secretKey: sec)
    }

    public static func generateX25519Keypair() throws -> AgeKeypair {
        var secretBytes = [UInt8](repeating: 0, count: 32)
        let st = SecRandomCopyBytes(kSecRandomDefault, 32, &secretBytes)
        precondition(st == errSecSuccess, "SecRandomCopyBytes failed")
        let pub = try publicKey(fromSecretBytes: secretBytes, kind: .x25519)
        let sec = try encodeX25519SecretKey(secretBytes)
        return AgeKeypair(kind: .x25519, secretBytes: secretBytes, publicKey: pub, secretKey: sec)
    }

    private static func randomBytes(_ count: Int) -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        let st = SecRandomCopyBytes(kSecRandomDefault, count, &bytes)
        precondition(st == errSecSuccess, "SecRandomCopyBytes failed")
        return Data(bytes)
    }

    // MARK: - STREAM Nonce & Header Construction

    private static func makeStreamNonce(counter: UInt64, isFinal: Bool) throws -> ChaChaPoly.Nonce {
        var bytes = [UInt8](repeating: 0, count: 12)
        var c = counter
        for i in stride(from: 10, through: 0, by: -1) {
            bytes[i] = UInt8(c & 0xff)
            c >>= 8
        }
        bytes[11] = isFinal ? 1 : 0
        return try ChaChaPoly.Nonce(data: Data(bytes))
    }

    private static func buildHeader(recipientPublicKey: String) throws -> (headerBytes: Data, fileKey: SymmetricKey) {
        let recipientPubBytes = try decodePublicKey(recipientPublicKey)
        let fileKeyData = randomBytes(16)
        let fileKey = SymmetricKey(data: fileKeyData)
        let headerNoMac: String

        if recipientPubBytes.count == xwingPublicKeyBytes {
            var (enc, ss) = try xwingEncap(pkR: recipientPubBytes)
            defer { ShamirSecretSharing.zeroize(&ss) }
            let (wrapKey, wrapNonce) = try hpkeKeyScheduleBase(sharedSecret: ss, info: pqHpkeInfo)
            let sealed = try ChaChaPoly.seal(fileKeyData, using: wrapKey, nonce: wrapNonce)
            var wrappedFileKey = Data(capacity: 32)
            wrappedFileKey.append(sealed.ciphertext)
            wrappedFileKey.append(sealed.tag)
            headerNoMac = "\(versionLine)\n-> mlkem768x25519 \(base64NoPadEncode(Data(enc)))\n\(base64NoPadEncode(wrappedFileKey))\n---"
        } else {
            let recipientPub = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: Data(recipientPubBytes))
            let ephemeral = Curve25519.KeyAgreement.PrivateKey()
            let ephemeralPubData = ephemeral.publicKey.rawRepresentation

            let shared = try ephemeral.sharedSecretFromKeyAgreement(with: recipientPub)
            let sharedData = shared.withUnsafeBytes { Data($0) }
            guard sharedData.contains(where: { $0 != 0 }) else {
                throw AgeError.invalidKey("Low-order X25519 public key.")
            }

            var salt = Data(capacity: 64)
            salt.append(ephemeralPubData)
            salt.append(Data(recipientPubBytes))

            let wrapKey = HKDF<SHA256>.deriveKey(
                inputKeyMaterial: SymmetricKey(data: sharedData),
                salt: salt,
                info: x25519Info,
                outputByteCount: 32
            )
            let sealed = try ChaChaPoly.seal(fileKeyData, using: wrapKey, nonce: zeroNonce12)
            var wrappedFileKey = Data(capacity: 32)
            wrappedFileKey.append(sealed.ciphertext)
            wrappedFileKey.append(sealed.tag)
            headerNoMac = "\(versionLine)\n-> X25519 \(base64NoPadEncode(ephemeralPubData))\n\(base64NoPadEncode(wrappedFileKey))\n---"
        }

        let hmacKey = HKDF<SHA256>.deriveKey(
            inputKeyMaterial: fileKey,
            salt: Data(),
            info: headerInfo,
            outputByteCount: 32
        )
        let mac = HMAC<SHA256>.authenticationCode(for: Data(headerNoMac.utf8), using: hmacKey)
        let fullHeader = "\(headerNoMac) \(base64NoPadEncode(Data(mac)))\n"
        return (Data(fullHeader.utf8), fileKey)
    }

    // MARK: - Header Parsing

    private struct ParsedStanza {
        let type: String
        let args: [String]
        let body: Data
    }

    private struct ParsedHeader {
        let stanzas: [ParsedStanza]
        let mac: Data
        let headerNoMacBytes: Data
        let payloadOffset: Int
    }

    private static func parseHeader(from bytes: Data) throws -> ParsedHeader {
        guard bytes.count >= 32 else { throw AgeError.invalidHeader("File is not an age v1 encrypted vault.") }
        let limit = min(bytes.count, 65_536)
        var lines: [String] = []
        var pos = 0
        var macLineStart = -1
        var payloadOffset = -1

        while pos < limit {
            guard let nlIdx = bytes[pos..<limit].firstIndex(of: 0x0a) else { break }
            let slice = bytes[pos..<nlIdx]
            for b in slice {
                if b < 0x20 || b > 0x7e { throw AgeError.invalidHeader("Invalid characters in age header.") }
            }
            guard let line = String(bytes: slice, encoding: .ascii) else {
                throw AgeError.invalidHeader("Non-ASCII age header.")
            }
            lines.append(line)
            if line.hasPrefix("--- ") {
                macLineStart = pos
                payloadOffset = nlIdx + 1
                break
            }
            pos = nlIdx + 1
        }
        guard payloadOffset > 0, lines.count >= 4, lines[0] == versionLine else {
            throw AgeError.invalidHeader("File is not an age v1 encrypted vault.")
        }
        let macLine = lines[lines.count - 1]
        let macB64 = String(macLine.dropFirst(4))
        guard macB64.count == 43 else { throw AgeError.invalidHeader("Invalid age header MAC.") }
        let mac = try base64NoPadDecode(macB64)
        guard mac.count == 32 else { throw AgeError.invalidHeader("Invalid age header MAC length.") }

        var stanzas: [ParsedStanza] = []
        var i = 1
        while i < lines.count - 1 {
            let head = lines[i]
            guard head.hasPrefix("-> ") else { throw AgeError.invalidHeader("Invalid age stanza.") }
            let args = head.dropFirst(3).split(separator: " ", omittingEmptySubsequences: false).map(String.init)
            guard !args.isEmpty, !args.contains(where: { $0.isEmpty }) else {
                throw AgeError.invalidHeader("Invalid age stanza arguments.")
            }
            i += 1
            var bodyLines: [String] = []
            while i < lines.count - 1 && !lines[i].hasPrefix("-> ") {
                let bl = lines[i]
                if bl.count > 64 { throw AgeError.invalidHeader("age stanza line too long.") }
                bodyLines.append(bl)
                i += 1
                if bl.count < 64 { break }
            }
            guard let last = bodyLines.last, last.count < 64 else {
                throw AgeError.invalidHeader("Unterminated age stanza.")
            }
            let body = try base64NoPadDecode(bodyLines.joined())
            stanzas.append(ParsedStanza(type: args[0], args: Array(args.dropFirst()), body: body))
        }
        guard !stanzas.isEmpty else { throw AgeError.invalidHeader("No recipient stanzas in age header.") }
        let headerNoMacBytes = bytes.prefix(macLineStart + 3)
        return ParsedHeader(stanzas: stanzas, mac: mac, headerNoMacBytes: Data(headerNoMacBytes), payloadOffset: payloadOffset)
    }

    private static func unwrapFileKey(header: ParsedHeader, secretBytes: [UInt8], kind: AgeKeyKind? = nil) throws -> SymmetricKey {
        guard secretBytes.count == 32 else { throw AgeError.invalidKey("Secret key must be 32 bytes.") }
        var cachedX25519Priv: Curve25519.KeyAgreement.PrivateKey?

        var foundFileKey: Data?
        for stanza in header.stanzas {
            if stanza.type == "mlkem768x25519", (kind == nil || kind == .pq), stanza.args.count == 1 {
                guard let encData = try? base64NoPadDecode(stanza.args[0]),
                      encData.count == xwingEncBytes,
                      stanza.body.count == 32,
                      var ss = try? xwingDecap(enc: Array(encData), seed32: secretBytes) else {
                    continue
                }
                defer { ShamirSecretSharing.zeroize(&ss) }
                guard let (wrapKey, wrapNonce) = try? hpkeKeyScheduleBase(sharedSecret: ss, info: pqHpkeInfo) else {
                    continue
                }
                let ct = stanza.body.prefix(16)
                let tag = stanza.body.suffix(16)
                if let box = try? ChaChaPoly.SealedBox(nonce: wrapNonce, ciphertext: ct, tag: tag),
                   let unwrapped = try? ChaChaPoly.open(box, using: wrapKey),
                   unwrapped.count == 16 {
                    foundFileKey = unwrapped
                    break
                }
            } else if stanza.type == "X25519", (kind == nil || kind == .x25519), stanza.args.count == 1 {
                guard let epkData = try? base64NoPadDecode(stanza.args[0]),
                      epkData.count == 32,
                      stanza.body.count == 32,
                      let epk = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: epkData) else {
                    continue
                }
                let priv: Curve25519.KeyAgreement.PrivateKey
                if let existing = cachedX25519Priv {
                    priv = existing
                } else if let created = try? Curve25519.KeyAgreement.PrivateKey(rawRepresentation: Data(secretBytes)) {
                    cachedX25519Priv = created
                    priv = created
                } else {
                    continue
                }
                guard let shared = try? priv.sharedSecretFromKeyAgreement(with: epk) else { continue }
                let sharedData = shared.withUnsafeBytes { Data($0) }
                guard sharedData.contains(where: { $0 != 0 }) else { continue }
                var salt = Data(capacity: 64)
                salt.append(epkData)
                salt.append(priv.publicKey.rawRepresentation)
                let wrapKey = HKDF<SHA256>.deriveKey(
                    inputKeyMaterial: SymmetricKey(data: sharedData),
                    salt: salt,
                    info: x25519Info,
                    outputByteCount: 32
                )
                let ct = stanza.body.prefix(16)
                let tag = stanza.body.suffix(16)
                if let box = try? ChaChaPoly.SealedBox(nonce: zeroNonce12, ciphertext: ct, tag: tag),
                   let unwrapped = try? ChaChaPoly.open(box, using: wrapKey),
                   unwrapped.count == 16 {
                    foundFileKey = unwrapped
                    break
                }
            }
        }
        guard let fkData = foundFileKey else { throw AgeError.noMatchingIdentity }
        let fileKey = SymmetricKey(data: fkData)

        let hmacKey = HKDF<SHA256>.deriveKey(
            inputKeyMaterial: fileKey,
            salt: Data(),
            info: headerInfo,
            outputByteCount: 32
        )
        guard HMAC<SHA256>.isValidAuthenticationCode(header.mac, authenticating: header.headerNoMacBytes, using: hmacKey) else {
            throw AgeError.headerMacMismatch
        }
        return fileKey
    }

    // MARK: - In-Memory Encrypt / Decrypt

    public static func encrypt(_ plaintext: Data, recipientPublicKey: String) throws -> Data {
        let (headerBytes, fileKey) = try buildHeader(recipientPublicKey: recipientPublicKey)
        let streamNonce = randomBytes(16)
        let payloadKey = HKDF<SHA256>.deriveKey(
            inputKeyMaterial: fileKey,
            salt: streamNonce,
            info: payloadInfo,
            outputByteCount: 32
        )

        var out = Data()
        out.reserveCapacity(headerBytes.count + 16 + plaintext.count + max(1, (plaintext.count + chunkSize - 1) / chunkSize) * tagSize)
        out.append(headerBytes)
        out.append(streamNonce)

        if plaintext.isEmpty {
            let box = try ChaChaPoly.seal(Data(), using: payloadKey, nonce: try makeStreamNonce(counter: 0, isFinal: true))
            out.append(box.ciphertext)
            out.append(box.tag)
        } else {
            var offset = 0
            var counter: UInt64 = 0
            while offset < plaintext.count {
                let end = min(offset + chunkSize, plaintext.count)
                let isFinal = end == plaintext.count
                let chunk = plaintext[offset..<end]
                let box = try ChaChaPoly.seal(chunk, using: payloadKey, nonce: try makeStreamNonce(counter: counter, isFinal: isFinal))
                out.append(box.ciphertext)
                out.append(box.tag)
                offset = end
                counter += 1
            }
        }
        return out
    }

    public static func zeroizeData(_ data: inout Data) {
        guard !data.isEmpty else { return }
        data.withUnsafeMutableBytes { buf in
            if let base = buf.baseAddress {
                _ = memset_s(base, buf.count, 0, buf.count)
            }
        }
    }

    public static func sha256Hex(of data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    public static func sha256Hex(fileAt url: URL) throws -> (size: UInt64, sha256: String) {
        let fh = try FileHandle(forReadingFrom: url)
        defer { try? fh.close() }
        var hasher = SHA256()
        var total: UInt64 = 0
        while true {
            guard let chunk = try fh.read(upToCount: chunkSize), !chunk.isEmpty else { break }
            hasher.update(data: chunk)
            total &+= UInt64(chunk.count)
        }
        let digest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        return (total, digest)
    }

    public static func decrypt(_ ciphertext: Data, secretBytes: [UInt8]) throws -> Data {
        let header = try parseHeader(from: ciphertext)
        let fileKey = try unwrapFileKey(header: header, secretBytes: secretBytes)
        guard ciphertext.count >= header.payloadOffset + 16 + tagSize else {
            throw AgeError.truncatedPayload
        }
        let streamNonce = ciphertext[header.payloadOffset..<(header.payloadOffset + 16)]
        let payloadKey = HKDF<SHA256>.deriveKey(
            inputKeyMaterial: fileKey,
            salt: Data(streamNonce),
            info: payloadInfo,
            outputByteCount: 32
        )

        var out = Data()
        var succeeded = false
        defer {
            if !succeeded { zeroizeData(&out) }
        }
        var pos = header.payloadOffset + 16
        var counter: UInt64 = 0
        while pos < ciphertext.count {
            let remaining = ciphertext.count - pos
            let isLast = remaining <= encChunkSize
            let chunkLen = isLast ? remaining : encChunkSize
            guard chunkLen >= tagSize else { throw AgeError.truncatedPayload }
            let ctEnd = pos + chunkLen - tagSize
            let ct = ciphertext[pos..<ctEnd]
            let tag = ciphertext[ctEnd..<(pos + chunkLen)]
            let nonce = try makeStreamNonce(counter: counter, isFinal: isLast)
            let box = try ChaChaPoly.SealedBox(nonce: nonce, ciphertext: ct, tag: tag)
            var plain: Data
            do {
                plain = try ChaChaPoly.open(box, using: payloadKey)
            } catch {
                throw AgeError.authenticationFailed
            }
            defer { zeroizeData(&plain) }
            if isLast && counter > 0 && plain.isEmpty {
                throw AgeError.authenticationFailed
            }
            out.append(plain)
            pos += chunkLen
            counter += 1
        }
        succeeded = true
        return out
    }

    // MARK: - Streaming File Encrypt / Decrypt (constant 64 KiB RAM for multi-GB vaults)

    private static let maxHeaderBytes = 65_536

    /// Reads up to `count` bytes, looping across short non-EOF reads until either
    /// `count` bytes are accumulated or true EOF is reached.
    private static func readAccumulated(from fh: FileHandle, upTo count: Int) throws -> Data {
        var buf = Data()
        buf.reserveCapacity(min(count, chunkSize + tagSize))
        while buf.count < count {
            let need = count - buf.count
            guard let chunk = try fh.read(upToCount: need), !chunk.isEmpty else {
                break
            }
            buf.append(chunk)
        }
        return buf
    }

    private static func readHeaderData(from fh: FileHandle) throws -> Data {
        try readAccumulated(from: fh, upTo: maxHeaderBytes)
    }

    /// Publishes a fully-verified staged file into `outputURL` while preserving
    /// any existing destination file if copying fails or runs out of disk space.
    /// Uses macOS's sandbox-sanctioned `.itemReplacementDirectory` on the
    /// destination volume for atomic replacement whenever available.
    public static func publishStagedFile(from stagedURL: URL, to outputURL: URL) throws {
        let fm = FileManager.default
        if let replaceDir = try? fm.url(
            for: .itemReplacementDirectory,
            in: .userDomainMask,
            appropriateFor: outputURL,
            create: true
        ) {
            defer { try? fm.removeItem(at: replaceDir) }
            let candidate = replaceDir.appendingPathComponent(outputURL.lastPathComponent)
            try copyStreamed(from: stagedURL, to: candidate)
            if fm.fileExists(atPath: outputURL.path) {
                _ = try fm.replaceItemAt(outputURL, withItemAt: candidate, backupItemName: nil, options: [])
            } else {
                try fm.moveItem(at: candidate, to: outputURL)
            }
            return
        }
        if fm.fileExists(atPath: outputURL.path) {
            throw AgeError.ioError("Baton Lock can’t replace that file on this disk. Choose a new file name.")
        }
        try copyStreamed(from: stagedURL, to: outputURL)
    }

    private static func copyStreamed(from srcURL: URL, to dstURL: URL) throws {
        let fm = FileManager.default
        if !fm.fileExists(atPath: dstURL.path) {
            guard fm.createFile(atPath: dstURL.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
                throw AgeError.ioError("Baton Lock couldn’t save the file there. Choose another folder.")
            }
        }
        let reader = try FileHandle(forReadingFrom: srcURL)
        defer { try? reader.close() }
        let writer = try FileHandle(forWritingTo: dstURL)
        defer { try? writer.close() }
        try writer.truncate(atOffset: 0)
        while true {
            if Task.isCancelled { throw CancellationError() }
            let buf = try readAccumulated(from: reader, upTo: chunkSize)
            if buf.isEmpty { break }
            try writer.write(contentsOf: buf)
        }
        try writer.synchronize()
    }

    public static func encryptFile(
        inputURL: URL,
        outputURL: URL,
        recipientPublicKey: String,
        progress: (@Sendable (Double) -> Void)? = nil
    ) throws {
        let attrs = try FileManager.default.attributesOfItem(atPath: inputURL.path)
        let totalBytes = (attrs[.size] as? NSNumber)?.uint64Value ?? 0
        let reader = try FileHandle(forReadingFrom: inputURL)
        defer { try? reader.close() }

        let fm = FileManager.default
        let tempURL = fm.temporaryDirectory
            .appendingPathComponent(".baton-seal-\(UUID().uuidString).tmp")
        defer { try? fm.removeItem(at: tempURL) }

        guard fm.createFile(atPath: tempURL.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw AgeError.ioError("Baton Lock couldn’t save a temporary file. Check that there’s enough free space.")
        }
        let writer = try FileHandle(forWritingTo: tempURL)
        var writerClosed = false
        defer { if !writerClosed { try? writer.close() } }

        let (headerBytes, fileKey) = try buildHeader(recipientPublicKey: recipientPublicKey)
        let streamNonce = randomBytes(16)
        let payloadKey = HKDF<SHA256>.deriveKey(
            inputKeyMaterial: fileKey,
            salt: streamNonce,
            info: payloadInfo,
            outputByteCount: 32
        )

        try writer.write(contentsOf: headerBytes)
        try writer.write(contentsOf: streamNonce)

        if totalBytes == 0 {
            let box = try ChaChaPoly.seal(Data(), using: payloadKey, nonce: try makeStreamNonce(counter: 0, isFinal: true))
            try writer.write(contentsOf: box.ciphertext)
            try writer.write(contentsOf: box.tag)
            try writer.synchronize()
            try writer.close()
            writerClosed = true
            try publishStagedFile(from: tempURL, to: outputURL)
            progress?(1.0)
            return
        }

        var bytesRead: UInt64 = 0
        var counter: UInt64 = 0
        var currentChunk = try readAccumulated(from: reader, upTo: chunkSize)
        while !currentChunk.isEmpty {
            if Task.isCancelled { throw CancellationError() }
            let nextChunk = try readAccumulated(from: reader, upTo: chunkSize)
            let isFinal = nextChunk.isEmpty
            let box = try ChaChaPoly.seal(currentChunk, using: payloadKey, nonce: try makeStreamNonce(counter: counter, isFinal: isFinal))
            try writer.write(contentsOf: box.ciphertext)
            try writer.write(contentsOf: box.tag)
            bytesRead += UInt64(currentChunk.count)
            counter += 1
            if totalBytes > 0 {
                progress?(min(1.0, Double(bytesRead) / Double(totalBytes)))
            }
            currentChunk = nextChunk
        }
        guard bytesRead == totalBytes else {
            throw AgeError.ioError("One of your files changed while it was being locked. Close it in other apps and try again.")
        }
        try writer.synchronize()
        try writer.close()
        writerClosed = true
        try publishStagedFile(from: tempURL, to: outputURL)
    }

    public static func decryptFile(
        inputURL: URL,
        outputURL: URL,
        secretBytes: [UInt8],
        progress: (@Sendable (Double) -> Void)? = nil
    ) throws {
        let attrs = try FileManager.default.attributesOfItem(atPath: inputURL.path)
        let totalBytes = (attrs[.size] as? NSNumber)?.uint64Value ?? 0
        guard totalBytes >= 64 else { throw AgeError.truncatedPayload }

        let reader = try FileHandle(forReadingFrom: inputURL)
        defer { try? reader.close() }

        let headData = try readHeaderData(from: reader)
        let header = try parseHeader(from: headData)
        let fileKey = try unwrapFileKey(header: header, secretBytes: secretBytes)

        let payloadStart = UInt64(header.payloadOffset)
        guard totalBytes >= payloadStart + 16 + UInt64(tagSize) else {
            throw AgeError.truncatedPayload
        }
        try reader.seek(toOffset: payloadStart)
        let streamNonce = try readAccumulated(from: reader, upTo: 16)
        guard streamNonce.count == 16 else {
            throw AgeError.truncatedPayload
        }
        let payloadKey = HKDF<SHA256>.deriveKey(
            inputKeyMaterial: fileKey,
            salt: streamNonce,
            info: payloadInfo,
            outputByteCount: 32
        )

        let fm = FileManager.default
        let tempURL = fm.temporaryDirectory
            .appendingPathComponent(".baton-dec-\(UUID().uuidString).tmp")
        defer {
            // Overwrite plaintext temporary zip with zeros before unlinking.
            if let size = (try? fm.attributesOfItem(atPath: tempURL.path)[.size] as? NSNumber)?.intValue,
               size > 0,
               let fh = try? FileHandle(forWritingTo: tempURL) {
                let zeros = Data(repeating: 0, count: min(size, 65_536))
                var remaining = size
                while remaining > 0 {
                    let n = min(remaining, zeros.count)
                    try? fh.write(contentsOf: n == zeros.count ? zeros : zeros.prefix(n))
                    remaining -= n
                }
                try? fh.synchronize()
                try? fh.close()
            }
            try? fm.removeItem(at: tempURL)
        }
        guard fm.createFile(atPath: tempURL.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw AgeError.ioError("Baton Lock couldn’t save a temporary file. Check that there’s enough free space.")
        }
        let writer = try FileHandle(forWritingTo: tempURL)
        var writerClosed = false
        defer { if !writerClosed { try? writer.close() } }

        let payloadBytes = totalBytes - payloadStart - 16
        var processed: UInt64 = 0
        var counter: UInt64 = 0
        while processed < payloadBytes {
            if Task.isCancelled { throw CancellationError() }
            let remaining = payloadBytes - processed
            let isLast = remaining <= UInt64(encChunkSize)
            let toRead = Int(isLast ? remaining : UInt64(encChunkSize))
            guard toRead >= tagSize else { throw AgeError.truncatedPayload }
            let enc = try readAccumulated(from: reader, upTo: toRead)
            guard enc.count == toRead else { throw AgeError.truncatedPayload }
            let ct = enc.prefix(toRead - tagSize)
            let tag = enc.suffix(tagSize)
            let nonce = try makeStreamNonce(counter: counter, isFinal: isLast)
            let box = try ChaChaPoly.SealedBox(nonce: nonce, ciphertext: ct, tag: tag)
            let plain: Data
            do {
                plain = try ChaChaPoly.open(box, using: payloadKey)
            } catch {
                throw AgeError.authenticationFailed
            }
            if isLast && counter > 0 && plain.isEmpty {
                throw AgeError.authenticationFailed
            }
            if !plain.isEmpty {
                try writer.write(contentsOf: plain)
            }
            processed += UInt64(toRead)
            counter += 1
            if payloadBytes > 0 {
                progress?(min(1.0, Double(processed) / Double(payloadBytes)))
            }
        }
        try writer.synchronize()
        try writer.close()
        writerClosed = true
        try publishStagedFile(from: tempURL, to: outputURL)
    }

    /// Lightweight check used before unlocking to confirm a file has a valid
    /// `age-encryption.org/v1` (`mlkem768x25519` or `X25519`) header without reading the whole file.
    public static func inspectEncryptedHeader(at url: URL) throws -> Bool {
        let fh = try FileHandle(forReadingFrom: url)
        defer { try? fh.close() }
        let head = try readHeaderData(from: fh)
        let parsed = try parseHeader(from: head)
        return parsed.stanzas.contains(where: { $0.type == "mlkem768x25519" || $0.type == "X25519" })
    }

    /// Inspects an `.age` file's header and size without reading the payload.
    public static func inspectEncryptedFile(at url: URL) throws -> (fileSize: UInt64, recipientCount: Int) {
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        let fileSize = (attrs[.size] as? NSNumber)?.uint64Value ?? 0
        guard fileSize >= 64 else { throw AgeError.truncatedPayload }
        let fh = try FileHandle(forReadingFrom: url)
        defer { try? fh.close() }
        let head = try readHeaderData(from: fh)
        let parsed = try parseHeader(from: head)
        let validCount = parsed.stanzas.filter { $0.type == "mlkem768x25519" || $0.type == "X25519" }.count
        guard validCount > 0 else {
            throw AgeError.invalidHeader("No supported Baton Keys recipient in the age header.")
        }
        return (fileSize, validCount)
    }
}
