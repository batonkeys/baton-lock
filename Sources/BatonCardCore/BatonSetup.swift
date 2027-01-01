import Foundation

public enum SetupMode: String, Codable, Sendable {
    case create
    case update
}

/// Non-secret vault setup/update manifest exported from batonkeys.com (`.batonsetup`)
/// or opened via `batonlock://setup?data=...` / `batonlock://update?data=...`.
/// Contains ZERO secrets or private keys (only public metadata and, for updates,
/// the non-secret `age1...` X25519 public key).
public struct BatonSetupManifest: Codable, Sendable, Equatable {
    public let version: Int
    public let mode: SetupMode
    public let setId: String
    public let createdDate: String
    public let ownerName: String
    public let backupContactName: String?
    public let publicKey: String?
    public let holders: [KeyHolder]
    public let latestAppVersion: String?

    enum CodingKeys: String, CodingKey {
        case version, mode, setId, createdDate, ownerName, backupContactName, publicKey, holders, latestAppVersion
    }

    public init(
        version: Int = 2,
        mode: SetupMode = .create,
        setId: String,
        createdDate: String,
        ownerName: String,
        backupContactName: String? = nil,
        publicKey: String? = nil,
        holders: [KeyHolder],
        latestAppVersion: String? = nil
    ) {
        self.version = version
        self.mode = mode
        self.setId = setId
        self.createdDate = createdDate
        self.ownerName = ownerName
        self.backupContactName = backupContactName
        self.publicKey = publicKey
        self.holders = holders
        self.latestAppVersion = latestAppVersion
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decode(Int.self, forKey: .version)
        if version >= 2 {
            mode = try c.decode(SetupMode.self, forKey: .mode)
        } else {
            mode = try c.decodeIfPresent(SetupMode.self, forKey: .mode) ?? .create
        }
        setId = try c.decode(String.self, forKey: .setId)
        createdDate = try c.decode(String.self, forKey: .createdDate)
        ownerName = try c.decode(String.self, forKey: .ownerName)
        backupContactName = try c.decodeIfPresent(String.self, forKey: .backupContactName)
        publicKey = try c.decodeIfPresent(String.self, forKey: .publicKey)
        holders = try c.decodeIfPresent([KeyHolder].self, forKey: .holders) ?? []
        latestAppVersion = try c.decodeIfPresent(String.self, forKey: .latestAppVersion)
    }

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
            throw CardError.badFormat("Only local setup files can be opened offline.")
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
            throw CardError.badFormat("Invalid Baton Lock setup link.")
        }
        guard let jsonData = decodeBase64URL(raw) else {
            throw CardError.badFormat("Could not decode Baton Lock setup link.")
        }
        let manifest = try decodeValidated(jsonData)
        if host == "update" && manifest.mode != .update {
            throw CardError.badFormat("Update link did not specify update mode.")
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
            throw CardError.badFormat("Could not build setup link.")
        }
        return url
    }

    private struct VersionProbe: Decodable {
        let version: Int
    }

    private static func decodeValidated(_ data: Data) throws -> BatonSetupManifest {
        guard data.count <= 16_384 else {
            throw CardError.badFormat("This Baton setup file is larger than expected. Return to batonkeys.com and download a fresh setup file.")
        }
        // Check the schema version before full decoding so a future version
        // with different fields still shows a clear "Update Baton Lock" prompt
        // instead of a generic JSON decoding error.
        if let probe = try? JSONDecoder().decode(VersionProbe.self, from: data),
           probe.version != 2 && probe.version != 1 {
            throw CardError.badVersion(
                "This setup uses a newer Baton Keys format (v\(probe.version)) than this version of Baton Lock supports. Download the latest Baton Lock, install it, and click Send setup to Baton Lock again."
            )
        }
        let manifest: BatonSetupManifest
        do {
            manifest = try JSONDecoder().decode(BatonSetupManifest.self, from: data)
        } catch {
            throw CardError.badFormat("This Baton setup file couldn’t be read. Return to batonkeys.com and click Send setup to Baton Lock again, or download a fresh .batonsetup file.")
        }
        guard manifest.version == 2 || manifest.version == 1 else {
            throw CardError.badVersion(
                "This setup uses a newer Baton Keys format (v\(manifest.version)) than this version of Baton Lock supports. Download the latest Baton Lock, install it, and click Send setup to Baton Lock again."
            )
        }
        let base32Chars = Set("0123456789ABCDEFGHJKMNPQRSTVWXYZ")
        guard manifest.setId.count == 8, manifest.setId.allSatisfy({ base32Chars.contains($0) }) else {
            throw CardError.badFormat("This setup file has an invalid vault ID. Return to batonkeys.com and start a fresh vault setup.")
        }
        guard Self.isValidISODate(manifest.createdDate) else {
            throw CardError.badFormat("This setup file has an invalid date format. Return to batonkeys.com and start a fresh vault setup.")
        }
        let holderIds = manifest.holders.map(\.id)
        guard Set(holderIds).count == holderIds.count else {
            throw CardError.badFormat("This setup file lists a duplicate trustee. Return to batonkeys.com, check People, and create a fresh setup.")
        }
        if manifest.mode == .update {
            guard let pk = manifest.publicKey, AgeCrypto.isValidPublicKey(pk) else {
                throw CardError.badFormat("This vault update link is missing a valid public key. Return to batonkeys.com and click Update vault files again.")
            }
        } else {
            _ = try BatonWeighting.computeWeights(family: manifest.familyCount, friends: manifest.friendCount)
        }
        return manifest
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
