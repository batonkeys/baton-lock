import BatonCardCore
import BatonZipCore
import Foundation
import SwiftUI
import UIKit

enum CreateVaultStage: String, Codable, Equatable {
    case needSetup
    case readyToSeal
    case sealing
    case handoffUpload
    case sendKeys
    case allDone
}

enum InheritanceIOSInputMode: String, CaseIterable {
    case files = "Files or Folder"
    case privateNote = "Private Note"
}

struct GeneratedTrusteeCard: Identifiable, Codable, Equatable {
    let id: Int
    let holder: KeyHolder
    let pdfFileName: String
    let displayFileName: String
    var didExport: Bool = false
    var sentChecked: Bool = false
    var cleared: Bool = false

    enum CodingKeys: String, CodingKey {
        case id, holder, pdfFileName, displayFileName, didExport, sentChecked, cleared
    }

    init(
        id: Int,
        holder: KeyHolder,
        pdfFileName: String,
        displayFileName: String,
        didExport: Bool = false,
        sentChecked: Bool = false,
        cleared: Bool = false
    ) {
        self.id = id
        self.holder = holder
        self.pdfFileName = pdfFileName
        self.displayFileName = displayFileName
        self.didExport = didExport
        self.sentChecked = sentChecked
        self.cleared = cleared
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(Int.self, forKey: .id)
        holder = try c.decode(KeyHolder.self, forKey: .holder)
        pdfFileName = try c.decode(String.self, forKey: .pdfFileName)
        displayFileName = try c.decode(String.self, forKey: .displayFileName)
        didExport = try c.decodeIfPresent(Bool.self, forKey: .didExport) ?? false
        sentChecked = try c.decodeIfPresent(Bool.self, forKey: .sentChecked) ?? false
        cleared = try c.decodeIfPresent(Bool.self, forKey: .cleared) ?? false
    }

    func pdfURL(in sessionDir: URL) -> URL {
        sessionDir.appendingPathComponent(pdfFileName)
    }
}

private struct PersistedDeliverySession: Codable {
    let sessionId: String
    let manifest: BatonSetupManifest
    let encryptedArchiveName: String
    let encryptedArchiveSize: UInt64
    let generatedPublicKey: String
    let handoffId: String?
    let stage: CreateVaultStage
    let cards: [GeneratedTrusteeCard]
    let activeCardIndex: Int
}

/// Offline iOS vault creation engine mirroring macOS Baton Lock.
///
/// Zero-knowledge invariant: encryption, Shamir key splitting, and crisp vector
/// PDF key generation run 100% offline. Only the already-encrypted `.zip.age`
/// ciphertext is ever staged to the local App Group for Baton Keys upload; all
/// local Key PDFs are overwritten with zeros as each trustee receives theirs.
///
/// Pending delivery sessions live inside a backup-excluded Application Support
/// directory with Complete File Protection so iOS memory-pressure termination
/// while Baton Keys uploads NEVER destroys unsent trustee recovery PDFs.
@MainActor
final class CreateVaultModel: ObservableObject {
    @Published var stage: CreateVaultStage = .needSetup
    @Published var manifest: BatonSetupManifest?
    @Published var pendingReplacementManifest: BatonSetupManifest?
    @Published var inputMode: InheritanceIOSInputMode = .files
    @Published var noteText: String = ""
    @Published var noteFilename: String = "secret-note.txt"
    @Published var selectedSourceURLs: [URL] = []
    @Published var sourceLabel: String = ""
    @Published var sourceFileCount: Int = 0
    @Published var sourceTotalBytes: UInt64 = 0
    @Published var isPreparingSources: Bool = false
    @Published var isSealing: Bool = false
    @Published var sealProgress: Double = 0
    @Published var sealDetail: String = ""

    @Published var encryptedArchiveURL: URL?
    @Published var encryptedArchiveSize: UInt64 = 0
    @Published var encryptedArchiveName: String = ""
    @Published var generatedPublicKey: String?
    @Published var activeHandoffId: String?
    @Published var stagedToAppGroup: Bool = false
    @Published var stagingError: String?

    @Published var cards: [GeneratedTrusteeCard] = []
    @Published var activeCardIndex: Int = 0
    @Published var distributionBriefingAcknowledged: Bool = false
    @Published var errorMessage: String?

    private var activeSecurityScopedURLs: [URL] = []
    private var sessionId: String?
    private var sessionDir: URL?
    private var prepareTask: Task<Void, Never>?
    private var prepareOpId: UUID?
    private var sealTask: Task<Void, Never>?
    private var activeOperationId: UUID?
    private let isPreviewMode: Bool

    init() {
        #if DEBUG
        self.isPreviewMode = ProcessInfo.processInfo.arguments.contains("-BatonLockPreviewState")
        #else
        self.isPreviewMode = false
        #endif
        if !isPreviewMode {
            restorePendingSessionIfPresent()
        }
    }

    var hasPendingDeliverySession: Bool {
        (stage == .handoffUpload || stage == .sendKeys) && manifest != nil
    }

    var hasUnsentCards: Bool {
        cards.contains(where: { !$0.cleared })
    }

    var activeCard: GeneratedTrusteeCard? {
        guard activeCardIndex >= 0, activeCardIndex < cards.count else { return nil }
        return cards[activeCardIndex]
    }

    func pdfURL(for card: GeneratedTrusteeCard) -> URL? {
        guard let dir = sessionDir else { return nil }
        let candidate = card.pdfURL(in: dir).standardizedFileURL
        let root = dir.standardizedFileURL
        let parent = candidate.deletingLastPathComponent().standardizedFileURL
        // Allow either per-holder subfolder (holder-<id>/<clean-filename>.pdf) or legacy direct child.
        guard parent == root || parent.deletingLastPathComponent().standardizedFileURL == root else {
            return nil
        }
        return candidate
    }

    var clearedCardCount: Int { cards.filter(\.cleared).count }

    var noteByteCount: Int { noteText.utf8.count }
    var noteExceedsLimit: Bool { noteByteCount > BatonZipLimits.maxPrivateNoteBytes }
    var hasNoteDraft: Bool { !noteText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    var hasSelectedFiles: Bool { !selectedSourceURLs.isEmpty }

    var canSeal: Bool {
        guard manifest != nil, !isSealing, !isPreparingSources else { return false }
        switch inputMode {
        case .files:
            return !selectedSourceURLs.isEmpty
        case .privateNote:
            return hasNoteDraft && !noteExceedsLimit
        }
    }

    func clearNoteDraft() {
        noteText = ""
        noteFilename = "secret-note.txt"
    }

    func clearSelectedSources() {
        prepareOpId = nil
        prepareTask?.cancel()
        prepareTask = nil
        isPreparingSources = false
        releaseSourceAccess()
        selectedSourceURLs = []
        sourceLabel = ""
        sourceFileCount = 0
        sourceTotalBytes = 0
    }

    func wipeNoteDraftOnBackground() {
        if !noteText.isEmpty || noteFilename != "secret-note.txt" {
            noteText = ""
            noteFilename = "secret-note.txt"
        }
        if stage == .sealing && inputMode == .privateNote {
            activeOperationId = nil
            sealTask?.cancel()
            sealTask = nil
            isSealing = false
            stage = .readyToSeal
            errorMessage = "You left Baton Lock before your Private Note was locked, so the note was cleared. Please write it again."
        }
    }

    /// Concise plain-English roster summary for the FROM BATON KEYS bar, e.g.
    /// "2 inner- and 1 outer-circle trustees. 1 backup contact".
    var fromBatonKeysSummary: String {
        guard let m = manifest else { return "" }
        let innerCount = m.holders.filter { $0.circle == .family }.count
        let outerCount = m.holders.filter { $0.circle == .friend }.count
        let hasBackup = !(m.backupContactName?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)

        var parts: [String] = []
        if innerCount > 0 && outerCount > 0 {
            parts.append("\(innerCount) inner- and \(outerCount) outer-circle trustees")
        } else if innerCount > 0 {
            parts.append("\(innerCount) inner-circle \(innerCount == 1 ? "trustee" : "trustees")")
        } else if outerCount > 0 {
            parts.append("\(outerCount) outer-circle \(outerCount == 1 ? "trustee" : "trustees")")
        }
        if hasBackup {
            parts.append("1 backup contact")
        }
        if parts.isEmpty {
            return "Set \(m.setId)"
        }
        return parts.joined(separator: ". ")
    }

    var openingRuleSummary: String {
        guard let manifest else { return "" }
        let inner = manifest.holders.filter { $0.circle == .family }.map { firstName($0.name) }
        let outer = manifest.holders.filter { $0.circle == .friend }.map { firstName($0.name) }
        if inner.count == 2 && outer.isEmpty {
            return "Unlocks with \(inner[0]) and \(inner[1]) together. Both are required."
        }
        if inner.count == 2 && outer.count == 1 {
            return "Unlocks with \(inner[0]) and \(inner[1]) together (\(outer[0]) alone can’t stand in for a missing inner-circle key)."
        }
        if inner.count == 2 && outer.count >= 2 {
            return "Unlocks with \(inner[0]) and \(inner[1]), or either one plus any 2 outer-circle trustees."
        }
        if inner.count >= 3 && outer.count < 2 {
            return "Unlocks with any 2 of your \(inner.count) inner-circle trustees."
        }
        return "Unlocks with any 2 inner-circle trustees, or 1 inner + 2 outer-circle trustees."
    }

    private func firstName(_ name: String) -> String {
        String(name.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: " ").first ?? Substring(name))
    }

    // MARK: - Manifest loading (guards unsent trustee PDFs)

    func requestLoadManifest(_ m: BatonSetupManifest) {
        guard !m.isPersonal else {
            errorMessage = "This setup file is for a Personal Vault. Choose Personal Vault first, then open it."
            return
        }
        if hasUnsentCards && (stage == .handoffUpload || stage == .sendKeys) {
            pendingReplacementManifest = m
            return
        }
        loadManifest(m)
    }

    func confirmReplaceWithPendingManifest() {
        guard let next = pendingReplacementManifest else { return }
        pendingReplacementManifest = nil
        loadManifest(next)
    }

    func cancelReplaceWithPendingManifest() {
        pendingReplacementManifest = nil
    }

    func loadManifest(_ m: BatonSetupManifest) {
        guard !m.isPersonal else {
            errorMessage = "This setup file is for a Personal Vault. Choose Personal Vault first, then open it."
            return
        }
        discardAndReset()
        manifest = m
        stage = .readyToSeal
        errorMessage = nil
    }

    func importSetupFile(at url: URL) {
        guard url.isFileURL else {
            errorMessage = "Baton Lock can only open setup files that are saved on this device."
            return
        }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let loaded = try BatonSetupManifest.load(from: url)
            requestLoadManifest(loaded)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Handles the `batonlock://uploaded?setId=...&handoffId=...` return callback from Baton Keys.
    /// Requires `.handoffUpload` stage and an exact, non-nil `handoffId` match so a stale
    /// callback can never advance or erase an archive from a different/manual upload.
    func enterSendKeysIfMatching(setId: String, handoffId: String?) -> Bool {
        guard stage == .handoffUpload,
              let m = manifest,
              m.setId == setId,
              let expected = activeHandoffId,
              let received = handoffId,
              received == expected else { return false }
        HandoffStore.clearHandoff(for: setId, matchingHandoffId: expected)
        activeHandoffId = nil
        stagedToAppGroup = false

        if m.mode == .update || cards.isEmpty {
            // Update mode reuses existing keys — wipe temporary encrypted archive and finish.
            if let ageURL = encryptedArchiveURL {
                try? UnlockModel.shredAndRemoveFile(at: ageURL)
                encryptedArchiveURL = nil
            }
            clearPersistedSessionState()
            stage = .allDone
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            return true
        }

        if let firstPending = cards.firstIndex(where: { !$0.cleared }) {
            activeCardIndex = firstPending
            distributionBriefingAcknowledged = cards.contains(where: { $0.didExport || $0.cleared })
            stage = .sendKeys
            try? persistCurrentSessionState()
        } else {
            clearPersistedSessionState()
            stage = .allDone
        }
        return true
    }

    private nonisolated static func friendlyFileError(_ error: Error) -> String {
        if let zipErr = error as? ZipWriteError {
            return zipErr.localizedDescription
        }
        let nsErr = error as NSError
        if nsErr.domain == NSCocoaErrorDomain {
            switch nsErr.code {
            case NSFileReadNoPermissionError:
                return "Baton Lock isn’t allowed to read one of those files. Choose the folder again in Files."
            case NSFileReadNoSuchFileError, NSFileNoSuchFileError:
                return "One of the files is missing. If it’s in iCloud Drive, download it in Files first, then try again."
            case NSUserCancelledError:
                return "Cancelled."
            default:
                break
            }
        }
        return "Baton Lock couldn’t read those files. If they’re in iCloud Drive, download them in Files first, then try again."
    }

    // MARK: - Picking files/folders

    func setSelectedSources(_ urls: [URL]) {
        prepareTask?.cancel()
        errorMessage = nil

        var newScoped: [URL] = []
        for u in urls {
            if u.startAccessingSecurityScopedResource() {
                newScoped.append(u)
            }
        }

        let opId = UUID()
        prepareOpId = opId
        isPreparingSources = true
        let model = self

        prepareTask = Task.detached(priority: .userInitiated) {
            do {
                try Task.checkCancellation()
                let prepared = try ZipArchiveWriter.prepare(urls: urls, coordinateReads: true)
                try Task.checkCancellation()
                await MainActor.run {
                    guard model.prepareOpId == opId else {
                        for u in newScoped { u.stopAccessingSecurityScopedResource() }
                        return
                    }
                    model.releaseSourceAccess()
                    model.activeSecurityScopedURLs = newScoped
                    model.selectedSourceURLs = urls
                    model.sourceFileCount = prepared.items.count
                    model.sourceTotalBytes = prepared.totalBytes
                    model.sourceLabel = urls.count == 1 ? urls[0].lastPathComponent : "\(urls.count) selected items"
                    model.isPreparingSources = false
                }
            } catch is CancellationError {
                await MainActor.run {
                    for u in newScoped { u.stopAccessingSecurityScopedResource() }
                    if model.prepareOpId == opId {
                        model.isPreparingSources = false
                    }
                }
            } catch {
                let message = Self.friendlyFileError(error)
                await MainActor.run {
                    for u in newScoped { u.stopAccessingSecurityScopedResource() }
                    guard model.prepareOpId == opId else { return }
                    model.isPreparingSources = false
                    model.errorMessage = message
                }
            }
        }
    }

    // MARK: - Offline Seal (Zip -> age v1 encrypt -> Verified Shamir split -> Vector PDFs)

    func startSealing() {
        guard !isPreviewMode else { return }
        guard let m = manifest, canSeal else { return }
        let chosenMode = inputMode
        let noteCopy = chosenMode == .privateNote ? noteText : ""
        let cleanNoteName = ZipArchiveWriter.sanitizeNoteFilename(noteFilename)
        errorMessage = nil
        stagingError = nil
        isSealing = true
        stage = .sealing
        sealProgress = 0.02
        sealDetail = chosenMode == .privateNote ? "Locking your Private Note…" : "Preparing files…"

        // Clean any prior abandoned session directory before starting a fresh seal.
        if let oldDir = sessionDir {
            UnlockModel.secureRemoveDirectory(oldDir)
            sessionDir = nil
            sessionId = nil
        }

        let opId = UUID()
        activeOperationId = opId
        let newSessionId = UUID().uuidString
        let urls = selectedSourceURLs
        let model = self

        sealTask = Task.detached(priority: .userInitiated) {
            let dir: URL
            do {
                dir = try Self.makeProtectedSessionDirectory(sessionId: newSessionId)
            } catch {
                await MainActor.run {
                    guard model.activeOperationId == opId else { return }
                    model.isSealing = false
                    model.stage = .readyToSeal
                    model.errorMessage = error.localizedDescription
                }
                return
            }

            let archiveName = "\(m.createdDate)-batonkeys-vault-\(m.setId).zip.age"
            let ageURL = dir.appendingPathComponent(archiveName)
            guard ageURL.deletingLastPathComponent().standardizedFileURL == dir.standardizedFileURL else {
                UnlockModel.secureRemoveDirectory(dir)
                await MainActor.run {
                    guard model.activeOperationId == opId else { return }
                    model.isSealing = false
                    model.stage = .readyToSeal
                    model.errorMessage = "Baton Lock couldn’t name the vault file. Please start again."
                }
                return
            }

            var isReadingSources = chosenMode == .files
            do {
                try Task.checkCancellation()

                // Generate ephemeral keypair (or reuse public key in update mode).
                var secretBytes: [UInt8] = []
                defer {
                    if !secretBytes.isEmpty {
                        ShamirSecretSharing.zeroize(&secretBytes)
                    }
                }
                let publicKey: String
                if m.mode == .update, let existingPk = m.publicKey, AgeCrypto.isValidPublicKey(existingPk) {
                    publicKey = existingPk
                } else {
                    let kp = try AgeCrypto.generateKeypair()
                    secretBytes = kp.secretBytes
                    publicKey = kp.publicKey
                }

                switch chosenMode {
                case .privateNote:
                    // Zero-disk plaintext path: UTF-8 -> in-memory ZIP -> in-memory age encrypt -> write ciphertext only.
                    var noteData = Data(noteCopy.utf8)
                    defer { AgeCrypto.zeroizeData(&noteData) }
                    guard !noteData.isEmpty, noteData.count <= BatonZipLimits.maxPrivateNoteBytes else {
                        throw ZipWriteError.ioError("Your Private Note is empty or too long. It can be up to 256 KB.")
                    }
                    await MainActor.run {
                        guard model.activeOperationId == opId else { return }
                        model.sealProgress = 0.45
                        model.sealDetail = "Locking your Private Note…"
                    }
                    var plainZip = try ZipArchiveWriter.writePlainInMemory(entries: [(name: cleanNoteName, data: noteData)])
                    defer { AgeCrypto.zeroizeData(&plainZip) }
                    let sealed = try AgeCrypto.encrypt(plainZip, recipientPublicKey: publicKey)
                    AgeCrypto.zeroizeData(&plainZip)
                    AgeCrypto.zeroizeData(&noteData)
                    try sealed.write(to: ageURL, options: [.atomic, .completeFileProtection])
                    await MainActor.run {
                        guard model.activeOperationId == opId else { return }
                        model.sealProgress = 0.80
                    }

                case .files:
                    // Keep the unencrypted temporary ZIP inside a Complete-protected, backup-excluded
                    // scratch folder in temp storage (swept by startup purge) — NEVER inside BatonLockPending.
                    let scratchDir = FileManager.default.temporaryDirectory
                        .appendingPathComponent("baton-create-scratch-\(UUID().uuidString)", isDirectory: true)
                    try FileManager.default.createDirectory(
                        at: scratchDir,
                        withIntermediateDirectories: true,
                        attributes: [.protectionKey: FileProtectionType.complete]
                    )
                    var scratchRV = URLResourceValues()
                    scratchRV.isExcludedFromBackup = true
                    var mutScratch = scratchDir
                    try? mutScratch.setResourceValues(scratchRV)
                    let plainZipURL = scratchDir.appendingPathComponent("plain.zip")
                    FileManager.default.createFile(
                        atPath: plainZipURL.path,
                        contents: nil,
                        attributes: [.protectionKey: FileProtectionType.complete, .posixPermissions: 0o600]
                    )
                    defer {
                        try? UnlockModel.shredAndRemoveFile(at: plainZipURL)
                        UnlockModel.secureRemoveDirectory(scratchDir)
                    }

                    let prepared = try ZipArchiveWriter.prepare(urls: urls, coordinateReads: true)
                    _ = try ZipArchiveWriter.writePlain(selection: prepared, to: plainZipURL, coordinateReads: true) { prog in
                        let f = prog.fraction
                        Task { @MainActor in
                            guard model.activeOperationId == opId else { return }
                            model.sealProgress = 0.05 + f * 0.40
                            model.sealDetail = "Packing \(prog.currentFile)…"
                        }
                    }
                    isReadingSources = false
                    try Task.checkCancellation()

                    await MainActor.run {
                        guard model.activeOperationId == opId else { return }
                        model.sealProgress = 0.48
                        model.sealDetail = "Locking the vault…"
                    }

                    try AgeCrypto.encryptFile(
                        inputURL: plainZipURL,
                        outputURL: ageURL,
                        recipientPublicKey: publicKey
                    ) { frac in
                        Task { @MainActor in
                            guard model.activeOperationId == opId else { return }
                            model.sealProgress = 0.48 + frac * 0.32
                        }
                    }
                }
                try Task.checkCancellation()

                let attrs = try FileManager.default.attributesOfItem(atPath: ageURL.path)
                let encSize = (attrs[.size] as? NSNumber)?.uint64Value ?? 0

                // Split secret key via BatonKeyGenerator (proves allowed/forbidden quorums & card round-trip)
                // and render crisp vector Key PDFs with unique per-holder paths.
                var builtCards: [GeneratedTrusteeCard] = []
                if !secretBytes.isEmpty {
                    await MainActor.run {
                        guard model.activeOperationId == opId else { return }
                        model.sealProgress = 0.82
                        model.sealDetail = "Testing the keys and making the PDFs…"
                    }

                    let verifiedSet = try BatonKeyGenerator.generateKeySet(
                        secretBytes: secretBytes,
                        publicKey: publicKey,
                        setId: m.setId,
                        createdDate: m.createdDate,
                        holders: m.holders
                    )

                    let fm = FileManager.default
                    for genKey in verifiedSet.keys {
                        try Task.checkCancellation()
                        let pdfData = try KeyCardPDF.render(
                            holderName: genKey.holder.name,
                            setId: m.setId,
                            createdDate: m.createdDate,
                            ownerName: m.ownerName,
                            backupContactName: m.backupContactName,
                            payload: genKey.payload,
                            holderCircle: genKey.holder.circle,
                            holderEmail: genKey.holder.email
                        )
                        // Store each PDF inside a per-holder subfolder so the shared basename is clean
                        // (e.g. 2026-12-31-batonkeys-GNDV2RXP-mark.pdf, or -1/-2 only on duplicate names).
                        let displayName = genKey.pdfFilename
                        let holderFolderName = "holder-\(genKey.holder.id)"
                        let holderFolderURL = dir.appendingPathComponent(holderFolderName, isDirectory: true)
                        try fm.createDirectory(
                            at: holderFolderURL,
                            withIntermediateDirectories: true,
                            attributes: [.protectionKey: FileProtectionType.complete]
                        )
                        let storageRelPath = "\(holderFolderName)/\(displayName)"
                        let pdfURL = holderFolderURL.appendingPathComponent(displayName)
                        guard pdfURL.deletingLastPathComponent().deletingLastPathComponent().standardizedFileURL == dir.standardizedFileURL else {
                            throw CardError.badFormat("Baton Lock couldn’t make a Key PDF. Please start again.")
                        }
                        guard !fm.fileExists(atPath: pdfURL.path) else {
                            throw CardError.badFormat("Baton Lock couldn’t make the Key PDF for \(genKey.holder.name). Please start again.")
                        }
                        try pdfData.write(to: pdfURL, options: [.atomic, .completeFileProtection])
                        builtCards.append(GeneratedTrusteeCard(
                            id: genKey.holder.id,
                            holder: genKey.holder,
                            pdfFileName: storageRelPath,
                            displayFileName: displayName
                        ))
                    }
                }

                try Task.checkCancellation()

                // Persist pending delivery session BEFORE publishing ciphertext to App Group so
                // iOS termination during upload can never lose unsent trustee recovery PDFs.
                let preHandoffState = PersistedDeliverySession(
                    sessionId: newSessionId,
                    manifest: m,
                    encryptedArchiveName: archiveName,
                    encryptedArchiveSize: encSize,
                    generatedPublicKey: publicKey,
                    handoffId: nil,
                    stage: .handoffUpload,
                    cards: builtCards,
                    activeCardIndex: 0
                )
                try Self.writeSessionState(preHandoffState, to: dir)

                // Stage ONLY the already-encrypted .zip.age ciphertext into the local App Group.
                var handoffId: String?
                var staged = false
                var stageErr: String?
                if HandoffStore.isAppGroupAvailable {
                    do {
                        let rec = try HandoffStore.stageEncryptedVault(
                            encryptedSourceURL: ageURL,
                            setId: m.setId,
                            publicKey: publicKey,
                            fileName: archiveName,
                            fileSize: encSize
                        )
                        handoffId = rec.handoffId
                        staged = true
                        let updatedState = PersistedDeliverySession(
                            sessionId: newSessionId,
                            manifest: m,
                            encryptedArchiveName: archiveName,
                            encryptedArchiveSize: encSize,
                            generatedPublicKey: publicKey,
                            handoffId: rec.handoffId,
                            stage: .handoffUpload,
                            cards: builtCards,
                            activeCardIndex: 0
                        )
                        try Self.writeSessionState(updatedState, to: dir)
                    } catch {
                        stageErr = error.localizedDescription
                    }
                }

                await MainActor.run {
                    guard model.activeOperationId == opId else {
                        UnlockModel.secureRemoveDirectory(dir)
                        if let hid = handoffId {
                            HandoffStore.clearHandoff(for: m.setId, matchingHandoffId: hid)
                        }
                        return
                    }
                    model.sessionId = newSessionId
                    model.sessionDir = dir
                    model.isSealing = false
                    model.sealProgress = 1.0
                    model.noteText = ""
                    model.noteFilename = "secret-note.txt"
                    model.clearSelectedSources()
                    model.encryptedArchiveURL = ageURL
                    model.encryptedArchiveSize = encSize
                    model.encryptedArchiveName = archiveName
                    model.generatedPublicKey = publicKey
                    model.activeHandoffId = handoffId
                    model.stagedToAppGroup = staged
                    model.stagingError = stageErr
                    model.cards = builtCards
                    model.activeCardIndex = 0
                    model.stage = .handoffUpload
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                }
            } catch {
                // Worker owns cleanup of partial PDFs/ciphertext on cancellation or failure.
                UnlockModel.secureRemoveDirectory(dir)
                await MainActor.run {
                    guard model.activeOperationId == opId else { return }
                    model.isSealing = false
                    model.stage = .readyToSeal
                    if !(error is CancellationError) {
                        model.errorMessage = isReadingSources ? Self.friendlyFileError(error) : error.localizedDescription
                        UINotificationFeedbackGenerator().notificationOccurred(.error)
                    }
                }
            }
        }
    }

    // MARK: - Handing encrypted vault to Baton Keys

    func retryStageToAppGroup() {
        guard !isPreviewMode else { return }
        guard let m = manifest, let pk = generatedPublicKey, let ageURL = encryptedArchiveURL else { return }
        stagingError = nil
        do {
            let rec = try HandoffStore.stageEncryptedVault(
                encryptedSourceURL: ageURL,
                setId: m.setId,
                publicKey: pk,
                fileName: encryptedArchiveName,
                fileSize: encryptedArchiveSize
            )
            activeHandoffId = rec.handoffId
            stagedToAppGroup = true
            try? persistCurrentSessionState()
        } catch {
            stagedToAppGroup = false
            stagingError = error.localizedDescription
        }
    }

    func openInBatonKeysForUpload() -> Bool {
        guard !isPreviewMode else { return false }
        guard let m = manifest, let pk = generatedPublicKey, let ageURL = encryptedArchiveURL else { return false }
        if !stagedToAppGroup || activeHandoffId == nil {
            retryStageToAppGroup()
        }
        guard stagedToAppGroup, let hid = activeHandoffId else { return false }
        guard let url = HandoffStore.uploadDeepLink(setId: m.setId, handoffId: hid) else { return false }
        if UIApplication.shared.canOpenURL(url) {
            UIApplication.shared.open(url)
            return true
        }
        return false
    }

    func proceedToSendKeysManually() {
        guard !cards.isEmpty else {
            if let ageURL = encryptedArchiveURL {
                try? UnlockModel.shredAndRemoveFile(at: ageURL)
                encryptedArchiveURL = nil
            }
            clearPersistedSessionState()
            stage = .allDone
            return
        }
        activeCardIndex = cards.firstIndex(where: { !$0.cleared }) ?? 0
        distributionBriefingAcknowledged = cards.contains(where: { $0.didExport || $0.cleared })
        stage = .sendKeys
        try? persistCurrentSessionState()
    }

    // MARK: - Sending & Clearing Local Key PDFs

    func markCardExported(for cardId: Int) {
        guard let idx = cards.firstIndex(where: { $0.id == cardId }) else { return }
        if !cards[idx].didExport {
            cards[idx].didExport = true
            try? persistCurrentSessionState()
        }
    }

    func toggleSentChecked(for cardId: Int) {
        guard let idx = cards.firstIndex(where: { $0.id == cardId }), cards[idx].didExport else { return }
        cards[idx].sentChecked.toggle()
        try? persistCurrentSessionState()
    }

    func clearActiveCardAndAdvance() {
        guard activeCardIndex >= 0, activeCardIndex < cards.count else { return }
        let card = cards[activeCardIndex]
        guard let url = pdfURL(for: card) else {
            errorMessage = "Baton Lock can’t find \(card.holder.name)’s Key PDF."
            return
        }

        // Propagate shred/unlink errors — never mark a PDF cleared unless removal succeeded.
        do {
            try UnlockModel.shredAndRemoveFile(at: url)
            if let root = sessionDir?.standardizedFileURL {
                let parent = url.deletingLastPathComponent().standardizedFileURL
                if parent != root && parent.deletingLastPathComponent().standardizedFileURL == root {
                    try? FileManager.default.removeItem(at: parent)
                }
            }
        } catch {
            errorMessage = "Baton Lock couldn’t delete \(card.holder.name)’s Key PDF: \(error.localizedDescription)"
            UINotificationFeedbackGenerator().notificationOccurred(.error)
            return
        }

        errorMessage = nil
        cards[activeCardIndex].cleared = true
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()

        if let next = cards.firstIndex(where: { !$0.cleared }) {
            activeCardIndex = next
            try? persistCurrentSessionState()
        } else {
            // Wipe the temporary encrypted archive copy too once all keys are cleared.
            if let ageURL = encryptedArchiveURL {
                try? UnlockModel.shredAndRemoveFile(at: ageURL)
                encryptedArchiveURL = nil
            }
            if let m = manifest {
                HandoffStore.clearHandoff(for: m.setId, matchingHandoffId: activeHandoffId)
            }
            clearPersistedSessionState()
            stage = .allDone
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        }
    }

    func returnToBatonKeysToConfirm() {
        guard let m = manifest, let url = HandoffStore.confirmKeysDeepLink(setId: m.setId) else { return }
        if UIApplication.shared.canOpenURL(url) {
            UIApplication.shared.open(url)
        }
    }

    /// Cancels the current encryption/upload step and returns cleanly to Choose files to lock,
    /// discarding any generated archive & local PDFs while preserving the Baton Keys manifest.
    func returnToPreviousStep() {
        let keptManifest = manifest
        discardAndReset()
        if let keptManifest {
            manifest = keptManifest
            stage = .readyToSeal
        }
    }

    /// Clears the local Baton Lock setup session and switches back to the Baton Keys app.
    func cancelAndReturnToBatonKeys() {
        discardAndReset()
        if let url = URL(string: "batonkeys://"), UIApplication.shared.canOpenURL(url) {
            UIApplication.shared.open(url)
        }
    }

    // MARK: - Cleanup

    func discardAndReset() {
        prepareOpId = nil
        prepareTask?.cancel()
        prepareTask = nil
        isPreparingSources = false
        activeOperationId = nil
        sealTask?.cancel()
        sealTask = nil
        isSealing = false
        if !isPreviewMode, let m = manifest {
            HandoffStore.clearHandoff(for: m.setId, matchingHandoffId: activeHandoffId)
        }
        clearPersistedSessionState()
        releaseSourceAccess()
        manifest = nil
        pendingReplacementManifest = nil
        inputMode = .files
        noteText = ""
        noteFilename = "secret-note.txt"
        selectedSourceURLs = []
        sourceLabel = ""
        sourceFileCount = 0
        sourceTotalBytes = 0
        encryptedArchiveURL = nil
        encryptedArchiveSize = 0
        encryptedArchiveName = ""
        generatedPublicKey = nil
        activeHandoffId = nil
        stagedToAppGroup = false
        stagingError = nil
        cards = []
        activeCardIndex = 0
        distributionBriefingAcknowledged = false
        errorMessage = nil
        stage = .needSetup
    }

    private func releaseSourceAccess() {
        for u in activeSecurityScopedURLs {
            u.stopAccessingSecurityScopedResource()
        }
        activeSecurityScopedURLs = []
    }

    // MARK: - Protected, Backup-Excluded Pending Session Persistence

    private nonisolated static func pendingSessionsRoot() throws -> URL {
        let appSupport = try FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        let root = appSupport.appendingPathComponent("BatonLockPending", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        var rv = URLResourceValues()
        rv.isExcludedFromBackup = true
        var mutable = root
        try? mutable.setResourceValues(rv)
        return root
    }

    private nonisolated static func makeProtectedSessionDirectory(sessionId: String) throws -> URL {
        let root = try pendingSessionsRoot()
        let dir = root.appendingPathComponent(sessionId, isDirectory: true)
        try FileManager.default.createDirectory(
            at: dir,
            withIntermediateDirectories: true,
            attributes: [.protectionKey: FileProtectionType.complete]
        )
        var rv = URLResourceValues()
        rv.isExcludedFromBackup = true
        var mutable = dir
        try? mutable.setResourceValues(rv)
        return dir
    }

    private nonisolated static func writeSessionState(_ state: PersistedDeliverySession, to dir: URL) throws {
        let data = try JSONEncoder().encode(state)
        let stateURL = dir.appendingPathComponent("session.json")
        try data.write(to: stateURL, options: [.atomic, .completeFileProtection])
    }

    private func persistCurrentSessionState() throws {
        guard !isPreviewMode else { return }
        guard let sessionId, let dir = sessionDir, let m = manifest, let pk = generatedPublicKey else { return }
        let state = PersistedDeliverySession(
            sessionId: sessionId,
            manifest: m,
            encryptedArchiveName: encryptedArchiveName,
            encryptedArchiveSize: encryptedArchiveSize,
            generatedPublicKey: pk,
            handoffId: activeHandoffId,
            stage: stage,
            cards: cards,
            activeCardIndex: activeCardIndex
        )
        try Self.writeSessionState(state, to: dir)
    }

    private func clearPersistedSessionState() {
        guard !isPreviewMode else {
            sessionDir = nil
            sessionId = nil
            return
        }
        if let dir = sessionDir {
            UnlockModel.secureRemoveDirectory(dir)
            sessionDir = nil
            sessionId = nil
        }
    }

    private func restorePendingSessionIfPresent() {
        guard let root = try? Self.pendingSessionsRoot(),
              let entries = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else {
            return
        }
        let fm = FileManager.default
        for dir in entries {
            let stateURL = dir.appendingPathComponent("session.json")
            // Never auto-erase a directory if session.json is transiently unreadable (e.g. device locked)
            // or undecodable — only clean up after decoding confirms the session is already finished.
            guard let data = try? Data(contentsOf: stateURL),
                  let saved = try? JSONDecoder().decode(PersistedDeliverySession.self, from: data) else {
                continue
            }
            guard saved.stage == .handoffUpload || saved.stage == .sendKeys else {
                UnlockModel.secureRemoveDirectory(dir)
                continue
            }
            // Never auto-erase a pending delivery session based on fileExists (which can return
            // false on transient storage errors); always restore it so unsent PDFs stay safe.
            let archiveURL = dir.appendingPathComponent(saved.encryptedArchiveName)
            let archiveExists = fm.fileExists(atPath: archiveURL.path)

            sessionId = saved.sessionId
            sessionDir = dir
            manifest = saved.manifest
            encryptedArchiveName = saved.encryptedArchiveName
            encryptedArchiveSize = saved.encryptedArchiveSize
            encryptedArchiveURL = archiveExists ? archiveURL : nil
            generatedPublicKey = saved.generatedPublicKey
            activeHandoffId = saved.handoffId
            stagedToAppGroup = saved.handoffId != nil && HandoffStore.isAppGroupAvailable
            cards = saved.cards
            activeCardIndex = min(max(0, saved.activeCardIndex), max(0, saved.cards.count - 1))
            distributionBriefingAcknowledged = saved.cards.contains(where: { $0.didExport || $0.cleared })
            stage = saved.stage
            break
        }
    }
}
