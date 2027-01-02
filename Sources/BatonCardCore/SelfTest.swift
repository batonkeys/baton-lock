import Foundation

public enum HolderCircle: String, Codable, Sendable {
    case family
    case friend

    public var label: String {
        switch self {
        case .family: return "Inner circle"
        case .friend: return "Outer circle"
        }
    }
}

public struct KeyHolder: Codable, Sendable, Identifiable, Equatable {
    public let id: Int
    public let name: String
    public let circle: HolderCircle
    public let email: String?

    public init(id: Int, name: String, circle: HolderCircle, email: String? = nil) {
        self.id = id
        self.name = name
        self.circle = circle
        self.email = email
    }
}

public struct GeneratedHolderKey: Sendable {
    public let holder: KeyHolder
    public let shareCount: Int
    public let payload: String
    public let pdfFilename: String
}

public struct GeneratedKeySet: Sendable {
    public let setId: String
    public let createdDate: String
    public let threshold: Int
    public let verifier: String
    public let publicKey: String
    public let testedGroups: Int
    public let keys: [GeneratedHolderKey]
}

public enum QuorumPolicy: Sendable, Equatable {
    case circles(family: Int, friends: Int)
    case threshold(needed: Int, total: Int)
}

public struct PersonalKeySpec: Codable, Sendable, Identifiable, Equatable {
    public let index: Int // 1-based
    public let label: String

    public var id: Int { index }

    public init(index: Int, label: String = "") {
        self.index = index
        self.label = label
    }

    public var displayTitle: String {
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "Key \(index)" : trimmed
    }
}

public struct GeneratedPersonalKey: Sendable {
    public let spec: PersonalKeySpec
    public let shareCount: Int
    public let payload: String
    public let pdfFilename: String
}

public struct GeneratedPersonalKeySet: Sendable {
    public let setId: String
    public let createdDate: String
    public let vaultName: String
    public let threshold: Int
    public let totalKeys: Int
    public let verifier: String
    public let publicKeyFingerprint: String
    public let publicKey: String
    public let testedGroups: Int
    public let keys: [GeneratedPersonalKey]
}

public enum SelfTestError: Error, LocalizedError, Equatable {
    case failed(String)

    public var errorDescription: String? {
        switch self {
        case .failed(let msg): return "The new keys didn’t pass their test, so don’t use them. Start over. If it happens again, write to support@batonkeys.com. (\(msg))"
        }
    }
}

/// Splits a 32-byte X25519 private key across key holders according to Baton Keys'
/// weighting rule and proves that every minimal allowed group reconstructs the exact
/// keypair (deriving `publicKey`) while every maximal forbidden group fails.
public enum BatonKeyGenerator {
    public static let maxConcreteGroups = 50_000

    public static func generateKeySet(
        secretBytes: [UInt8],
        publicKey: String,
        setId: String,
        createdDate: String,
        holders: [KeyHolder]
    ) throws -> GeneratedKeySet {
        guard secretBytes.count == BatonCardPayload.secretByteLength else {
            throw SelfTestError.failed("Private key must be 32 bytes.")
        }
        let keyKind: AgeKeyKind = AgeCrypto.isValidX25519PublicKey(publicKey) ? .x25519 : .pq
        let cardVersion = keyKind == .x25519 ? BatonCardPayload.legacyVersion : BatonCardPayload.version
        guard let derivedPublicKey = try? AgeCrypto.publicKey(fromSecretBytes: secretBytes, kind: keyKind),
              derivedPublicKey == publicKey else {
            throw SelfTestError.failed("Private key does not match the vault public key.")
        }
        let familyCount = holders.filter { $0.circle == .family }.count
        let friendCount = holders.count - familyCount
        let weights = try BatonWeighting.computeWeights(family: familyCount, friends: friendCount)

        var secret = secretBytes
        defer { ShamirSecretSharing.zeroize(&secret) }

        var allShares = try ShamirSecretSharing.split(
            secret: secret,
            shares: weights.total,
            threshold: weights.threshold
        )
        defer {
            for i in allShares.indices { ShamirSecretSharing.zeroize(&allShares[i]) }
        }

        var sharesByHolder: [Int: [[UInt8]]] = [:]
        var cursor = 0
        for h in holders {
            let n = h.circle == .family ? weights.familyShares : weights.friendShares
            sharesByHolder[h.id] = Array(allShares[cursor..<(cursor + n)])
            cursor += n
        }

        let familyIds = holders.filter { $0.circle == .family }.map(\.id)
        let friendIds = holders.filter { $0.circle == .friend }.map(\.id)

        let allowedGroups = concreteGroups(
            patterns: BatonWeighting.minimalAllowedGroups(family: familyCount, friends: friendCount),
            familyIds: familyIds,
            friendIds: friendIds,
            limit: maxConcreteGroups
        )
        let forbiddenGroups = concreteGroups(
            patterns: BatonWeighting.maximalForbiddenGroups(family: familyCount, friends: friendCount),
            familyIds: familyIds,
            friendIds: friendIds,
            limit: maxConcreteGroups
        )
        guard !allowedGroups.isEmpty && !forbiddenGroups.isEmpty else {
            throw SelfTestError.failed("No quorum groups to verify.")
        }

        // Verify every minimal allowed group recovers the exact 32-byte private key.
        for group in allowedGroups {
            let groupShares = group.flatMap { sharesByHolder[$0] ?? [] }
            guard groupShares.count >= weights.threshold else {
                throw SelfTestError.failed("An allowed group had fewer shares than the threshold.")
            }
            var recovered = try ShamirSecretSharing.combine(shares: groupShares)
            let ok = constantTimeEqual(recovered, secret)
            ShamirSecretSharing.zeroize(&recovered)
            guard ok else {
                throw SelfTestError.failed("An allowed group failed to recover the vault private key.")
            }
        }

        // Verify every maximal forbidden group cannot recover the secret.
        for group in forbiddenGroups {
            let groupShares = group.flatMap { sharesByHolder[$0] ?? [] }
            guard groupShares.count < weights.threshold else {
                throw SelfTestError.failed("A forbidden group met the threshold.")
            }
            if groupShares.count < 2 { continue }
            if var recovered = try? ShamirSecretSharing.combine(shares: groupShares) {
                let matched = constantTimeEqual(recovered, secret)
                ShamirSecretSharing.zeroize(&recovered)
                if matched {
                    throw SelfTestError.failed("A forbidden group recovered the vault private key.")
                }
            }
        }

        // Encode every holder's DMS4 (or legacy DMS3) card payload and round-trip verify.
        let verifier = BatonCardPayload.cardVerifier(setId: setId, publicKey: publicKey)
        var payloadsByHolder: [Int: String] = [:]
        let pdfNames = KeyCardPDF.filenames(createdDate: createdDate, setId: setId, holders: holders)
        var generatedKeys: [GeneratedHolderKey] = []

        for h in holders {
            let shares = sharesByHolder[h.id] ?? []
            let payload = try BatonCardPayload.encodeCard(
                setId: setId,
                threshold: weights.threshold,
                shares: shares,
                verifier: verifier,
                version: cardVersion
            )
            let decoded = try BatonCardPayload.decodeCard(payload)
            guard decoded.setId == setId,
                  decoded.threshold == weights.threshold,
                  decoded.shares == shares else {
                throw SelfTestError.failed("Encoded key for \(h.name) did not round-trip cleanly.")
            }
            payloadsByHolder[h.id] = payload
            generatedKeys.append(GeneratedHolderKey(
                holder: h,
                shareCount: shares.count,
                payload: payload,
                pdfFilename: pdfNames[h.id] ?? KeyCardPDF.filename(createdDate: createdDate, setId: setId, holderName: h.name)
            ))
        }

        // Combine the first allowed group from encoded card text end-to-end.
        let sampleTexts = allowedGroups[0].compactMap { payloadsByHolder[$0] }
        let combined = try BatonCardPayload.combineCards(sampleTexts)
        guard combined.publicKey == publicKey,
              var recBytes = combined.secretBytes else {
            throw SelfTestError.failed("Encoded card texts failed end-to-end combine verification.")
        }
        let matches = constantTimeEqual(recBytes, secret)
        ShamirSecretSharing.zeroize(&recBytes)
        guard matches else {
            throw SelfTestError.failed("Reconstructed private key did not match original.")
        }

        return GeneratedKeySet(
            setId: setId,
            createdDate: createdDate,
            threshold: weights.threshold,
            verifier: verifier,
            publicKey: publicKey,
            testedGroups: allowedGroups.count + forbiddenGroups.count,
            keys: generatedKeys
        )
    }

    public static let maxPersonalKeys = 12

    /// Splits a 32-byte post-quantum (or legacy X25519) secret seed into plain n-of-m
    /// DMS4 Personal Vault keys (1 share per card, 2 <= n <= m <= 12) and exhaustively
    /// verifies every minimal allowed group C(m, n) and maximal forbidden group C(m, n-1).
    public static func generatePersonalKeySet(
        secretBytes: [UInt8],
        publicKey: String,
        setId: String,
        createdDate: String,
        vaultName: String,
        threshold: Int,
        keys: [PersonalKeySpec]
    ) throws -> GeneratedPersonalKeySet {
        guard secretBytes.count == BatonCardPayload.secretByteLength else {
            throw SelfTestError.failed("Private key must be 32 bytes.")
        }
        let total = keys.count
        guard threshold >= 2, total >= threshold, total <= maxPersonalKeys else {
            throw SelfTestError.failed("Personal Vault keys require 2 <= threshold <= total <= \(maxPersonalKeys).")
        }
        let keyKind: AgeKeyKind = AgeCrypto.isValidX25519PublicKey(publicKey) ? .x25519 : .pq
        let cardVersion = keyKind == .x25519 ? BatonCardPayload.legacyVersion : BatonCardPayload.version
        guard let derivedPublicKey = try? AgeCrypto.publicKey(fromSecretBytes: secretBytes, kind: keyKind),
              derivedPublicKey == publicKey else {
            throw SelfTestError.failed("Private key does not match the vault public key.")
        }

        var secret = secretBytes
        defer { ShamirSecretSharing.zeroize(&secret) }

        var allShares = try ShamirSecretSharing.split(
            secret: secret,
            shares: total,
            threshold: threshold
        )
        defer {
            for i in allShares.indices { ShamirSecretSharing.zeroize(&allShares[i]) }
        }

        let indices = Array(0..<total)
        let allowedGroups = combinations(indices, threshold)
        let forbiddenGroups = combinations(indices, threshold - 1)
        guard !allowedGroups.isEmpty && !forbiddenGroups.isEmpty else {
            throw SelfTestError.failed("No quorum groups to verify.")
        }

        // Verify every minimal allowed group C(m, n) recovers the exact 32-byte seed.
        for group in allowedGroups {
            let groupShares = group.map { allShares[$0] }
            var recovered = try ShamirSecretSharing.combine(shares: groupShares)
            let ok = constantTimeEqual(recovered, secret)
            ShamirSecretSharing.zeroize(&recovered)
            guard ok else {
                throw SelfTestError.failed("An allowed \(threshold)-of-\(total) group failed to recover the vault private key.")
            }
        }

        // Encode every DMS4 card payload and round-trip verify.
        let verifier = BatonCardPayload.cardVerifier(setId: setId, publicKey: publicKey)
        let fingerprint = BatonCardPayload.publicKeyFingerprint(setId: setId, publicKey: publicKey)
        var generated: [GeneratedPersonalKey] = []
        generated.reserveCapacity(total)
        var payloads: [String] = []
        payloads.reserveCapacity(total)

        for (i, spec) in keys.enumerated() {
            let share = allShares[i]
            let payload = try BatonCardPayload.encodeCard(
                setId: setId,
                threshold: threshold,
                shares: [share],
                verifier: verifier,
                version: cardVersion
            )
            let decoded = try BatonCardPayload.decodeCard(payload)
            guard decoded.setId == setId,
                  decoded.threshold == threshold,
                  decoded.shares == [share] else {
                throw SelfTestError.failed("Encoded key \(spec.index) did not round-trip cleanly.")
            }
            payloads.append(payload)
            generated.append(GeneratedPersonalKey(
                spec: spec,
                shareCount: 1,
                payload: payload,
                pdfFilename: KeyCardPDF.personalFilename(
                    createdDate: createdDate,
                    setId: setId,
                    keyIndex: spec.index,
                    label: spec.label
                )
            ))
        }

        // Verify every maximal forbidden group C(m, n - 1) cannot reconstruct the secret.
        for group in forbiddenGroups {
            if threshold == 2 {
                let res = try BatonCardPayload.combineCards([payloads[group[0]]])
                guard res.secretBytes == nil, res.have == 1, res.needed == 2 else {
                    throw SelfTestError.failed("A single key unexpectedly satisfied threshold 2.")
                }
            } else {
                let groupShares = group.map { allShares[$0] }
                if var recovered = try? ShamirSecretSharing.combine(shares: groupShares) {
                    let matched = constantTimeEqual(recovered, secret)
                    ShamirSecretSharing.zeroize(&recovered)
                    if matched {
                        throw SelfTestError.failed("A forbidden \(threshold - 1)-key group recovered the vault private key.")
                    }
                }
            }
        }

        // End-to-end combine check on encoded card texts for the first allowed group.
        let sampleTexts = allowedGroups[0].map { payloads[$0] }
        let combined = try BatonCardPayload.combineCards(sampleTexts)
        guard combined.publicKey == publicKey,
              var recBytes = combined.secretBytes else {
            throw SelfTestError.failed("Encoded Personal Vault key texts failed end-to-end combine verification.")
        }
        let matches = constantTimeEqual(recBytes, secret)
        ShamirSecretSharing.zeroize(&recBytes)
        guard matches else {
            throw SelfTestError.failed("Reconstructed private key did not match original.")
        }

        return GeneratedPersonalKeySet(
            setId: setId,
            createdDate: createdDate,
            vaultName: vaultName,
            threshold: threshold,
            totalKeys: total,
            verifier: verifier,
            publicKeyFingerprint: fingerprint,
            publicKey: publicKey,
            testedGroups: allowedGroups.count + forbiddenGroups.count,
            keys: generated
        )
    }

    /// Derives the authoritative public key directly from a quorum of existing DMS4/DMS3 cards
    /// (used for Personal Vault edits and quorum-verified replacements), rejecting any mismatch
    /// with a supplied `expectedPublicKey` if provided.
    public static func deriveVerifiedPublicKey(
        setId: String,
        expectedPublicKey: String? = nil,
        cardPayloads: [String]
    ) throws -> String {
        let combined = try BatonCardPayload.combineCards(cardPayloads)
        if var bytes = combined.secretBytes {
            ShamirSecretSharing.zeroize(&bytes)
        }
        guard combined.setId == setId else {
            throw CardError.mixedSets("These keys are from Set \(combined.setId). This vault needs keys from Set \(setId).")
        }
        guard let derivedPK = combined.publicKey else {
            throw CardError.combineFailed("You need \(combined.needed) keys for this vault. You added \(combined.have).")
        }
        if let expected = expectedPublicKey, expected != derivedPK {
            throw CardError.conflictingCards("Stopped: your keys wouldn’t open the updated vault for Set \(setId). Go back to batonkeys.com and start the update again. If it happens again, write to support@batonkeys.com.")
        }
        return derivedPK
    }

    private static func constantTimeEqual(_ a: [UInt8], _ b: [UInt8]) -> Bool {
        guard a.count == b.count else { return false }
        var diff: UInt8 = 0
        for i in 0..<a.count { diff |= a[i] ^ b[i] }
        return diff == 0
    }

    private static func choose(_ n: Int, _ k: Int) -> Int {
        if k < 0 || k > n { return 0 }
        var r = 1
        if k == 0 { return 1 }
        for i in 1...k {
            r = (r * (n - k + i)) / i
        }
        return r
    }

    private static func combinations<T>(_ items: [T], _ k: Int) -> [[T]] {
        if k == 0 { return [[]] }
        if k > items.count { return [] }
        var out: [[T]] = []
        var prefix: [T] = []
        func walk(_ start: Int) {
            if prefix.count == k {
                out.append(prefix)
                return
            }
            let need = k - prefix.count
            for i in start...(items.count - need) {
                prefix.append(items[i])
                walk(i + 1)
                prefix.removeLast()
            }
        }
        walk(0)
        return out
    }

    private static func rotate<T>(_ items: [T], start: Int, count: Int) -> [T] {
        guard count > 0, !items.isEmpty else { return [] }
        return (0..<count).map { items[(start + $0) % items.count] }
    }

    private static func concreteGroups(
        patterns: [CircleGroupCount],
        familyIds: [Int],
        friendIds: [Int],
        limit: Int
    ) -> [[Int]] {
        let total = patterns.reduce(0) { sum, p in
            sum + choose(familyIds.count, p.family) * choose(friendIds.count, p.friends)
        }
        var out: [[Int]] = []
        for p in patterns {
            if total <= limit {
                for fam in combinations(familyIds, p.family) {
                    for fr in combinations(friendIds, p.friends) {
                        out.append(fam + fr)
                    }
                }
            } else {
                var seen = Set<[Int]>()
                let rounds = max(familyIds.count, friendIds.count, 1)
                for i in 0..<rounds {
                    let fam = rotate(familyIds, start: i, count: p.family)
                    let fr = rotate(friendIds, start: i, count: p.friends)
                    let group = fam + fr
                    let key = group.sorted()
                    if seen.insert(key).inserted {
                        out.append(group)
                    }
                }
            }
        }
        return out
    }
}
