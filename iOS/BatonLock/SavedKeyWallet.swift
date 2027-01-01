import BatonCardCore
import CryptoKit
import Foundation
import LocalAuthentication
import Security

/// Non-secret metadata for a single trustee recovery key saved on this device.
/// Secret recovery key payloads are NEVER stored here or kept in memory at launch;
/// each payload lives in its own Keychain item protected by `.userPresence`
/// (`kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly`).
struct SavedKeyRecord: Codable, Identifiable, Equatable {
    let id: UUID
    var label: String
    let setId: String
    let circleDescription: String
    /// SHA-256 hex digest of normalized payload (used only to deduplicate saves without reading secret items).
    let payloadDigest: String
    let savedAt: Date
}

enum SavedKeyWalletError: LocalizedError {
    case authenticationUnavailable
    case authenticationFailed
    case keychainError(OSStatus)
    case corruptedMetadata
    case invalidPayload

    var errorDescription: String? {
        switch self {
        case .authenticationUnavailable:
            return "Set up Face ID, Touch ID, or a device passcode in iOS Settings before saving or opening keys on this device."
        case .authenticationFailed:
            return "Could not verify Face ID or device passcode."
        case .keychainError(let st):
            return "Could not access device Keychain (code \(st))."
        case .corruptedMetadata:
            return "Saved key list could not be read cleanly. Existing keys were left untouched."
        case .invalidPayload:
            return "That recovery key could not be validated."
        }
    }
}

/// Offline Face ID–protected Keychain pocket allowing a trustee to hold their
/// own recovery key on their iPhone/iPad alongside their PDF or paper backup.
@MainActor
final class SavedKeyWallet: ObservableObject {
    private static let indexService = "com.batonkeys.BatonLock.savedKeysIndex"
    private static let indexAccount = "metadata.v2"
    private static let payloadService = "com.batonkeys.BatonLock.savedKeyPayload"

    @Published private(set) var records: [SavedKeyRecord] = []
    @Published private(set) var isLoaded = false
    @Published private(set) var loadError: String?

    init() {
        refreshMetadataSilently()
    }

    /// Reads ONLY non-secret key labels/metadata from Keychain (no secrets loaded at launch).
    func refreshMetadataSilently() {
        do {
            records = try loadIndexFromKeychain()
            loadError = nil
            isLoaded = true
        } catch {
            loadError = error.localizedDescription
            isLoaded = true
        }
    }

    /// Prompts Face ID / Touch ID / device passcode and reads the secret key payload
    /// directly from its `.userPresence`-protected Keychain item.
    func authenticateAndLoad(record: SavedKeyRecord) async throws -> String {
        let context = LAContext()
        var authErr: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &authErr) else {
            throw SavedKeyWalletError.authenticationUnavailable
        }
        let ok = try await context.evaluatePolicy(
            .deviceOwnerAuthentication,
            localizedReason: "Unlock your saved Baton Keys recovery key."
        )
        guard ok else { throw SavedKeyWalletError.authenticationFailed }

        return try readProtectedPayload(id: record.id, context: context)
    }

    func saveKey(payload rawPayload: String, label: String) throws -> SavedKeyRecord {
        let context = LAContext()
        var authErr: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &authErr) else {
            throw SavedKeyWalletError.authenticationUnavailable
        }

        let norm = BatonCardPayload.normalize(rawPayload)
        guard let decoded = try? BatonCardPayload.decodeCard(norm) else {
            throw SavedKeyWalletError.invalidPayload
        }
        let digest = Self.sha256Hex(norm)
        let trimmedLabel = label.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalLabel = trimmedLabel.isEmpty ? "Key · Set \(decoded.setId)" : trimmedLabel
        let circle = decoded.shares.count == 2
            ? "Inner circle"
            : (decoded.shares.count == 1 ? "Outer circle" : "\(decoded.shares.count) shares")

        // Never treat a read error as an empty wallet — fail closed so existing keys aren't overwritten.
        var current = try loadIndexFromKeychain()
        if let idx = current.firstIndex(where: { $0.payloadDigest == digest }) {
            // Confirm the protected payload item still exists; restore it only if confirmed missing
            // (errSecItemNotFound), never deleting a healthy existing item.
            let existingId = current[idx].id
            if try !protectedPayloadExists(id: existingId) {
                try writeProtectedPayload(norm, id: existingId)
            }
            current[idx].label = finalLabel
            try persistIndex(current)
            records = current
            loadError = nil
            return current[idx]
        }

        let rec = SavedKeyRecord(
            id: UUID(),
            label: finalLabel,
            setId: decoded.setId,
            circleDescription: circle,
            payloadDigest: digest,
            savedAt: Date()
        )
        try writeProtectedPayload(norm, id: rec.id)
        current.insert(rec, at: 0)
        do {
            try persistIndex(current)
        } catch {
            try? deleteProtectedPayload(id: rec.id)
            throw error
        }
        records = current
        loadError = nil
        return rec
    }

    func deleteRecord(_ record: SavedKeyRecord) throws {
        var current = try loadIndexFromKeychain()
        // Delete protected secret payload first and propagate failure so deletion stays retryable.
        try deleteProtectedPayload(id: record.id)
        current.removeAll { $0.id == record.id }
        try persistIndex(current)
        records = current
        loadError = nil
    }

    // MARK: - Keychain persistence (zero network, local device protected)

    private func loadIndexFromKeychain() throws -> [SavedKeyRecord] {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.indexService,
            kSecAttrAccount as String: Self.indexAccount,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var out: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &out)
        if status == errSecItemNotFound { return [] }
        guard status == errSecSuccess, let data = out as? Data else {
            throw SavedKeyWalletError.keychainError(status)
        }
        do {
            return try JSONDecoder().decode([SavedKeyRecord].self, from: data)
        } catch {
            throw SavedKeyWalletError.corruptedMetadata
        }
    }

    private func persistIndex(_ items: [SavedKeyRecord]) throws {
        let data = try JSONEncoder().encode(items)
        let baseQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.indexService,
            kSecAttrAccount as String: Self.indexAccount,
        ]
        let attrs: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
        ]
        let updateStatus = SecItemUpdate(baseQuery as CFDictionary, attrs as CFDictionary)
        if updateStatus == errSecItemNotFound {
            var addQuery = baseQuery
            for (k, v) in attrs { addQuery[k] = v }
            let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
            guard addStatus == errSecSuccess else {
                throw SavedKeyWalletError.keychainError(addStatus)
            }
        } else if updateStatus != errSecSuccess {
            throw SavedKeyWalletError.keychainError(updateStatus)
        }
    }

    private func writeProtectedPayload(_ payload: String, id: UUID) throws {
        let data = Data(payload.utf8)
        var cfErr: Unmanaged<CFError>?
        guard let accessControl = SecAccessControlCreateWithFlags(
            nil,
            kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly,
            .userPresence,
            &cfErr
        ) else {
            throw SavedKeyWalletError.authenticationUnavailable
        }

        // Remove any prior item for this UUID before re-adding with access control.
        try deleteProtectedPayload(id: id)

        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.payloadService,
            kSecAttrAccount as String: id.uuidString,
            kSecValueData as String: data,
            kSecAttrAccessControl as String: accessControl,
        ]
        let status = SecItemAdd(query as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw SavedKeyWalletError.keychainError(status)
        }
    }

    private func readProtectedPayload(id: UUID, context: LAContext) throws -> String {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.payloadService,
            kSecAttrAccount as String: id.uuidString,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
            kSecUseAuthenticationContext as String: context,
        ]
        var out: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &out)
        guard status == errSecSuccess,
              let data = out as? Data,
              let str = String(data: data, encoding: .utf8) else {
            if status == errSecAuthFailed || status == errSecUserCanceled {
                throw SavedKeyWalletError.authenticationFailed
            }
            throw SavedKeyWalletError.keychainError(status)
        }
        return str
    }

    /// Non-interactively checks whether a `.userPresence`-protected payload exists in Keychain.
    /// Only `errSecSuccess` proves the item exists; `errSecItemNotFound` proves absence;
    /// any other status (including `errSecInteractionNotAllowed` on a locked Keychain) propagates
    /// as a retryable error rather than assuming the secret is present.
    private func protectedPayloadExists(id: UUID) throws -> Bool {
        let noUICtx = LAContext()
        noUICtx.interactionNotAllowed = true
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.payloadService,
            kSecAttrAccount as String: id.uuidString,
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
            kSecUseAuthenticationContext as String: noUICtx,
        ]
        var out: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &out)
        if status == errSecItemNotFound { return false }
        if status == errSecSuccess { return true }
        throw SavedKeyWalletError.keychainError(status)
    }

    private func deleteProtectedPayload(id: UUID) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.payloadService,
            kSecAttrAccount as String: id.uuidString,
        ]
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw SavedKeyWalletError.keychainError(status)
        }
    }

    private static func sha256Hex(_ value: String) -> String {
        let digest = SHA256.hash(data: Data(value.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}
