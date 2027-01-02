import CryptoKit
import Foundation

public enum CardError: Error, LocalizedError, Equatable {
    case badFormat(String)
    case badVersion(String)
    case badChecksum(String)
    case mixedSets(String)
    case conflictingCards(String)
    case combineFailed(String)

    public var errorDescription: String? {
        switch self {
        case .badFormat(let m), .badVersion(let m), .badChecksum(let m),
             .mixedSets(let m), .conflictingCards(let m), .combineFailed(let m):
            return m
        }
    }
}

public struct DecodedCard: Sendable, Equatable {
    public let version: String
    public let setId: String
    public let threshold: Int
    public let verifier: String
    public let shares: [[UInt8]]
}

public struct CombineResult: Sendable, Equatable {
    public let version: String
    public let setId: String
    public let needed: Int
    public let have: Int
    public let secretBytes: [UInt8]?
    public let secretKey: String?
    public let publicKey: String?

    public init(
        version: String = BatonCardPayload.version,
        setId: String,
        needed: Int,
        have: Int,
        secretBytes: [UInt8]? = nil,
        secretKey: String? = nil,
        publicKey: String? = nil
    ) {
        self.version = version
        self.setId = setId
        self.needed = needed
        self.have = have
        self.secretBytes = secretBytes
        self.secretKey = secretKey
        self.publicKey = publicKey
    }
}

/// DMS4 (post-quantum hybrid `mlkem768x25519`) and legacy DMS3 (`X25519`) key
/// payload codec and combiner matching batonkey/cards/lib/payload.js byte-for-byte.
/// Format: DMS4/<SETID>/<T>/<V>/<SHARE>.<SHARE>.../<CHECK> (legacy: DMS3/...)
/// Each share is 33 bytes: 32-byte secret key share + 1-byte x-coordinate.
public enum BatonCardPayload {
    public static let version = "DMS4"
    public static let legacyVersion = "DMS3"
    public static let supportedVersions: [String] = [version, legacyVersion]
    public static let checkLength = 6
    public static let verifierLength = 10
    public static let fingerprintLength = 26 // 128 bits in Crockford Base32 (ceil(128 / 5) = 26)
    public static let fingerprintPrefix = "DMS4FP"
    public static let secretByteLength = 32
    public static let shareByteLength = 33

    private static let base32Chars = Set("0123456789ABCDEFGHJKMNPQRSTVWXYZ")

    private static func isBase32(_ s: String, exactLength: Int? = nil) -> Bool {
        if let exact = exactLength, s.count != exact { return false }
        return !s.isEmpty && s.allSatisfy { base32Chars.contains($0) }
    }

    private static func sha256Base32(_ text: String, length: Int) -> String {
        var bytes = Array(text.utf8)
        defer { ShamirSecretSharing.zeroize(&bytes) }
        let digest = Array(SHA256.hash(data: bytes))
        let encoded = CrockfordBase32.encode(digest)
        return String(encoded.prefix(length))
    }

    private static func checksum(_ body: String) -> String {
        sha256Base32(body, length: checkLength)
    }

    /// Non-secret verifier binding a DMS4 (PQ) or legacy DMS3 (X25519) card set to its public key.
    /// Note: 10 Crockford chars = 50 bits; used as a fast set-mismatch sanity check only.
    public static func cardVerifier(setId: String, publicKey: String) -> String {
        let prefix = AgeCrypto.isValidPQPublicKey(publicKey) ? "DMS4-verifier" : "DMS3-verifier"
        return sha256Base32("\(prefix)|\(setId)|\(publicKey)", length: verifierLength)
    }

    /// 128-bit second-preimage-resistant public-key fingerprint for verifying Personal Vault
    /// update keys against printed Key PDFs without changing the DMS4 card wire format.
    /// First 16 bytes (128 bits) of SHA-256("DMS4-pk-fp|<setId>|<publicKey>"), encoded as
    /// 26 uppercase Crockford Base32 characters.
    public static func publicKeyFingerprint(setId: String, publicKey: String) -> String {
        let input = Array("DMS4-pk-fp|\(setId)|\(publicKey)".utf8)
        let digest = Array(SHA256.hash(data: input))
        let first16 = Array(digest.prefix(16))
        return CrockfordBase32.encode(first16) // 16 bytes -> 26 Crockford Base32 chars
    }

    /// Formats a 26-char Crockford Base32 fingerprint into readable 4-char groups.
    public static func formatFingerprint(_ fp: String) -> String {
        let clean = normalize(fp)
        var parts: [String] = []
        var idx = clean.startIndex
        while idx < clean.endIndex {
            let end = clean.index(idx, offsetBy: 4, limitedBy: clean.endIndex) ?? clean.endIndex
            parts.append(String(clean[idx..<end]))
            idx = end
        }
        return parts.joined(separator: "-")
    }

    /// Selectable-text update verification code printed on Personal Vault Key PDFs.
    public static func fingerprintCode(setId: String, publicKey: String) -> String {
        let fp = formatFingerprint(publicKeyFingerprint(setId: setId, publicKey: publicKey))
        return "\(fingerprintPrefix)/\(setId)/\(fp)"
    }

    /// Parses either `DMS4FP/<SETID>/<26-CHAR-FP>` or a raw 26-char Crockford Base32 fingerprint.
    public static func parseFingerprintCode(_ raw: String) -> (setId: String?, fingerprint: String)? {
        let norm = normalize(raw)
        if norm.contains("/") {
            let parts = norm.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
            guard parts.count == 3,
                  parts[0] == fingerprintPrefix,
                  isBase32(parts[1], exactLength: 8),
                  isBase32(parts[2], exactLength: fingerprintLength) else {
                return nil
            }
            return (setId: parts[1], fingerprint: parts[2])
        }
        guard isBase32(norm, exactLength: fingerprintLength) else { return nil }
        return (setId: nil, fingerprint: norm)
    }

    /// Verifies that `publicKey` matches an independently supplied 128-bit fingerprint code
    /// (from a printed Personal Vault Key PDF) for `setId`.
    public static func verifyPublicKeyFingerprint(
        setId: String,
        publicKey: String,
        fingerprintInput: String
    ) -> Bool {
        guard isBase32(setId, exactLength: 8),
              AgeCrypto.isValidPublicKey(publicKey),
              let parsed = parseFingerprintCode(fingerprintInput) else {
            return false
        }
        if let codeSetId = parsed.setId, codeSetId != setId {
            return false
        }
        let expected = publicKeyFingerprint(setId: setId, publicKey: publicKey)
        return constantTimeEqual(parsed.fingerprint, expected)
    }

    private static func constantTimeEqual(_ a: String, _ b: String) -> Bool {
        let ab = Array(a.utf8)
        let bb = Array(b.utf8)
        guard ab.count == bb.count else { return false }
        var diff: UInt8 = 0
        for i in 0..<ab.count { diff |= ab[i] ^ bb[i] }
        return diff == 0
    }

    public static func normalize(_ text: String) -> String {
        var out = ""
        out.reserveCapacity(text.count)
        for ch in text.uppercased() {
            if ch.isWhitespace || ch == "-" { continue }
            switch ch {
            case "O": out.append("0")
            case "I", "L": out.append("1")
            default: out.append(ch)
            }
        }
        return out
    }

    /// Generates an 8-char Crockford Base32 set ID (40 bits of randomness).
    public static func randomSetId() -> String {
        var bytes = [UInt8](repeating: 0, count: 5)
        let st = SecRandomCopyBytes(kSecRandomDefault, 5, &bytes)
        precondition(st == errSecSuccess)
        return CrockfordBase32.encode(bytes) // 5 bytes = 40 bits = 8 Crockford chars
    }

    private static func shareProblem(_ shares: [[UInt8]]) -> String? {
        guard !shares.isEmpty else { return "no shares" }
        var xs = Set<UInt8>()
        for s in shares {
            if s.count != shareByteLength { return "share length must be \(shareByteLength) bytes" }
            let x = s[s.count - 1]
            if x == 0 { return "share has x-coordinate 0" }
            if !xs.insert(x).inserted { return "duplicate share x-coordinate" }
        }
        return nil
    }

    public static func encodeCard(
        setId: String,
        threshold: Int,
        shares: [[UInt8]],
        verifier: String,
        version: String = BatonCardPayload.version
    ) throws -> String {
        guard supportedVersions.contains(version) else {
            throw CardError.badVersion("Unsupported card version \(version).")
        }
        guard isBase32(setId, exactLength: 8) else {
            throw CardError.badFormat("setId must be 8 uppercase Crockford Base32 characters.")
        }
        guard threshold >= 2 && threshold <= 255 else {
            throw CardError.badFormat("threshold must be between 2 and 255.")
        }
        if let problem = shareProblem(shares) {
            throw CardError.badFormat("Invalid shares: \(problem).")
        }
        guard isBase32(verifier, exactLength: verifierLength) else {
            throw CardError.badFormat("verifier must be 10 uppercase Crockford Base32 characters.")
        }
        let sharePart = shares.map { CrockfordBase32.encode($0) }.joined(separator: ".")
        let body = "\(version)/\(setId)/\(threshold)/\(verifier)/\(sharePart)"
        return "\(body)/\(checksum(body))"
    }

    public static func encodeCard(
        setId: String,
        threshold: Int,
        shares: [[UInt8]],
        publicKey: String
    ) throws -> String {
        guard AgeCrypto.isValidPublicKey(publicKey) else {
            throw CardError.badFormat("publicKey must be a valid age1pq1... or age1... public key.")
        }
        let ver = AgeCrypto.isValidX25519PublicKey(publicKey) ? legacyVersion : version
        let v = cardVerifier(setId: setId, publicKey: publicKey)
        return try encodeCard(setId: setId, threshold: threshold, shares: shares, verifier: v, version: ver)
    }

    public static func decodeCard(_ text: String) throws -> DecodedCard {
        let norm = normalize(text)
        let parts = norm.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard let first = parts.first, first.hasPrefix("DMS") else {
            throw CardError.badFormat("This doesn’t look like a key. A key starts with DMS4 or DMS3.")
        }
        if first == "DMS1" || first == "DMS2" {
            throw CardError.badVersion("This key is too old to use (\(first)). Keys that work start with DMS4 or DMS3.")
        }
        if !supportedVersions.contains(first) {
            if supportedVersions.contains(where: { first.hasPrefix($0) }) {
                throw CardError.badFormat("Part of this key is missing, or there’s too much. Check that you copied all of it.")
            }
            throw CardError.badVersion("This version of Baton Lock doesn’t know this kind of key (\(first.prefix(12))). Download the latest Baton Lock and try again.")
        }
        let cardVersion = first
        guard parts.count == 6, parts[5].count == checkLength else {
            throw CardError.badFormat("Part of this key is missing, or there’s too much. Check that you copied all of it.")
        }
        guard let lastSlash = norm.lastIndex(of: "/") else {
            throw CardError.badFormat("Part of this key is missing, or there’s too much. Check that you copied all of it.")
        }
        let body = String(norm[..<lastSlash])
        guard checksum(body) == parts[5] else {
            throw CardError.badChecksum("This key has a typing mistake somewhere. Check it letter by letter.")
        }
        let setId = parts[1]
        let tStr = parts[2]
        let verifier = parts[3]
        let shareText = parts[4]

        guard isBase32(setId, exactLength: 8) else {
            throw CardError.badFormat("The set ID in this key isn’t right. Check what you typed.")
        }
        guard isBase32(verifier, exactLength: verifierLength) else {
            throw CardError.badFormat("Part of this key isn’t right. Check what you typed.")
        }
        guard !tStr.hasPrefix("0"), tStr.allSatisfy(\.isNumber),
              let threshold = Int(tStr), threshold >= 2 && threshold <= 255 else {
            throw CardError.badFormat("Part of this key isn’t right. Check what you typed.")
        }

        var shares: [[UInt8]] = []
        for piece in shareText.split(separator: ".", omittingEmptySubsequences: false).map(String.init) {
            guard isBase32(piece) else {
                throw CardError.badFormat("Part of this key isn’t right. Check what you typed.")
            }
            do {
                shares.append(try CrockfordBase32.decode(piece))
            } catch {
                throw CardError.badFormat("Part of this key isn’t right. Check what you typed.")
            }
        }
        if let problem = shareProblem(shares) {
            throw CardError.badFormat("Part of this key isn’t right (\(problem)). Check what you typed.")
        }
        return DecodedCard(version: cardVersion, setId: setId, threshold: threshold, verifier: verifier, shares: shares)
    }

    public static func combineCards(_ cardTexts: [String]) throws -> CombineResult {
        guard !cardTexts.isEmpty else {
            throw CardError.badFormat("Add a key first.")
        }
        let cards = try cardTexts.map { try decodeCard($0) }
        let cardVersion = cards[0].version
        let setId = cards[0].setId
        let threshold = cards[0].threshold
        let verifier = cards[0].verifier

        var byX: [UInt8: [UInt8]] = [:]
        var orderedUnique: [[UInt8]] = []

        for card in cards {
            if card.setId != setId {
                throw CardError.mixedSets("This key is from Set \(card.setId). The others are from Set \(setId). Only keys from the same set open a vault together.")
            }
            if card.version != cardVersion {
                throw CardError.conflictingCards("These keys for Set \(setId) don’t belong together (\(cardVersion) and \(card.version)). One of them may not be genuine.")
            }
            if card.threshold != threshold {
                throw CardError.conflictingCards("These keys for Set \(setId) don’t belong together. One of them may not be genuine.")
            }
            if card.verifier != verifier {
                throw CardError.conflictingCards("These keys for Set \(setId) don’t belong together. One of them may not be genuine.")
            }
            for share in card.shares {
                let x = share[share.count - 1]
                if let existing = byX[x] {
                    if existing != share {
                        throw CardError.conflictingCards("Two of these keys for Set \(setId) don’t match. One of them may not be genuine.")
                    }
                } else {
                    byX[x] = share
                    orderedUnique.append(share)
                }
            }
        }

        if shareProblem(orderedUnique) != nil {
            throw CardError.conflictingCards("These keys for Set \(setId) don’t belong together. One of them may not be genuine.")
        }

        if orderedUnique.count < threshold {
            return CombineResult(version: cardVersion, setId: setId, needed: threshold, have: orderedUnique.count)
        }

        let keyKind: AgeKeyKind = (cardVersion == legacyVersion) ? .x25519 : .pq
        let recovered = try ShamirSecretSharing.combine(shares: orderedUnique)
        guard recovered.count == secretByteLength,
              let publicKey = try? AgeCrypto.publicKey(fromSecretBytes: recovered, kind: keyKind),
              let secretKey = try? AgeCrypto.encodeSecretKey(recovered, kind: keyKind),
              constantTimeEqual(cardVerifier(setId: setId, publicKey: publicKey), verifier) else {
            var tmp = recovered
            ShamirSecretSharing.zeroize(&tmp)
            throw CardError.combineFailed("These keys don’t open the vault together. One of them may be damaged or not genuine.")
        }

        return CombineResult(
            version: cardVersion,
            setId: setId,
            needed: threshold,
            have: orderedUnique.count,
            secretBytes: recovered,
            secretKey: secretKey,
            publicKey: publicKey
        )
    }

    /// Groups a payload string into lines of 4-char space-separated blocks matching card-render.js.
    public static func groupPayload(_ payload: String, size: Int = 4, perLine: Int = 6) -> [String] {
        let chars = Array(payload)
        var groups: [String] = []
        var i = 0
        while i < chars.count {
            let end = min(i + size, chars.count)
            groups.append(String(chars[i..<end]))
            i = end
        }
        var lines: [String] = []
        var j = 0
        while j < groups.count {
            let end = min(j + perLine, groups.count)
            lines.append(groups[j..<end].joined(separator: " "))
            j = end
        }
        return lines
    }
}
