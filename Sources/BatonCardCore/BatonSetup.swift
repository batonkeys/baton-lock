import Foundation

public enum SetupMode: String, Codable, Sendable {
    case create
    case update
    case receipt
}

public enum VaultKind: String, Codable, Sendable {
    case inheritance
    case personal
}

public enum PersonalUpdateKind: String, Codable, Sendable {
    case edit
    case replace
}

public enum SealingEvidenceOrigin: String, Codable, Sendable {
    case sealed
    case fullDecryptVerified = "full_decrypt_verified"
}

public struct SealingEvidence: Codable, Sendable, Equatable {
    public let setId: String
    public let publicKey: String
    public let ciphertextSize: UInt64
    public let ciphertextSha256: String
    public let evidenceOrigin: SealingEvidenceOrigin
    public let handoffId: String?
    public let vaultUid: String?

    public init(
        setId: String,
        publicKey: String,
        ciphertextSize: UInt64,
        ciphertextSha256: String,
        evidenceOrigin: SealingEvidenceOrigin,
        handoffId: String? = nil,
        vaultUid: String? = nil
    ) {
        self.setId = setId
        self.publicKey = publicKey
        self.ciphertextSize = ciphertextSize
        self.ciphertextSha256 = ciphertextSha256
        self.evidenceOrigin = evidenceOrigin
        self.handoffId = handoffId
        self.vaultUid = vaultUid
    }
}

/// Non-secret vault setup/update/receipt manifest exported from batonkeys.com or Baton Lock
/// (`.batonsetup`) or opened via `batonlock://setup?data=...` / `batonlock://update?data=...`.
/// Contains ZERO secrets or private keys (only public metadata and, for updates/receipts,
/// the non-secret `age1pq1...` / `age1...` public key).
public struct BatonSetupManifest: Codable, Sendable, Equatable {
    public let version: Int
    public let vaultKind: VaultKind
    public let mode: SetupMode
    public let setId: String
    public let createdDate: String
    public let ownerName: String
    public let backupContactName: String?
    public let publicKey: String?
    public let holders: [KeyHolder]
    public let latestAppVersion: String?

    // Personal Vault (v3) fields
    public let vaultName: String?
    public let threshold: Int?
    public let totalKeys: Int?
    public let keyLabels: [String]?
    public let hosted: Bool?
    public let accountId: String?
    public let vaultUid: String?
    public let handoffId: String?
    public let updateKind: PersonalUpdateKind?
    public let sealingEvidence: SealingEvidence?

    enum CodingKeys: String, CodingKey {
        case version, vaultKind, mode, setId, createdDate, ownerName, backupContactName, publicKey, holders, latestAppVersion
        case vaultName, threshold, totalKeys, keyLabels, hosted, accountId, vaultUid, handoffId, updateKind, sealingEvidence
    }

    public init(
        version: Int = 2,
        vaultKind: VaultKind = .inheritance,
        mode: SetupMode = .create,
        setId: String,
        createdDate: String,
        ownerName: String,
        backupContactName: String? = nil,
        publicKey: String? = nil,
        holders: [KeyHolder],
        latestAppVersion: String? = nil,
        vaultName: String? = nil,
        threshold: Int? = nil,
        totalKeys: Int? = nil,
        keyLabels: [String]? = nil,
        hosted: Bool? = nil,
        accountId: String? = nil,
        vaultUid: String? = nil,
        handoffId: String? = nil,
        updateKind: PersonalUpdateKind? = nil,
        sealingEvidence: SealingEvidence? = nil
    ) {
        self.version = version
        self.vaultKind = vaultKind
        self.mode = mode
        self.setId = setId
        self.createdDate = createdDate
        self.ownerName = ownerName
        self.backupContactName = backupContactName
        self.publicKey = publicKey
        self.holders = holders
        self.latestAppVersion = latestAppVersion
        self.vaultName = vaultName
        self.threshold = threshold
        self.totalKeys = totalKeys
        self.keyLabels = keyLabels
        self.hosted = hosted
        self.accountId = accountId
        self.vaultUid = vaultUid
        self.handoffId = handoffId
        self.updateKind = updateKind
        self.sealingEvidence = sealingEvidence
    }

    /// Convenience factory for a v3 Personal Vault manifest (`create`, `update`, or `receipt`).
    public static func personal(
        mode: SetupMode,
        setId: String,
        createdDate: String,
        vaultName: String,
        threshold: Int,
        totalKeys: Int,
        keyLabels: [String]? = nil,
        hosted: Bool = false,
        accountId: String? = nil,
        vaultUid: String? = nil,
        handoffId: String? = nil,
        updateKind: PersonalUpdateKind? = nil,
        publicKey: String? = nil,
        sealingEvidence: SealingEvidence? = nil,
        latestAppVersion: String? = nil
    ) -> BatonSetupManifest {
        BatonSetupManifest(
            version: 3,
            vaultKind: .personal,
            mode: mode,
            setId: setId,
            createdDate: createdDate,
            ownerName: "",
            backupContactName: nil,
            publicKey: publicKey,
            holders: [],
            latestAppVersion: latestAppVersion,
            vaultName: vaultName,
            threshold: threshold,
            totalKeys: totalKeys,
            keyLabels: keyLabels,
            hosted: hosted,
            accountId: accountId,
            vaultUid: vaultUid,
            handoffId: handoffId,
            updateKind: updateKind,
            sealingEvidence: sealingEvidence
        )
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decode(Int.self, forKey: .version)
        if version >= 3 {
            vaultKind = try c.decode(VaultKind.self, forKey: .vaultKind)
            mode = try c.decode(SetupMode.self, forKey: .mode)
        } else if version == 2 {
            vaultKind = .inheritance
            mode = try c.decode(SetupMode.self, forKey: .mode)
        } else {
            vaultKind = .inheritance
            mode = try c.decodeIfPresent(SetupMode.self, forKey: .mode) ?? .create
        }
        setId = try c.decode(String.self, forKey: .setId)
        createdDate = try c.decode(String.self, forKey: .createdDate)
        ownerName = try c.decodeIfPresent(String.self, forKey: .ownerName) ?? ""
        backupContactName = try c.decodeIfPresent(String.self, forKey: .backupContactName)
        publicKey = try c.decodeIfPresent(String.self, forKey: .publicKey)
        holders = try c.decodeIfPresent([KeyHolder].self, forKey: .holders) ?? []
        latestAppVersion = try c.decodeIfPresent(String.self, forKey: .latestAppVersion)
        vaultName = try c.decodeIfPresent(String.self, forKey: .vaultName)
        threshold = try c.decodeIfPresent(Int.self, forKey: .threshold)
        totalKeys = try c.decodeIfPresent(Int.self, forKey: .totalKeys)
        keyLabels = try c.decodeIfPresent([String].self, forKey: .keyLabels)
        hosted = try c.decodeIfPresent(Bool.self, forKey: .hosted)
        accountId = try c.decodeIfPresent(String.self, forKey: .accountId)
        vaultUid = try c.decodeIfPresent(String.self, forKey: .vaultUid)
        handoffId = try c.decodeIfPresent(String.self, forKey: .handoffId)
        updateKind = try c.decodeIfPresent(PersonalUpdateKind.self, forKey: .updateKind)
        sealingEvidence = try c.decodeIfPresent(SealingEvidence.self, forKey: .sealingEvidence)
    }

    public var isPersonal: Bool { vaultKind == .personal }

    public var familyCount: Int { holders.filter { $0.circle == .family }.count }
    public var friendCount: Int { holders.filter { $0.circle == .friend }.count }

    public func availableUpdateVersion(currentAppVersion: String) -> String? {
        guard let raw = latestAppVersion else { return nil }
        let normalized = Self.normalizeVersion(raw)
        guard !normalized.isEmpty, Self.isNewerVersion(normalized, than: currentAppVersion) else {
            return nil
        }
        return normalized
    }

    public static func isNewerVersion(_ candidate: String, than current: String) -> Bool {
        guard let a = parseVersion(candidate), let b = parseVersion(current) else {
            return false
        }
        let count = max(a.count, b.count)
        for i in 0..<count {
            let av = i < a.count ? a[i] : 0
            let bv = i < b.count ? b[i] : 0
            if av != bv { return av > bv }
        }
        return false
    }

    private static func normalizeVersion(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("v") || trimmed.hasPrefix("V") {
            return String(trimmed.dropFirst())
        }
        return trimmed
    }

    private static func parseVersion(_ raw: String) -> [Int]? {
        let norm = normalizeVersion(raw)
        guard !norm.isEmpty else { return nil }
        let parts = norm.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count >= 2 && parts.count <= 4 else { return nil }
        var nums: [Int] = []
        nums.reserveCapacity(parts.count)
        for part in parts {
            guard !part.isEmpty, part.allSatisfy(\.isASCII), part.allSatisfy(\.isNumber),
                  let n = Int(part), n >= 0 else {
                return nil
            }
            nums.append(n)
        }
        return nums
    }

    public static func load(from url: URL) throws -> BatonSetupManifest {
        guard url.isFileURL else {
            throw CardError.badFormat("Baton Lock can only open setup files that are saved on this device.")
        }
        let data = try Data(contentsOf: url)
        return try decodeValidated(data)
    }

    /// Parses a `batonlock://setup?data=...` or `batonlock://update?data=...` deep link.
    public static func load(fromSetupURL url: URL) throws -> BatonSetupManifest {
        let host = url.host?.lowercased()
        guard url.scheme?.lowercased() == "batonlock",
              host == "setup" || host == "update",
              let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let raw = comps.queryItems?.first(where: { $0.name == "data" })?.value,
              !raw.isEmpty,
              raw.utf8.count <= 24_000 else {
            throw CardError.badFormat("This setup link doesn’t work. Go back to batonkeys.com and click Send setup to Baton Lock again.")
        }
        guard let jsonData = decodeBase64URL(raw) else {
            throw CardError.badFormat("This setup link isn’t complete. Go back to batonkeys.com and click Send setup to Baton Lock again.")
        }
        let manifest = try decodeValidated(jsonData)
        if host == "update" && manifest.mode != .update {
            throw CardError.badFormat("This update link isn’t complete. Go back to batonkeys.com and choose Update vault files again.")
        }
        return manifest
    }

    public static func parseUploadedSetId(from url: URL) -> String? {
        guard url.scheme?.lowercased() == "batonlock",
              url.host?.lowercased() == "uploaded",
              let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let raw = comps.queryItems?.first(where: { $0.name == "setId" })?.value else {
            return nil
        }
        let norm = BatonCardPayload.normalize(raw)
        let base32Chars = Set("0123456789ABCDEFGHJKMNPQRSTVWXYZ")
        guard norm.count == 8, norm.allSatisfy({ base32Chars.contains($0) }) else {
            return nil
        }
        return norm
    }

    public static func parsePersonalUploadedCallback(from url: URL) -> (setId: String, handoffId: String)? {
        guard url.scheme?.lowercased() == "batonlock",
              url.host?.lowercased() == "personal-uploaded",
              let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let rawSet = comps.queryItems?.first(where: { $0.name == "setId" })?.value,
              let rawHandoff = comps.queryItems?.first(where: { $0.name == "handoffId" })?.value,
              !rawHandoff.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        let norm = BatonCardPayload.normalize(rawSet)
        let base32Chars = Set("0123456789ABCDEFGHJKMNPQRSTVWXYZ")
        guard norm.count == 8, norm.allSatisfy({ base32Chars.contains($0) }) else {
            return nil
        }
        return (norm, rawHandoff.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    public func toSetupURL() throws -> URL {
        let data = try JSONEncoder().encode(self)
        let b64 = data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        var comps = URLComponents()
        comps.scheme = "batonlock"
        comps.host = mode == .update ? "update" : "setup"
        comps.queryItems = [URLQueryItem(name: "data", value: b64)]
        guard let url = comps.url else {
            throw CardError.badFormat("Baton Lock couldn’t make the setup link.")
        }
        return url
    }

    private struct VersionProbe: Decodable {
        let version: Int
    }

    private static func decodeValidated(_ data: Data) throws -> BatonSetupManifest {
        guard data.count <= 16_384 else {
            throw CardError.badFormat("This doesn’t look like a setup file: it’s too large. Go back to batonkeys.com and download it again.")
        }
        // Check the schema version before full decoding so a future version
        // with different fields still shows a clear "Update Baton Lock" prompt
        // instead of a generic JSON decoding error.
        if let probe = try? JSONDecoder().decode(VersionProbe.self, from: data),
           !(1...3).contains(probe.version) {
            throw CardError.badVersion(
                "This setup needs a newer version of Baton Lock (setup v\(probe.version)). Download the latest Baton Lock, install it, and click Send setup to Baton Lock again."
            )
        }
        let manifest: BatonSetupManifest
        do {
            manifest = try JSONDecoder().decode(BatonSetupManifest.self, from: data)
        } catch {
            throw CardError.badFormat("Baton Lock couldn’t read this setup file. Go back to batonkeys.com and click Send setup to Baton Lock again, or download the setup file again.")
        }
        guard (1...3).contains(manifest.version) else {
            throw CardError.badVersion(
                "This setup needs a newer version of Baton Lock (setup v\(manifest.version)). Download the latest Baton Lock, install it, and click Send setup to Baton Lock again."
            )
        }
        let base32Chars = Set("0123456789ABCDEFGHJKMNPQRSTVWXYZ")
        guard manifest.setId.count == 8, manifest.setId.allSatisfy({ base32Chars.contains($0) }) else {
            throw CardError.badFormat("This setup file isn’t complete (vault ID). Go back to batonkeys.com and start again.")
        }
        guard Self.isValidISODate(manifest.createdDate) else {
            throw CardError.badFormat("This setup file isn’t complete (date). Go back to batonkeys.com and start again.")
        }

        if manifest.vaultKind == .personal {
            guard manifest.version == 3 else {
                throw CardError.badFormat("This Personal Vault setup file isn’t complete (version). Get a new copy and try again.")
            }
            try Self.validatePersonalManifest(manifest)
            return manifest
        }

        // Inheritance Vault (v1 / v2)
        guard manifest.mode == .create || manifest.mode == .update else {
            throw CardError.badFormat("This setup file isn’t complete (type). Go back to batonkeys.com and start again.")
        }
        guard !manifest.ownerName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || manifest.mode == .update else {
            throw CardError.badFormat("This setup file isn’t complete (your name). Go back to batonkeys.com, check your name in Account, and start again.")
        }
        let holderIds = manifest.holders.map(\.id)
        guard Set(holderIds).count == holderIds.count else {
            throw CardError.badFormat("This setup file lists the same trustee twice. Go back to batonkeys.com, check People, and start again.")
        }
        if manifest.mode == .update {
            guard let pk = manifest.publicKey, AgeCrypto.isValidPublicKey(pk) else {
                throw CardError.badFormat("This update link isn’t complete. Go back to batonkeys.com and choose Update vault files again.")
            }
        } else {
            _ = try BatonWeighting.computeWeights(family: manifest.familyCount, friends: manifest.friendCount)
        }
        return manifest
    }

    private static func validatePersonalManifest(_ m: BatonSetupManifest) throws {
        guard let name = m.vaultName?.trimmingCharacters(in: .whitespacesAndNewlines),
              !name.isEmpty, name.count <= 60 else {
            throw CardError.badFormat("This Personal Vault setup file isn’t complete (vault name). Get a new copy and try again.")
        }
        guard let t = m.threshold, let total = m.totalKeys,
              t >= 2, total >= t, total <= BatonKeyGenerator.maxPersonalKeys else {
            throw CardError.badFormat("This Personal Vault setup file isn’t complete (number of keys). Get a new copy and try again.")
        }
        if let labels = m.keyLabels, labels.count > total {
            throw CardError.badFormat("This Personal Vault setup file isn’t complete (key labels). Get a new copy and try again.")
        }
        guard let hosted = m.hosted else {
            throw CardError.badFormat("This Personal Vault setup file isn’t complete (storage). Get a new copy and try again.")
        }
        let hasHostedIds = (m.accountId?.isEmpty == false) && (m.vaultUid?.isEmpty == false) && (m.handoffId?.isEmpty == false)
        let anyHostedId = (m.accountId != nil) || (m.vaultUid != nil) || (m.handoffId != nil)

        switch m.mode {
        case .create:
            guard hosted else {
                throw CardError.badFormat("This Personal Vault setup file isn’t complete (storage). Get a new copy and try again.")
            }
            guard hasHostedIds else {
                throw CardError.badFormat("This Personal Vault setup file isn’t complete (account). Get a new copy and try again.")
            }
            guard m.publicKey == nil, m.updateKind == nil, m.sealingEvidence == nil else {
                throw CardError.badFormat("This Personal Vault setup file isn’t complete (type). Get a new copy and try again.")
            }
        case .update:
            guard m.updateKind != nil else {
                throw CardError.badFormat("This Personal Vault setup file isn’t complete (update type). Get a new copy and try again.")
            }
            guard let pk = m.publicKey, AgeCrypto.isValidPublicKey(pk) else {
                throw CardError.badFormat("This Personal Vault setup file isn’t complete (public key). Get a new copy and try again.")
            }
            guard m.sealingEvidence == nil else {
                throw CardError.badFormat("This Personal Vault setup file isn’t complete (update type). Get a new copy and try again.")
            }
            if hosted {
                guard hasHostedIds else {
                    throw CardError.badFormat("This Personal Vault setup file isn’t complete (account). Get a new copy and try again.")
                }
            } else {
                guard !anyHostedId else {
                    throw CardError.badFormat("This Personal Vault setup file isn’t complete (account). Get a new copy and try again.")
                }
            }
        case .receipt:
            guard !hosted, !anyHostedId, m.updateKind == nil else {
                throw CardError.badFormat("This Personal Vault setup file isn’t complete (receipt type). Get a new copy and try again.")
            }
            guard let pk = m.publicKey, AgeCrypto.isValidPublicKey(pk) else {
                throw CardError.badFormat("This Personal Vault setup file isn’t complete (public key). Get a new copy and try again.")
            }
            guard let ev = m.sealingEvidence,
                  ev.setId == m.setId,
                  ev.publicKey == pk,
                  ev.ciphertextSize > 0,
                  Self.isValidSha256Hex(ev.ciphertextSha256) else {
                throw CardError.badFormat("This Personal Vault setup file isn’t complete (receipt details). Get a new copy and try again.")
            }
        }
    }

    private static func isValidSha256Hex(_ hex: String) -> Bool {
        hex.count == 64 && hex.allSatisfy { ("0"..."9").contains($0) || ("a"..."f").contains($0) || ("A"..."F").contains($0) }
    }

    private static func isValidISODate(_ value: String) -> Bool {
        let bytes = Array(value.utf8)
        guard bytes.count == 10,
              bytes[4] == UInt8(ascii: "-"),
              bytes[7] == UInt8(ascii: "-") else { return false }
        for idx in [0, 1, 2, 3, 5, 6, 8, 9] {
            guard bytes[idx] >= UInt8(ascii: "0"), bytes[idx] <= UInt8(ascii: "9") else { return false }
        }
        guard let month = Int(value.dropFirst(5).prefix(2)), (1...12).contains(month),
              let day = Int(value.suffix(2)), (1...31).contains(day) else { return false }
        return true
    }

    private static func decodeBase64URL(_ input: String) -> Data? {
        var s = input
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let rem = s.count % 4
        if rem == 1 { return nil }
        if rem > 0 { s.append(String(repeating: "=", count: 4 - rem)) }
        return Data(base64Encoded: s)
    }
}
