import BatonCardCore
import BatonZipCore
import Foundation
import SwiftUI
import UIKit

struct ScannedKeyItem: Identifiable, Equatable {
    let id = UUID()
    let payload: String
    let setId: String
    let threshold: Int
    let shareCount: Int
    let shareIndices: [UInt8]
    let sourceLabel: String

    var circleDescription: String {
        shareCount == 1 ? "1 share" : "\(shareCount) shares"
    }
}

struct UnlockedFileItem: Identifiable, Equatable {
    let id = UUID()
    let url: URL
    let relativePath: String
    let size: UInt64

    var fileName: String { url.lastPathComponent }
}

struct AgeVaultSummary: Equatable {
    let url: URL
    let fileSize: UInt64
    let recipientCount: Int
}

enum KeyIngestionOutcome: Equatable {
    case added(sharesAdded: Int, totalHave: Int, needed: Int, unlocked: Bool)
    case duplicate
    case error(String)
}

@MainActor
final class UnlockModel: ObservableObject {
    @Published var scannedKeys: [ScannedKeyItem] = []
    @Published var setId: String?
    @Published var sharesHave: Int = 0
    @Published var sharesNeeded: Int = 0
    @Published var recoveredSecretBytes: [UInt8]?
    @Published var recoveredSecretKey: String?
    @Published var recoveredPublicKey: String?
    @Published var usedDirectSecretKey: Bool = false
    @Published var showSecretKey: Bool = false
    @Published var statusBanner: (isError: Bool, text: String)?

    // Encrypted vault opening
    @Published var archiveURL: URL?
    @Published var archiveSummary: AgeVaultSummary?
    @Published var isExtracting: Bool = false
    @Published var extractProgress: Double = 0
    @Published var extractCurrentFile: String = ""
    @Published var unlockedDirectory: URL?
    @Published var unlockedFiles: [UnlockedFileItem] = []
    @Published var unlockedNote: InMemoryNote?
    @Published var exportedZipURL: URL?

    private var extractTask: Task<Void, Never>?
    private var activeUnlockSessionId = UUID()
    private var archiveSecurityScoped = false
    private var ownedHandoffArchiveDir: URL?

    var isUnlocked: Bool { recoveredSecretKey != nil && recoveredSecretBytes != nil }

    var progressFraction: Double {
        guard sharesNeeded > 0 else { return 0 }
        return min(1.0, Double(sharesHave) / Double(sharesNeeded))
    }

    var sharesRemaining: Int {
        max(0, sharesNeeded - sharesHave)
    }

    var keyCountSummary: String {
        if usedDirectSecretKey && scannedKeys.isEmpty {
            return "Decryption key entered"
        }
        let count = scannedKeys.count
        let keyWord = count == 1 ? "key" : "keys"
        if let setId {
            return "\(count) \(keyWord) · Set \(setId)"
        }
        return "\(count) \(keyWord)"
    }

    // MARK: - Key Ingestion

    static func extractDirectSecretKey(from rawText: String) -> String? {
        let compact = rawText
            .components(separatedBy: .whitespacesAndNewlines)
            .joined()
            .uppercased()
        guard compact.hasPrefix("AGE-SECRET-KEY-PQ-1") || compact.hasPrefix("AGE-SECRET-KEY-1") else { return nil }
        return compact
    }

    @discardableResult
    func ingestSecretKey(_ rawText: String) -> KeyIngestionOutcome {
        let compact = rawText
            .components(separatedBy: .whitespacesAndNewlines)
            .joined()
            .uppercased()
        do {
            let parsed = try AgeCrypto.parseSecretKey(compact)
            let secretBytes = parsed.secretBytes
            let canonical = try AgeCrypto.encodeSecretKey(secretBytes, kind: parsed.kind)
            let pubKey = try AgeCrypto.publicKey(fromSecretBytes: secretBytes, kind: parsed.kind)

            if var old = recoveredSecretBytes { ShamirSecretSharing.zeroize(&old) }
            scannedKeys = []
            setId = nil
            sharesHave = 1
            sharesNeeded = 1
            recoveredSecretBytes = secretBytes
            recoveredSecretKey = canonical
            recoveredPublicKey = pubKey
            usedDirectSecretKey = true
            statusBanner = nil
            triggerHaptic(.success)
            return .added(sharesAdded: 1, totalHave: 1, needed: 1, unlocked: true)
        } catch {
            let msg = "That doesn’t look like a valid decryption key (it should start with AGE-SECRET-KEY-PQ-1… or AGE-SECRET-KEY-1…). Double-check that the entire key was copied."
            statusBanner = (true, msg)
            triggerHaptic(.error)
            return .error(msg)
        }
    }

    @discardableResult
    func ingestPayload(_ rawText: String, sourceLabel: String) -> KeyIngestionOutcome {
        if Self.extractDirectSecretKey(from: rawText) != nil {
            return ingestSecretKey(rawText)
        }
        let normalized = BatonCardPayload.normalize(rawText)
        let decoded: DecodedCard
        do {
            decoded = try BatonCardPayload.decodeCard(normalized)
        } catch {
            let msg = error.localizedDescription
            statusBanner = (true, msg)
            triggerHaptic(.error)
            return .error(msg)
        }

        let newIndices = decoded.shares.map { $0[$0.count - 1] }.sorted()

        if scannedKeys.contains(where: { $0.payload == normalized || $0.shareIndices == newIndices }) {
            statusBanner = (false, "That recovery key is already added.")
            triggerHaptic(.warning)
            return .duplicate
        }

        let candidatePayloads = scannedKeys.map(\.payload) + [normalized]
        do {
            let result = try BatonCardPayload.combineCards(candidatePayloads)
            let item = ScannedKeyItem(
                payload: normalized,
                setId: decoded.setId,
                threshold: decoded.threshold,
                shareCount: decoded.shares.count,
                shareIndices: newIndices,
                sourceLabel: sourceLabel
            )
            scannedKeys.append(item)
            setId = result.setId
            sharesHave = result.have
            sharesNeeded = result.needed
            recoveredSecretBytes = result.secretBytes
            recoveredSecretKey = result.secretKey
            recoveredPublicKey = result.publicKey
            usedDirectSecretKey = false

            if result.secretKey != nil {
                statusBanner = nil
                triggerHaptic(.success)
            } else {
                statusBanner = nil
                triggerHaptic(.light)
            }
            return .added(
                sharesAdded: decoded.shares.count,
                totalHave: result.have,
                needed: result.needed,
                unlocked: result.secretKey != nil
            )
        } catch {
            let msg = error.localizedDescription
            statusBanner = (true, msg)
            triggerHaptic(.error)
            return .error(msg)
        }
    }

    func importKeyFile(at url: URL) {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }

        do {
            let payloads = try KeyCardScanner.scanFile(at: url)
            var addedCount = 0
            for p in payloads {
                if case .added = ingestPayload(p, sourceLabel: url.lastPathComponent) {
                    addedCount += 1
                }
            }
            if addedCount == 0 && statusBanner == nil {
                statusBanner = (false, "All keys in \(url.lastPathComponent) were already added.")
            }
        } catch {
            statusBanner = (true, error.localizedDescription)
            triggerHaptic(.error)
        }
    }

    func importKeyImage(_ image: UIImage, sourceLabel: String = "Photo") {
        guard let cgImage = image.cgImage else {
            statusBanner = (true, "Could not read that image.")
            triggerHaptic(.error)
            return
        }
        let codes = KeyCardScanner.detectQRCodes(in: cgImage)
        let valid = codes.compactMap { raw -> String? in
            let norm = BatonCardPayload.normalize(raw)
            return (try? BatonCardPayload.decodeCard(norm)) != nil ? norm : nil
        }
        guard !valid.isEmpty else {
            statusBanner = (true, "No Baton Keys QR code was found in that photo.")
            triggerHaptic(.error)
            return
        }
        for code in valid {
            ingestPayload(code, sourceLabel: sourceLabel)
        }
    }

    func removeKey(_ item: ScannedKeyItem) {
        scannedKeys.removeAll { $0.id == item.id }
        recomputeCombination()
    }

    private func recomputeCombination() {
        if var bytes = recoveredSecretBytes { ShamirSecretSharing.zeroize(&bytes) }
        recoveredSecretBytes = nil
        recoveredSecretKey = nil
        recoveredPublicKey = nil
        usedDirectSecretKey = false
        guard !scannedKeys.isEmpty else {
            setId = nil
            sharesHave = 0
            sharesNeeded = 0
            statusBanner = nil
            wipeUnlockedFiles()
            return
        }
        do {
            let result = try BatonCardPayload.combineCards(scannedKeys.map(\.payload))
            setId = result.setId
            sharesHave = result.have
            sharesNeeded = result.needed
            recoveredSecretBytes = result.secretBytes
            recoveredSecretKey = result.secretKey
            recoveredPublicKey = result.publicKey
            usedDirectSecretKey = false
            if result.secretKey == nil {
                wipeUnlockedFiles()
            }
        } catch {
            statusBanner = (true, error.localizedDescription)
        }
    }

    // MARK: - Vault Inspection & Decryption

    func loadHandoffArchive(setId: String, handoffId: String) {
        guard let loaded = HandoffStore.loadUnlockHandoff(setId: setId, expectedHandoffId: handoffId) else {
            statusBanner = (true, "Could not find the encrypted vault handed off from Baton Keys. Try “Test unlock in Baton Lock” again.")
            triggerHaptic(.error)
            return
        }
        defer {
            // Remove the shared App Group staging copy immediately after copying locally.
            HandoffStore.clearUnlockHandoff(for: setId, matchingHandoffId: handoffId)
        }

        let safeBase: String = {
            let candidate = (loaded.meta.fileName as NSString).lastPathComponent
            let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._-")
            if !candidate.isEmpty,
               !candidate.hasPrefix("."),
               candidate.count <= 120,
               candidate.lowercased().hasSuffix(".zip.age"),
               candidate.unicodeScalars.allSatisfy({ allowed.contains($0) }) {
                return candidate
            }
            return "batonkeys-vault-\(setId).zip.age"
        }()

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("baton-handoff-\(UUID().uuidString)", isDirectory: true)
        let localURL = tempDir.appendingPathComponent(safeBase)
        do {
            try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
            var rv = URLResourceValues()
            rv.isExcludedFromBackup = true
            var mutableDir = tempDir
            try? mutableDir.setResourceValues(rv)

            try FileManager.default.copyItem(at: loaded.archiveURL, to: localURL)
            let info = try AgeCrypto.inspectEncryptedFile(at: localURL)
            guard info.fileSize == loaded.meta.fileSize else {
                try? FileManager.default.removeItem(at: tempDir)
                statusBanner = (true, "The handed-off vault file size didn’t match its transfer record. Try “Test unlock in Baton Lock” again.")
                triggerHaptic(.error)
                return
            }
            var clearedPreviousSet: String? = nil
            if let existingSet = self.setId, existingSet != setId {
                clearedPreviousSet = existingSet
                cancelExtraction()
                scannedKeys = []
                self.setId = nil
                sharesHave = 0
                sharesNeeded = 0
                if var bytes = recoveredSecretBytes { ShamirSecretSharing.zeroize(&bytes) }
                recoveredSecretBytes = nil
                recoveredSecretKey = nil
                recoveredPublicKey = nil
                showSecretKey = false
            }
            releaseArchiveAccess()
            ownedHandoffArchiveDir = tempDir
            archiveSecurityScoped = false
            archiveURL = localURL
            archiveSummary = AgeVaultSummary(url: localURL, fileSize: info.fileSize, recipientCount: info.recipientCount)
            wipeUnlockedFiles()
            if let prev = clearedPreviousSet {
                statusBanner = (false, "Loaded vault Set \(setId) and cleared previous keys from Set \(prev). Scan or import recovery keys for Set \(setId).")
            } else {
                statusBanner = (
                    false,
                    isUnlocked
                        ? "Encrypted vault loaded (Set \(setId)). Tap Open files below."
                        : "Encrypted vault loaded (Set \(setId)). Scan or import your trustees’ recovery keys to unlock it."
                )
            }
            triggerHaptic(.success)
        } catch {
            try? FileManager.default.removeItem(at: tempDir)
            statusBanner = (true, "That handed-off file doesn’t look like an encrypted Baton Keys vault. \(error.localizedDescription)")
            triggerHaptic(.error)
        }
    }

    func selectArchive(at url: URL) {
        let newScoped = url.startAccessingSecurityScopedResource()
        do {
            let info = try AgeCrypto.inspectEncryptedFile(at: url)
            releaseArchiveAccess()
            archiveSecurityScoped = newScoped
            archiveURL = url
            archiveSummary = AgeVaultSummary(url: url, fileSize: info.fileSize, recipientCount: info.recipientCount)
            wipeUnlockedFiles()
            statusBanner = nil
            triggerHaptic(.light)
        } catch {
            if newScoped { url.stopAccessingSecurityScopedResource() }
            statusBanner = (true, "That file doesn’t look like an encrypted Baton Keys vault. \(error.localizedDescription)")
            triggerHaptic(.error)
        }
    }

    func unlockArchive() {
        guard let ageURL = archiveURL, let secretBytes = recoveredSecretBytes else { return }
        guard !isExtracting else { return }

        wipeUnlockedFiles()
        isExtracting = true
        extractProgress = 0
        extractCurrentFile = "Decrypting vault…"
        statusBanner = nil

        let opId = UUID()
        activeUnlockSessionId = opId
        let model = self
        let archiveSize = archiveSummary?.fileSize ?? UInt64.max

        // True in-memory Private Note path (<= 1 MiB ciphertext): decrypt and inspect
        // strictly in RAM BEFORE creating any temp .zip or disk extract directory.
        if archiveSize <= 1_048_576 {
            extractTask = Task.detached(priority: .userInitiated) {
                var localKey = secretBytes
                defer { ShamirSecretSharing.zeroize(&localKey) }
                do {
                    let ctData = try Data(contentsOf: ageURL)
                    var plainZip = try AgeCrypto.decrypt(ctData, secretBytes: localKey)
                    defer { AgeCrypto.zeroizeData(&plainZip) }
                    if let note = try ZipArchiveReader.extractSingleTextNoteInMemory(from: plainZip) {
                        AgeCrypto.zeroizeData(&plainZip)
                        ShamirSecretSharing.zeroize(&localKey)
                        await MainActor.run {
                            guard model.activeUnlockSessionId == opId else { return }
                            model.isExtracting = false
                            model.extractProgress = 1.0
                            model.unlockedNote = note
                            model.statusBanner = nil
                            model.triggerHaptic(.success)
                        }
                        return
                    }
                    AgeCrypto.zeroizeData(&plainZip)
                } catch {
                    await MainActor.run {
                        guard model.activeUnlockSessionId == opId else { return }
                        model.isExtracting = false
                        model.extractProgress = 0
                        model.extractCurrentFile = ""
                        model.statusBanner = (true, error.localizedDescription)
                        model.triggerHaptic(.error)
                    }
                    return
                }
                let fallbackKey = localKey
                await MainActor.run {
                    guard model.activeUnlockSessionId == opId else { return }
                    model.extractArchiveToDisk(ageURL: ageURL, secretBytes: fallbackKey, opId: opId)
                }
            }
            return
        }

        extractArchiveToDisk(ageURL: ageURL, secretBytes: secretBytes, opId: opId)
    }

    private func extractArchiveToDisk(ageURL: URL, secretBytes: [UInt8], opId: UUID) {
        let folderName = setId.map { "Baton Keys Vault (\($0))" } ?? "Baton Keys Vault"
        let destDir = Self.makeEphemeralExtractDirectory(folderName: folderName)
        let tempZipURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("baton-ios-dec-\(UUID().uuidString).zip")
        let model = self

        extractTask = Task.detached(priority: .userInitiated) {
            var localKey = secretBytes
            defer {
                ShamirSecretSharing.zeroize(&localKey)
                try? Self.shredAndRemoveFile(at: tempZipURL)
            }
            do {
                try Task.checkCancellation()
                let throttle = ProgressThrottle()
                try AgeCrypto.decryptFile(
                    inputURL: ageURL,
                    outputURL: tempZipURL,
                    secretBytes: localKey,
                    progress: { frac in
                        if throttle.shouldEmit(force: frac >= 1.0) {
                            Task { @MainActor in
                                guard model.activeUnlockSessionId == opId else { return }
                                model.extractProgress = frac * 0.5
                                model.extractCurrentFile = "Decrypting vault…"
                            }
                        }
                    }
                )
                ShamirSecretSharing.zeroize(&localKey)
                try Task.checkCancellation()

                let result = try ZipArchiveReader.extractPlain(
                    url: tempZipURL,
                    to: destDir
                ) { progress in
                    let frac = progress.fraction
                    let file = progress.currentFile
                    if throttle.shouldEmit(force: frac >= 1.0) {
                        Task { @MainActor in
                            guard model.activeUnlockSessionId == opId else { return }
                            model.extractProgress = 0.5 + frac * 0.5
                            model.extractCurrentFile = "Opening \(file)…"
                        }
                    }
                }
                let listed = Self.listFilesRecursively(in: result.destinationURL)
                await MainActor.run {
                    guard model.activeUnlockSessionId == opId else {
                        Self.secureRemoveDirectory(destDir.deletingLastPathComponent())
                        return
                    }
                    model.isExtracting = false
                    model.extractProgress = 1.0
                    model.unlockedDirectory = result.destinationURL
                    model.unlockedFiles = listed
                    model.statusBanner = nil
                    model.triggerHaptic(.success)
                }
            } catch {
                Self.secureRemoveDirectory(destDir.deletingLastPathComponent())
                await MainActor.run {
                    guard model.activeUnlockSessionId == opId else { return }
                    model.isExtracting = false
                    model.extractProgress = 0
                    model.extractCurrentFile = ""
                    if !(error is CancellationError) {
                        model.statusBanner = (true, error.localizedDescription)
                        model.triggerHaptic(.error)
                    }
                }
            }
        }
    }

    /// Generates an on-demand plain `.zip` from the unlocked files off the main actor
    /// so the UI stays responsive and hidden files inside the vault are preserved.
    /// Bound to `activeUnlockSessionId` so clearing the session mid-pack discards the stale ZIP.
    func prepareUnlockedZipForExport() async throws -> URL {
        if let existing = exportedZipURL, FileManager.default.fileExists(atPath: existing.path) {
            return existing
        }
        guard let dir = unlockedDirectory else {
            throw CocoaError(.fileNoSuchFile)
        }
        let opId = activeUnlockSessionId
        let zipName = setId.map { "Baton-Keys-Vault-\($0).zip" } ?? "Baton-Keys-Vault.zip"
        let zipURL = dir.deletingLastPathComponent().appendingPathComponent(zipName)
        let builtURL = try await Task.detached(priority: .userInitiated) {
            let children = (try? FileManager.default.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: nil,
                options: []
            )) ?? [dir]
            let prepared = try ZipArchiveWriter.prepare(urls: children.isEmpty ? [dir] : children)
            _ = try ZipArchiveWriter.writePlain(selection: prepared, to: zipURL)
            return zipURL
        }.value
        guard activeUnlockSessionId == opId, unlockedDirectory == dir else {
            try? Self.shredAndRemoveFile(at: builtURL)
            throw CancellationError()
        }
        exportedZipURL = builtURL
        return builtURL
    }

    func cancelExtraction() {
        activeUnlockSessionId = UUID()
        extractTask?.cancel()
        extractTask = nil
        isExtracting = false
    }

    func wipeUnlockedFiles() {
        // Always cancel & invalidate any in-flight extraction or ZIP export so a
        // removed key or swapped archive can never be overwritten by stale output.
        cancelExtraction()
        if let zip = exportedZipURL {
            try? Self.shredAndRemoveFile(at: zip)
        }
        exportedZipURL = nil
        if let dir = unlockedDirectory {
            Self.secureRemoveDirectory(dir.deletingLastPathComponent())
        }
        unlockedDirectory = nil
        unlockedFiles = []
        unlockedNote = nil
        extractProgress = 0
        extractCurrentFile = ""
    }

    func clearAll() {
        cancelExtraction()
        wipeUnlockedFiles()
        releaseArchiveAccess()
        archiveURL = nil
        archiveSummary = nil
        scannedKeys = []
        setId = nil
        sharesHave = 0
        sharesNeeded = 0
        if var bytes = recoveredSecretBytes { ShamirSecretSharing.zeroize(&bytes) }
        recoveredSecretBytes = nil
        recoveredSecretKey = nil
        recoveredPublicKey = nil
        usedDirectSecretKey = false
        showSecretKey = false
        statusBanner = nil
        triggerHaptic(.light)
    }

    private func releaseArchiveAccess() {
        if archiveSecurityScoped, let url = archiveURL {
            url.stopAccessingSecurityScopedResource()
        }
        archiveSecurityScoped = false
        if let dir = ownedHandoffArchiveDir {
            try? FileManager.default.removeItem(at: dir)
            ownedHandoffArchiveDir = nil
        }
    }

    // MARK: - Ephemeral non-iCloud storage & zero-wipe

    private nonisolated static func makeEphemeralExtractDirectory(folderName: String) -> URL {
        let parent = FileManager.default.temporaryDirectory
            .appendingPathComponent("baton-unlocked-\(UUID().uuidString)", isDirectory: true)
        let named = parent.appendingPathComponent(folderName, isDirectory: true)
        try? FileManager.default.createDirectory(at: named, withIntermediateDirectories: true)
        var rv = URLResourceValues()
        rv.isExcludedFromBackup = true
        var mutableParent = parent
        try? mutableParent.setResourceValues(rv)
        return named
    }

    private nonisolated static func listFilesRecursively(in root: URL) -> [UnlockedFileItem] {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: root,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }

        let rootPath = root.standardizedFileURL.path
        var items: [UnlockedFileItem] = []
        while let url = enumerator.nextObject() as? URL {
            guard let vals = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  vals.isRegularFile == true else { continue }
            let full = url.standardizedFileURL.path
            let rel = full.hasPrefix(rootPath + "/") ? String(full.dropFirst(rootPath.count + 1)) : url.lastPathComponent
            items.append(UnlockedFileItem(url: url, relativePath: rel, size: UInt64(max(0, vals.fileSize ?? 0))))
        }
        return items.sorted { $0.relativePath.localizedCaseInsensitiveCompare($1.relativePath) == .orderedAscending }
    }

    nonisolated static func secureRemoveDirectory(_ dir: URL) {
        let fm = FileManager.default
        if let enumerator = fm.enumerator(at: dir, includingPropertiesForKeys: [.isRegularFileKey]) {
            while let url = enumerator.nextObject() as? URL {
                if (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
                    overwriteFileWithZeros(url: url)
                }
            }
        }
        try? fm.removeItem(at: dir)
    }

    nonisolated static func purgeAllStaleTempFolders() {
        let tmp = FileManager.default.temporaryDirectory
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: tmp,
            includingPropertiesForKeys: [.isDirectoryKey]
        ) else { return }
        for url in entries {
            let name = url.lastPathComponent
            if name.hasPrefix("baton-unlocked-")
                || name.hasPrefix("baton-ios-dec-")
                || name.hasPrefix("baton-handoff-")
                || name.hasPrefix("baton-create-")
                || name.hasPrefix(".baton-dec-") {
                let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                if isDir {
                    secureRemoveDirectory(url)
                } else {
                    try? shredAndRemoveFile(at: url)
                }
            }
        }
    }

    nonisolated static func shredAndRemoveFile(at url: URL) throws {
        let fm = FileManager.default
        do {
            let fh = try FileHandle(forUpdating: url)
            defer { try? fh.close() }
            let size = try fh.seekToEnd()
            if size > 0 {
                try fh.seek(toOffset: 0)
                let chunk = Data(count: Int(min(size, 65_536)))
                var remaining = size
                while remaining > 0 {
                    let n = Int(min(remaining, UInt64(chunk.count)))
                    try fh.write(contentsOf: n == chunk.count ? chunk : chunk.prefix(n))
                    remaining -= UInt64(n)
                }
                try fh.synchronize()
            }
            try fh.close()
            try fm.removeItem(at: url)
        } catch let err as NSError where err.domain == NSCocoaErrorDomain && err.code == NSFileNoSuchFileError {
            return
        } catch let err as NSError where err.domain == NSPOSIXErrorDomain && err.code == Int(ENOENT) {
            return
        }
    }

    nonisolated static func overwriteFileWithZeros(url: URL) {
        guard let fh = try? FileHandle(forUpdating: url) else { return }
        defer { try? fh.close() }
        guard let size = try? fh.seekToEnd(), size > 0 else { return }
        try? fh.seek(toOffset: 0)
        let chunk = Data(count: Int(min(size, 65_536)))
        var remaining = size
        while remaining > 0 {
            let n = Int(min(remaining, UInt64(chunk.count)))
            try? fh.write(contentsOf: n == chunk.count ? chunk : chunk.prefix(n))
            remaining -= UInt64(n)
        }
        try? fh.synchronize()
    }

    private enum HapticKind { case light, success, warning, error }

    private func triggerHaptic(_ kind: HapticKind) {
        switch kind {
        case .light:
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        case .success:
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        case .warning:
            UINotificationFeedbackGenerator().notificationOccurred(.warning)
        case .error:
            UINotificationFeedbackGenerator().notificationOccurred(.error)
        }
    }
}

private final class ProgressThrottle: @unchecked Sendable {
    private let lock = NSLock()
    private var lastNs: UInt64 = 0

    func shouldEmit(force: Bool) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let now = DispatchTime.now().uptimeNanoseconds
        if force || now &- lastNs >= 50_000_000 {
            lastNs = now
            return true
        }
        return false
    }
}
