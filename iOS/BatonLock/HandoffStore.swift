import Foundation

/// Local on-device App Group container shared strictly between offline
/// Baton Lock (`com.batonkeys.BatonLock`) and online Baton Keys (`com.batonkeys.app`).
///
/// Security invariant: ONLY already-encrypted `.zip.age` ciphertext and public
/// non-secret metadata (`handoffId`, `setId`, `publicKey`, file size/name) ever enter
/// this container. Recovery keys, secret bytes, and unencrypted files never cross.
struct EncryptedVaultHandoff: Codable, Equatable {
    let handoffId: String
    let setId: String
    let publicKey: String
    let fileName: String
    let archiveFileName: String
    let fileSize: UInt64
    let createdAt: Date
}

struct UnlockVaultHandoff: Codable, Equatable {
    let handoffId: String
    let setId: String
    let fileName: String
    let archiveFileName: String
    let fileSize: UInt64
    let createdAt: Date
}

struct PersonalVaultHandoff: Codable, Equatable {
    let version: Int
    let vaultKind: String
    let mode: String
    let updateKind: String?
    let accountId: String?
    let vaultUid: String?
    let setId: String
    let handoffId: String
    let publicKey: String
    let fileName: String
    let archiveFileName: String
    let ciphertextSize: UInt64
    let ciphertextSha256: String
    let createdAt: Date
}

enum HandoffStoreError: LocalizedError {
    case appGroupUnavailable
    case invalidIdentifier

    var errorDescription: String? {
        switch self {
        case .appGroupUnavailable:
            return "Baton Lock can’t reach the Baton Keys app on this device. Save the locked vault to Files instead."
        case .invalidIdentifier:
            return "Baton Lock couldn’t recognize this vault. Please start again."
        }
    }
}

enum HandoffStore {
    static let appGroupId = "group.com.batonkeys.handoff"
    private static let folderName = "encrypted-handoff"
    private static let personalFolderName = "personal-handoff"
    private static let unlockFolderName = "unlock-handoff"

    static var isAppGroupAvailable: Bool {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupId) != nil
    }

    static func isValidSetId(_ setId: String) -> Bool {
        let allowed = Set("0123456789ABCDEFGHJKMNPQRSTVWXYZ")
        return setId.count == 8 && setId.allSatisfy { allowed.contains($0) }
    }

    static func isValidHandoffId(_ handoffId: String) -> Bool {
        UUID(uuidString: handoffId) != nil
    }

    private static func handoffDirectory() throws -> URL {
        guard let base = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupId) else {
            throw HandoffStoreError.appGroupUnavailable
        }
        let dir = base.appendingPathComponent(folderName, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var rv = URLResourceValues()
        rv.isExcludedFromBackup = true
        var mutable = dir
        try? mutable.setResourceValues(rv)
        return dir
    }

    static func metadataFileURL(for setId: String) throws -> URL {
        guard isValidSetId(setId) else { throw HandoffStoreError.invalidIdentifier }
        return try handoffDirectory().appendingPathComponent("vault-\(setId).json")
    }

    /// Atomically publishes an already-encrypted `.zip.age` file and its non-secret
    /// metadata into the local App Group container so Baton Keys can upload it in 1 tap.
    /// Existing handoff files for this set are removed only AFTER the new archive and
    /// metadata have been written cleanly.
    static func stageEncryptedVault(
        encryptedSourceURL: URL,
        setId: String,
        publicKey: String,
        fileName: String,
        fileSize: UInt64
    ) throws -> EncryptedVaultHandoff {
        guard isValidSetId(setId) else { throw HandoffStoreError.invalidIdentifier }
        let dir = try handoffDirectory()
        let fm = FileManager.default

        let previousMetaURL = try metadataFileURL(for: setId)
        let previousRecord: EncryptedVaultHandoff? = {
            guard let data = try? Data(contentsOf: previousMetaURL) else { return nil }
            return try? JSONDecoder().decode(EncryptedVaultHandoff.self, from: data)
        }()

        let handoffId = UUID().uuidString
        let archiveFileName = "vault-\(setId)-\(handoffId).zip.age"
        let destArchive = dir.appendingPathComponent(archiveFileName)

        try fm.copyItem(at: encryptedSourceURL, to: destArchive)
        do {
            let record = EncryptedVaultHandoff(
                handoffId: handoffId,
                setId: setId,
                publicKey: publicKey,
                fileName: fileName,
                archiveFileName: archiveFileName,
                fileSize: fileSize,
                createdAt: Date()
            )
            let data = try JSONEncoder().encode(record)
            try data.write(to: previousMetaURL, options: .atomic)

            // Clean up any superseded archive file for this set only after atomic publish succeeds.
            if let oldName = previousRecord?.archiveFileName, oldName != archiveFileName {
                try? fm.removeItem(at: dir.appendingPathComponent(oldName))
            }
            // Also clean legacy non-suffixed archive if present.
            try? fm.removeItem(at: dir.appendingPathComponent("vault-\(setId).zip.age"))
            return record
        } catch {
            try? fm.removeItem(at: destArchive)
            throw error
        }
    }

    static func clearHandoff(for setId: String, matchingHandoffId: String? = nil) {
        guard isValidSetId(setId),
              let dir = try? handoffDirectory(),
              let metaURL = try? metadataFileURL(for: setId) else { return }
        let fm = FileManager.default
        if let data = try? Data(contentsOf: metaURL),
           let record = try? JSONDecoder().decode(EncryptedVaultHandoff.self, from: data) {
            if let expected = matchingHandoffId, record.handoffId != expected {
                return
            }
            try? fm.removeItem(at: dir.appendingPathComponent(record.archiveFileName))
        }
        try? fm.removeItem(at: metaURL)
        try? fm.removeItem(at: dir.appendingPathComponent("vault-\(setId).zip.age"))
    }

    /// Deep link passes only `setId` and `handoffId` (never overrides the staged `publicKey`).
    static func uploadDeepLink(setId: String, handoffId: String) -> URL? {
        guard isValidSetId(setId), isValidHandoffId(handoffId) else { return nil }
        var comps = URLComponents()
        comps.scheme = "batonkeys"
        comps.host = "upload"
        comps.queryItems = [
            URLQueryItem(name: "setId", value: setId),
            URLQueryItem(name: "handoffId", value: handoffId),
        ]
        return comps.url
    }

    static func confirmKeysDeepLink(setId: String) -> URL? {
        guard isValidSetId(setId) else { return nil }
        var comps = URLComponents()
        comps.scheme = "batonkeys"
        comps.host = "confirm-keys"
        comps.queryItems = [URLQueryItem(name: "setId", value: setId)]
        return comps.url
    }

    // MARK: - Unlock Handoff (Baton Keys -> Baton Lock, encrypted .zip.age only)

    private static func isNonSymlinkDirectory(_ url: URL) -> Bool {
        guard let vals = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]) else { return false }
        return vals.isDirectory == true && vals.isSymbolicLink != true
    }

    private static func isNonSymlinkRegularFile(_ url: URL, inside dir: URL) -> Bool {
        guard url.deletingLastPathComponent().standardizedFileURL == dir.standardizedFileURL,
              let vals = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
              vals.isRegularFile == true,
              vals.isSymbolicLink != true else {
            return false
        }
        return url.resolvingSymlinksInPath().deletingLastPathComponent().standardizedFileURL
            == dir.resolvingSymlinksInPath().standardizedFileURL
    }

    private static func expectedUnlockArchiveName(setId: String, handoffId: String) -> String {
        "unlock-\(setId)-\(handoffId).zip.age"
    }

    private static func unlockHandoffDirectory() -> URL? {
        guard let base = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupId) else {
            return nil
        }
        let dir = base.appendingPathComponent(unlockFolderName, isDirectory: true)
        guard isNonSymlinkDirectory(dir) else { return nil }
        return dir
    }

    static func loadUnlockHandoff(setId: String, expectedHandoffId: String) -> (meta: UnlockVaultHandoff, archiveURL: URL)? {
        guard isValidSetId(setId), isValidHandoffId(expectedHandoffId), let dir = unlockHandoffDirectory() else {
            return nil
        }
        let metaURL = dir.appendingPathComponent("unlock-\(setId).json")
        guard isNonSymlinkRegularFile(metaURL, inside: dir),
              let data = try? Data(contentsOf: metaURL),
              let meta = try? JSONDecoder().decode(UnlockVaultHandoff.self, from: data),
              meta.setId == setId,
              meta.handoffId == expectedHandoffId,
              meta.archiveFileName == expectedUnlockArchiveName(setId: setId, handoffId: expectedHandoffId) else {
            return nil
        }
        let archiveURL = dir.appendingPathComponent(meta.archiveFileName)
        guard isNonSymlinkRegularFile(archiveURL, inside: dir) else {
            return nil
        }
        return (meta, archiveURL)
    }

    static func clearUnlockHandoff(for setId: String, matchingHandoffId: String) {
        guard isValidSetId(setId), isValidHandoffId(matchingHandoffId), let dir = unlockHandoffDirectory() else {
            return
        }
        let fm = FileManager.default
        let expectedArchive = expectedUnlockArchiveName(setId: setId, handoffId: matchingHandoffId)
        let archiveURL = dir.appendingPathComponent(expectedArchive)
        if isNonSymlinkRegularFile(archiveURL, inside: dir) {
            try? fm.removeItem(at: archiveURL)
        }
        let metaURL = dir.appendingPathComponent("unlock-\(setId).json")
        guard isNonSymlinkRegularFile(metaURL, inside: dir),
              let data = try? Data(contentsOf: metaURL),
              let meta = try? JSONDecoder().decode(UnlockVaultHandoff.self, from: data),
              meta.setId == setId,
              meta.handoffId == matchingHandoffId,
              meta.archiveFileName == expectedArchive else {
            // Never remove newer or unverified metadata belonging to another handoff.
            return
        }
        try? fm.removeItem(at: metaURL)
    }

    // MARK: - Personal Vault Handoff (Baton Lock -> Baton Keys, encrypted .zip.age only)

    private static func personalHandoffDirectory() throws -> URL {
        guard let base = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupId) else {
            throw HandoffStoreError.appGroupUnavailable
        }
        let dir = base.appendingPathComponent(personalFolderName, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var rv = URLResourceValues()
        rv.isExcludedFromBackup = true
        var mutable = dir
        try? mutable.setResourceValues(rv)
        return dir
    }

    static func stagePersonalVault(
        encryptedSourceURL: URL,
        mode: String,
        updateKind: String?,
        accountId: String?,
        vaultUid: String?,
        setId: String,
        handoffId: String,
        publicKey: String,
        fileName: String,
        ciphertextSize: UInt64,
        ciphertextSha256: String
    ) throws -> PersonalVaultHandoff {
        guard isValidSetId(setId), isValidPersonalHandoffId(handoffId) else { throw HandoffStoreError.invalidIdentifier }
        let dir = try personalHandoffDirectory()
        let fm = FileManager.default
        let metaURL = dir.appendingPathComponent("vault-\(setId).json")
        let archiveFileName = "personal-\(setId)-\(handoffId).zip.age"
        let destArchive = dir.appendingPathComponent(archiveFileName)
        if fm.fileExists(atPath: destArchive.path) { try? fm.removeItem(at: destArchive) }
        try fm.copyItem(at: encryptedSourceURL, to: destArchive)
        let record = PersonalVaultHandoff(
            version: 1,
            vaultKind: "personal",
            mode: mode,
            updateKind: updateKind,
            accountId: accountId,
            vaultUid: vaultUid,
            setId: setId,
            handoffId: handoffId,
            publicKey: publicKey,
            fileName: fileName,
            archiveFileName: archiveFileName,
            ciphertextSize: ciphertextSize,
            ciphertextSha256: ciphertextSha256,
            createdAt: Date()
        )
        let data = try JSONEncoder().encode(record)
        try data.write(to: metaURL, options: .atomic)
        return record
    }

    static func clearPersonalHandoff(for setId: String, matchingHandoffId: String) {
        guard isValidSetId(setId), let dir = try? personalHandoffDirectory() else { return }
        let fm = FileManager.default
        let metaURL = dir.appendingPathComponent("vault-\(setId).json")
        if let data = try? Data(contentsOf: metaURL),
           let rec = try? JSONDecoder().decode(PersonalVaultHandoff.self, from: data),
           rec.handoffId == matchingHandoffId {
            try? fm.removeItem(at: dir.appendingPathComponent(rec.archiveFileName))
            try? fm.removeItem(at: metaURL)
        }
    }

    static func isValidPersonalHandoffId(_ value: String) -> Bool {
        guard !value.isEmpty, value.count <= 128, !value.contains("..") else { return false }
        return value.unicodeScalars.allSatisfy { s in
            (s.value >= 48 && s.value <= 57) // 0-9
                || (s.value >= 65 && s.value <= 90) // A-Z
                || (s.value >= 97 && s.value <= 122) // a-z
                || s.value == 45 || s.value == 46 || s.value == 95 // - . _
        }
    }

    static func personalUploadDeepLink(setId: String, handoffId: String) -> URL? {
        guard isValidSetId(setId), isValidPersonalHandoffId(handoffId) else { return nil }
        var comps = URLComponents()
        comps.scheme = "batonkeys"
        comps.host = "personal-upload"
        comps.queryItems = [
            URLQueryItem(name: "setId", value: setId),
            URLQueryItem(name: "handoffId", value: handoffId),
        ]
        return comps.url
    }
}
