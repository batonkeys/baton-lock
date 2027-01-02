import AppKit
import BatonCardCore
import BatonZipCore
import Foundation
import Observation
import os
import PDFKit
import UniformTypeIdentifiers

enum AppProcess: String, CaseIterable {
    case lock = "Create Vault"
    case open = "Open Vault"
}

enum WorkMode: Sendable {
    case creatingVault
    case updatingVault
    case unlocking

    var verb: String {
        switch self {
        case .creatingVault: return "Sealing vault & making keys"
        case .updatingVault: return "Sealing updated vault"
        case .unlocking: return "Decrypting & unlocking vault"
        }
    }
}

enum UnlockMethod: String, CaseIterable {
    case recoveryKeys = "Recovery Keys"
    case secretKey = "Decryption Key"
}

enum InheritanceInputMode: String, CaseIterable {
    case files = "Files or Folder"
    case privateNote = "Private Note"
}

enum VaultLockInput: Sendable {
    case files(PreparedSelection)
    case privateNote(text: String, filename: String)

    var fileCount: Int {
        switch self {
        case .files(let sel): return sel.items.count
        case .privateNote: return 1
        }
    }

    var isPrivateNote: Bool {
        if case .privateNote = self { return true }
        return false
    }
}

struct VaultFileSummary: Sendable {
    let url: URL
    let archiveSize: UInt64
    let recipientCount: Int
}

struct ScannedKeyItem: Identifiable, Sendable, Equatable {
    let id = UUID()
    let label: String
    let setId: String
    let threshold: Int
    let shareCount: Int
    let payload: String
}

struct EphemeralKeyFile: Identifiable, Sendable, Equatable {
    let id: UUID
    let holderName: String
    let circle: HolderCircle
    let filename: String
    let url: URL
    var destroyed: Bool
}

struct VaultCreatedResult: Sendable {
    let archiveURL: URL
    let archiveSize: UInt64
    let fileCount: Int
    let setId: String
    let publicKey: String
    let testedGroups: Int
    let ephemeralDir: URL
    var keyFiles: [EphemeralKeyFile]
    var uploadConfirmed: Bool = false
}

struct VaultUpdatedResult: Sendable {
    let setId: String
    let archiveURL: URL
    let archiveSize: UInt64
    let fileCount: Int
}

enum VaultStage {
    case idle
    case lockingReady(VaultLockInput)
    case unlockingReady(VaultFileSummary?)
    case working(mode: WorkMode, fraction: Double, currentFile: String, filesDone: Int, totalFiles: Int)
    case vaultCreatedDone(VaultCreatedResult)
    case vaultUpdatedDone(VaultUpdatedResult)
    case keysDistributedDone(setId: String)
    case unlockedDone(ExtractResult)
    case unlockedNoteDone(InMemoryNote, sourceArchiveURL: URL)
}

@MainActor
@Observable
final class VaultModel {
    let personal = PersonalVaultModel()
    var activeProcess: AppProcess = .lock
    var stage: VaultStage = .idle
    var unlockMethod: UnlockMethod = .recoveryKeys

    // Manual age secret key field (advanced recovery fallback)
    var manualSecretKey: String = ""
    var showSecretKey: Bool = false

    // Vault + Keys creation state (non-secret metadata)
    var setupManifest: BatonSetupManifest?
    var inheritanceFlowSelected: Bool = false
    var standaloneCustomMode: Bool = false
    var inheritanceInputMode: InheritanceInputMode = .files
    var inheritanceNoteText: String = ""
    var inheritanceNoteFilename: String = "secret-note.txt"
    var ownerName: String = NSFullUserName()
    var backupContactName: String = ""
    var customHolders: [KeyHolder] = [
        KeyHolder(id: 1, name: "", circle: .family),
        KeyHolder(id: 2, name: "", circle: .family),
    ]
    var nextHolderId: Int = 3

    // Recovery key combiner state (for unlocking with DMS3 keys)
    var scannedKeys: [ScannedKeyItem] = []
    var manualKeyText: String = ""
    var recoveredSecretBytes: [UInt8]?
    var recoveredSecretKey: String?
    var recoveredPublicKey: String?
    var showRecoveredSecretKey: Bool = false

    // One-by-one key distribution walkthrough state (Step 4 of 4)
    var distributionBriefingAcknowledged: Bool = false
    var activeKeyIndex: Int = 0
    var sentKeyChecked: Bool = false
    var chatDeletedChecked: Bool = false
    var showCancelConfirm: Bool = false

    enum PendingNoteDiscardAction {
        case reset
        case clearManifest
        case exitStandalone
        case enableStandalone
        case switchProcess(AppProcess)
    }
    var pendingNoteDiscardAction: PendingNoteDiscardAction?

    enum ErrorAction: Equatable {
        case updateApp
        case openBatonKeys
    }

    var errorMessage: String? {
        didSet { if errorMessage == nil { errorAction = nil } }
    }
    var errorAction: ErrorAction?
    var isTargeted: Bool = false
    var showTrustPopover: Bool = false
    var dismissedUpdateVersion: String?

    func clearError() {
        errorMessage = nil
        errorAction = nil
    }

    func setError(_ message: String, action: ErrorAction? = nil) {
        errorMessage = message
        errorAction = action
    }

    func setError(from error: Error, defaultAction: ErrorAction? = nil) {
        if case CardError.badVersion = error {
            errorMessage = error.localizedDescription
            errorAction = .updateApp
        } else {
            errorMessage = error.localizedDescription
            errorAction = defaultAction
        }
    }

    var currentAppVersion: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "0.9.1"
    }

    var inheritanceNoteByteCount: Int {
        inheritanceNoteText.utf8.count
    }

    var inheritanceNoteExceedsLimit: Bool {
        inheritanceNoteByteCount > BatonZipLimits.maxPrivateNoteBytes
    }

    var hasInheritanceNoteDraft: Bool {
        !inheritanceNoteText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var canProceedWithInheritanceNote: Bool {
        hasInheritanceNoteDraft && !inheritanceNoteExceedsLimit
    }

    var canUpdateWithInheritanceNote: Bool {
        canProceedWithInheritanceNote && canCreateVaultAndKeys
    }

    func clearInheritanceNoteDraft() {
        inheritanceNoteText = ""
        inheritanceNoteFilename = "secret-note.txt"
    }

    private func clearInheritanceNoteBeforeManifestLoad() {
        clearSecrets()
        inheritanceInputMode = .files
        if case .lockingReady(let input) = stage, input.isPrivateNote {
            stage = .idle
        }
    }

    var availableUpdateVersion: String? {
        guard let newer = setupManifest?.availableUpdateVersion(currentAppVersion: currentAppVersion),
              newer != dismissedUpdateVersion else {
            return nil
        }
        return newer
    }

    var isUpdateMode: Bool {
        setupManifest?.mode == .update
    }

    private var activeTask: Task<Void, Never>?
    private var activeOperationId: UUID?
    private var isPublishing: Bool = false
    private var scopedSourceURLs: [URL] = []
    private var ephemeralDirs: [URL] = []

    // MARK: - Computed state

    var activeHolders: [KeyHolder] {
        if let manifest = setupManifest { return manifest.holders }
        return customHolders.filter { !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    var activeFamilyCount: Int {
        activeHolders.filter { $0.circle == .family }.count
    }

    var activeFriendCount: Int {
        activeHolders.filter { $0.circle == .friend }.count
    }

    var canCreateVaultAndKeys: Bool {
        if let manifest = setupManifest, manifest.mode == .update {
            return manifest.publicKey.map { AgeCrypto.isValidPublicKey($0) } ?? false
        }
        if setupManifest == nil && !standaloneCustomMode { return false }
        let trimmedOwner = (setupManifest?.ownerName ?? ownerName).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedOwner.isEmpty else { return false }
        return (try? BatonWeighting.computeWeights(family: activeFamilyCount, friends: activeFriendCount)) != nil
    }

    var keyCombineProgress: (setId: String, have: Int, needed: Int)? {
        guard !scannedKeys.isEmpty else { return nil }
        if let res = try? BatonCardPayload.combineCards(scannedKeys.map(\.payload)) {
            return (res.setId, res.have, res.needed)
        }
        return (scannedKeys[0].setId, scannedKeys.reduce(0) { $0 + $1.shareCount }, scannedKeys[0].threshold)
    }

    var canUnlockArchive: Bool {
        guard case .unlockingReady(let summary) = stage, summary != nil else { return false }
        switch unlockMethod {
        case .secretKey:
            let compact = manualSecretKey.components(separatedBy: .whitespacesAndNewlines).joined().uppercased()
            return (try? AgeCrypto.decodeSecretKey(compact)) != nil
        case .recoveryKeys:
            return recoveredSecretBytes != nil
        }
    }

    // MARK: - Lifecycle & Secure Cleanup

    func switchProcess(_ process: AppProcess) {
        if personal.isActive {
            if personal.isSealing || personal.hasPendingKeys {
                errorMessage = personal.isSealing
                    ? "Wait for the current Personal Vault to finish sealing before switching modes."
                    : "Save or clear your pending Personal Vault Key PDFs before switching modes."
                return
            }
            personal.resetInputs()
            personal.isActive = false
            personal.hostedManifest = nil
            errorMessage = nil
            activeProcess = process
            inheritanceFlowSelected = false
            stage = .idle
            return
        }
        if process == activeProcess {
            if process == .lock, case .idle = stage, setupManifest == nil, !standaloneCustomMode, inheritanceFlowSelected {
                inheritanceFlowSelected = false
                errorMessage = nil
            }
            return
        }
        if isWorking || hasUndistributedKeys {
            errorMessage = isWorking
                ? "Please wait for the current vault operation to finish before switching modes."
                : "You still have undistributed Key PDFs open. Finish sharing or destroy them before switching modes."
            return
        }
        if hasInheritanceNoteDraft {
            pendingNoteDiscardAction = .switchProcess(process)
            return
        }
        performSwitchProcess(process)
    }

    private func performSwitchProcess(_ process: AppProcess) {
        activeOperationId = nil
        activeTask?.cancel()
        activeTask = nil
        destroyAllEphemeralDirectories()
        clearSecrets()
        inheritanceInputMode = .files
        errorMessage = nil
        activeProcess = process
        inheritanceFlowSelected = false
        stage = .idle
    }

    /// Safe reset entry point for keyboard/menu shortcuts: prompts for confirmation
    /// instead of silently destroying undistributed Key PDFs or unsaved Private Notes.
    func requestReset() {
        if hasUndistributedKeys {
            showCancelConfirm = true
            return
        }
        if isWorking {
            cancelWork()
            return
        }
        if hasInheritanceNoteDraft {
            pendingNoteDiscardAction = .reset
            return
        }
        reset()
    }

    func requestClearSetupManifest() {
        if hasUndistributedKeys {
            showCancelConfirm = true
            return
        }
        if isWorking {
            cancelWork()
            return
        }
        if hasInheritanceNoteDraft {
            pendingNoteDiscardAction = .clearManifest
            return
        }
        clearSetupManifest()
    }

    func requestExitStandaloneCustomMode() {
        if hasInheritanceNoteDraft {
            pendingNoteDiscardAction = .exitStandalone
            return
        }
        clearSecrets()
        inheritanceInputMode = .files
        standaloneCustomMode = false
    }

    func confirmPendingNoteDiscard() {
        guard let action = pendingNoteDiscardAction else { return }
        pendingNoteDiscardAction = nil
        if isWorking {
            return
        }
        if hasUndistributedKeys {
            showCancelConfirm = true
            return
        }
        switch action {
        case .reset:
            reset()
        case .clearManifest:
            clearSetupManifest()
        case .exitStandalone:
            clearSecrets()
            inheritanceInputMode = .files
            standaloneCustomMode = false
            if case .lockingReady(let input) = stage, input.isPrivateNote {
                stage = .idle
            }
        case .enableStandalone:
            performEnableStandaloneCustomMode()
        case .switchProcess(let target):
            performSwitchProcess(target)
        }
    }

    func cancelPendingNoteDiscard() {
        pendingNoteDiscardAction = nil
    }

    func reset() {
        activeOperationId = nil
        isPublishing = false
        activeTask?.cancel()
        activeTask = nil
        destroyAllEphemeralDirectories()
        releaseScopedSources()
        clearSecrets()
        inheritanceInputMode = .files
        distributionBriefingAcknowledged = false
        activeKeyIndex = 0
        sentKeyChecked = false
        chatDeletedChecked = false
        showCancelConfirm = false
        pendingNoteDiscardAction = nil
        errorMessage = nil
        stage = .idle
    }

    func resetToStart() {
        setupManifest = nil
        inheritanceFlowSelected = false
        standaloneCustomMode = false
        reset()
    }

    func changeFolder() {
        let preferredMode: InheritanceInputMode
        if case .lockingReady(let input) = stage, input.isPrivateNote {
            preferredMode = .privateNote
        } else {
            preferredMode = .files
        }
        returnToContentsPicker(mode: preferredMode)
    }

    func returnToContentsPicker(mode: InheritanceInputMode) {
        releaseScopedSources()
        clearUnlockSecrets()
        inheritanceInputMode = mode
        errorMessage = nil
        stage = .idle
    }

    func cancelWork() {
        guard isWorking, !isPublishing else { return }
        activeOperationId = nil
        activeTask?.cancel()
        activeTask = nil
        destroyAllEphemeralDirectories()
        clearUnlockSecrets()
        stage = .idle
    }

    func cleanupOnQuit() {
        activeOperationId = nil
        isPublishing = false
        activeTask?.cancel()
        activeTask = nil
        destroyAllEphemeralDirectories()
        releaseScopedSources()
        clearSecrets()
        stage = .idle
    }

    func clearUnlockSecrets() {
        manualSecretKey = ""
        showSecretKey = false
        scannedKeys.removeAll()
        manualKeyText = ""
        if var bytes = recoveredSecretBytes {
            ShamirSecretSharing.zeroize(&bytes)
        }
        recoveredSecretBytes = nil
        recoveredSecretKey = nil
        recoveredPublicKey = nil
        showRecoveredSecretKey = false
    }

    func clearSecrets() {
        clearUnlockSecrets()
        inheritanceNoteText = ""
        inheritanceNoteFilename = "secret-note.txt"
    }

    func addCustomHolder(circle: HolderCircle) {
        customHolders.append(KeyHolder(id: nextHolderId, name: "", circle: circle))
        nextHolderId += 1
    }

    func removeCustomHolder(id: Int) {
        customHolders.removeAll { $0.id == id }
    }

    func updateHolderName(id: Int, name: String) {
        guard let idx = customHolders.firstIndex(where: { $0.id == id }) else { return }
        customHolders[idx] = KeyHolder(id: id, name: name, circle: customHolders[idx].circle)
    }

    func updateHolderCircle(id: Int, circle: HolderCircle) {
        guard let idx = customHolders.firstIndex(where: { $0.id == id }) else { return }
        customHolders[idx] = KeyHolder(id: id, name: customHolders[idx].name, circle: circle)
    }

    func clearSetupManifest() {
        resetToStart()
    }

    func enableStandaloneCustomMode() {
        if isWorking || hasUndistributedKeys {
            errorMessage = isWorking
                ? "Please wait for the current vault operation to finish first."
                : "You still have undistributed Key PDFs open. Finish sharing or destroy them before switching modes."
            return
        }
        if hasInheritanceNoteDraft {
            pendingNoteDiscardAction = .enableStandalone
            return
        }
        performEnableStandaloneCustomMode()
    }

    private func performEnableStandaloneCustomMode() {
        clearSecrets()
        inheritanceInputMode = .files
        if case .lockingReady(let input) = stage, input.isPrivateNote {
            stage = .idle
        }
        standaloneCustomMode = true
        setupManifest = nil
        activeProcess = .lock
        errorMessage = nil
    }

    func openBatonKeysSetupInBrowser() {
        if let url = URL(string: "https://batonkeys.com/sets/new/baton-lock") {
            NSWorkspace.shared.open(url)
        }
    }

    func openBatonKeysUpload(setId: String, publicKey: String) {
        var comps = URLComponents(string: "https://batonkeys.com/sets/new/baton-lock")
        comps?.queryItems = [
            URLQueryItem(name: "resume", value: setId),
            URLQueryItem(name: "pk", value: publicKey),
        ]
        if let url = comps?.url {
            NSWorkspace.shared.open(url)
        }
    }

    func openBatonKeysUpdate(setId: String) {
        let encoded = setId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? setId
        if let url = URL(string: "https://batonkeys.com/sets/\(encoded)/update?stage=upload") {
            NSWorkspace.shared.open(url)
        }
    }

    func returnToBatonKeys(setId: String) {
        let encoded = setId.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? setId
        if let url = URL(string: "https://batonkeys.com/sets/new/baton-lock?resume=\(encoded)") {
            NSWorkspace.shared.open(url)
        }
    }

    func quitApp() {
        cleanupOnQuit()
        NSApp.terminate(nil)
    }

    func confirmUpload(setId incomingSetId: String? = nil) {
        guard case .vaultCreatedDone(var result) = stage else {
            if let incomingSetId {
                setError(
                    "Baton Keys confirmed upload for Set \(incomingSetId), but no sealed vault is currently waiting in Baton Lock. If you closed Baton Lock after sealing, return to batonkeys.com to cancel that draft and start a fresh setup.",
                    action: .openBatonKeys
                )
            }
            return
        }
        if let incomingSetId, incomingSetId != result.setId {
            setError(
                "Upload confirmation is for Set \(incomingSetId), which doesn’t match the vault open here (Set \(result.setId)). Check that you uploaded the matching .zip.age file on batonkeys.com, or cancel and start over.",
                action: .openBatonKeys
            )
            return
        }
        let wasConfirmed = result.uploadConfirmed
        result.uploadConfirmed = true
        if !wasConfirmed {
            distributionBriefingAcknowledged = false
        }
        activeKeyIndex = result.keyFiles.firstIndex(where: { !$0.destroyed }) ?? 0
        sentKeyChecked = false
        chatDeletedChecked = false
        clearError()
        stage = .vaultCreatedDone(result)
        NSApp.activate(ignoringOtherApps: true)
    }

    func selectKeyHolder(index: Int) {
        guard case .vaultCreatedDone(let result) = stage,
              result.keyFiles.indices.contains(index) else { return }
        activeKeyIndex = index
        sentKeyChecked = false
        chatDeletedChecked = false
    }

    func destroyCurrentKeyAndAdvance() {
        guard case .vaultCreatedDone(var result) = stage,
              result.keyFiles.indices.contains(activeKeyIndex) else { return }
        if !result.keyFiles[activeKeyIndex].destroyed {
            Self.zeroAndUnlink(result.keyFiles[activeKeyIndex].url)
            result.keyFiles[activeKeyIndex].destroyed = true
        }
        sentKeyChecked = false
        chatDeletedChecked = false

        let nextAfter = result.keyFiles.indices.first(where: { $0 > activeKeyIndex && !result.keyFiles[$0].destroyed })
        let nextAny = result.keyFiles.indices.first(where: { !result.keyFiles[$0].destroyed })

        if let next = nextAfter ?? nextAny {
            activeKeyIndex = next
            stage = .vaultCreatedDone(result)
        } else {
            try? FileManager.default.removeItem(at: result.ephemeralDir)
            ephemeralDirs.removeAll { $0 == result.ephemeralDir }
            setupManifest = nil
            standaloneCustomMode = false
            stage = .keysDistributedDone(setId: result.setId)
        }
    }

    func advanceToNextUndestroyedKey() {
        guard case .vaultCreatedDone(let result) = stage else { return }
        sentKeyChecked = false
        chatDeletedChecked = false
        let nextAfter = result.keyFiles.indices.first(where: { $0 > activeKeyIndex && !result.keyFiles[$0].destroyed })
        let nextAny = result.keyFiles.indices.first(where: { !result.keyFiles[$0].destroyed })
        if let next = nextAfter ?? nextAny {
            activeKeyIndex = next
        } else {
            try? FileManager.default.removeItem(at: result.ephemeralDir)
            ephemeralDirs.removeAll { $0 == result.ephemeralDir }
            setupManifest = nil
            standaloneCustomMode = false
            stage = .keysDistributedDone(setId: result.setId)
        }
    }

    private func retainScopedSources(_ urls: [URL]) {
        for url in urls {
            if url.startAccessingSecurityScopedResource() {
                scopedSourceURLs.append(url)
            }
        }
    }

    private func releaseScopedSources() {
        for url in scopedSourceURLs {
            url.stopAccessingSecurityScopedResource()
        }
        scopedSourceURLs.removeAll()
    }

    // MARK: - Ephemeral File Destruction (Zero-overwrite + Unlink, bypassing Trash)

    nonisolated static func zeroAndUnlink(_ url: URL) {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { return }
        if let attrs = try? fm.attributesOfItem(atPath: url.path),
           let size = (attrs[.size] as? NSNumber)?.intValue,
           size > 0,
           let fh = try? FileHandle(forWritingTo: url) {
            let chunk = Data(repeating: 0, count: min(size, 65_536))
            var remaining = size
            try? fh.seek(toOffset: 0)
            while remaining > 0 {
                let n = min(remaining, chunk.count)
                try? fh.write(contentsOf: n == chunk.count ? chunk : Data(repeating: 0, count: n))
                remaining -= n
            }
            try? fh.synchronize()
            try? fh.close()
        }
        try? fm.removeItem(at: url)
    }

    private func destroyAllEphemeralDirectories() {
        let fm = FileManager.default
        for dir in ephemeralDirs {
            if let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
                for f in items { Self.zeroAndUnlink(f) }
            }
            try? fm.removeItem(at: dir)
        }
        ephemeralDirs.removeAll()
    }

    func printKeyPDF(_ url: URL) {
        guard let doc = PDFDocument(url: url),
              let op = doc.printOperation(for: .shared, scalingMode: .pageScaleToFit, autoRotate: true) else {
            setError("Could not open the print dialog for \(url.lastPathComponent). You can still drag or share the Key PDF and print it from Preview.")
            return
        }
        op.showsPrintPanel = true
        op.showsProgressPanel = true
        op.run()
    }

    // MARK: - Smart File Ingestion

    var isWorking: Bool {
        if case .working = stage { return true }
        return false
    }

    var hasUndistributedKeys: Bool {
        if case .vaultCreatedDone(let result) = stage {
            return result.keyFiles.contains { !$0.destroyed }
        }
        return false
    }

    func handleIncoming(urls: [URL]) {
        if let personalUploaded = urls.first(where: { $0.scheme?.lowercased() == "batonlock" && $0.host?.lowercased() == "personal-uploaded" }) {
            if let cb = BatonSetupManifest.parsePersonalUploadedCallback(from: personalUploaded) {
                _ = personal.confirmHostedUpload(setId: cb.setId, handoffId: cb.handoffId)
            }
            return
        }

        if let uploadedLink = urls.first(where: { $0.scheme?.lowercased() == "batonlock" && $0.host?.lowercased() == "uploaded" }) {
            if let confirmedId = BatonSetupManifest.parseUploadedSetId(from: uploadedLink) {
                confirmUpload(setId: confirmedId)
            } else {
                setError(
                    "That Baton Keys confirmation link couldn’t be read. Return to batonkeys.com and click Open Step 4 in Baton Lock again.",
                    action: .openBatonKeys
                )
            }
            return
        }

        if let setupLink = urls.first(where: { $0.scheme?.lowercased() == "batonlock" }) {
            if isWorking || hasUndistributedKeys {
                setError(isWorking
                    ? "Please wait for the current vault operation to finish before starting another setup."
                    : "You still have undistributed Key PDFs open. Finish sharing or destroy them before starting another setup.")
                NSApp.activate(ignoringOtherApps: true)
                return
            }
            do {
                let manifest = try BatonSetupManifest.load(fromSetupURL: setupLink)
                destroyAllEphemeralDirectories()
                clearInheritanceNoteBeforeManifestLoad()
                if manifest.isPersonal {
                    personal.loadPersonalManifest(manifest)
                    NSApp.activate(ignoringOtherApps: true)
                    return
                }
                setupManifest = manifest
                inheritanceFlowSelected = true
                standaloneCustomMode = false
                activeProcess = .lock
                clearError()
                if case .unlockingReady = stage { stage = .idle }
                if case .vaultCreatedDone = stage { stage = .idle }
                if case .vaultUpdatedDone = stage { stage = .idle }
                NSApp.activate(ignoringOtherApps: true)
            } catch {
                setError(from: error, defaultAction: .openBatonKeys)
                NSApp.activate(ignoringOtherApps: true)
            }
        }

        let fileURLs = urls.filter { $0.isFileURL }
        guard !fileURLs.isEmpty else { return }
        if isWorking || hasUndistributedKeys {
            errorMessage = isWorking
                ? "Please wait for the current vault operation to finish before dropping new files."
                : "You still have undistributed Key PDFs open. Finish sharing or destroy them before dropping new files."
            return
        }
        errorMessage = nil
        retainScopedSources(fileURLs)

        let setupURLs = fileURLs.filter { $0.pathExtension.lowercased() == "batonsetup" }
        let ageURLs = fileURLs.filter { isRegularFile($0) && $0.pathExtension.lowercased() == "age" }
        let keyCandidateURLs = fileURLs.filter { isRegularFile($0) && Self.keyFileExtensions.contains($0.pathExtension.lowercased()) }
        let otherURLs = fileURLs.filter { !setupURLs.contains($0) && !ageURLs.contains($0) && !keyCandidateURLs.contains($0) }

        // 1. .batonsetup manifest dropped
        if let setupURL = setupURLs.first {
            do {
                let manifest = try BatonSetupManifest.load(from: setupURL)
                clearInheritanceNoteBeforeManifestLoad()
                if manifest.isPersonal {
                    personal.loadPersonalManifest(manifest)
                    return
                }
                setupManifest = manifest
                inheritanceFlowSelected = true
                standaloneCustomMode = false
                activeProcess = .lock
                clearError()
            } catch {
                setError(from: error, defaultAction: .openBatonKeys)
                return
            }
            if otherURLs.isEmpty && keyCandidateURLs.isEmpty && ageURLs.isEmpty {
                return
            }
        }

        // 1b. Active Personal Vault Step 2 -> attach dropped files/folders
        if personal.isActive, case .configure = personal.stage, personal.configureStep == 2 {
            personal.setSelectedFiles(from: fileURLs)
            return
        }

        // 2. Already in Open Vault -> attach .zip.age or add keys
        if case .unlockingReady(let existingSummary) = stage {
            var currentSummary = existingSummary
            if let ageFile = ageURLs.first {
                do {
                    let s = try Self.inspectVaultFile(at: ageFile)
                    currentSummary = s
                    stage = .unlockingReady(s)
                } catch {
                    errorMessage = error.localizedDescription
                    return
                }
            }
            if !keyCandidateURLs.isEmpty {
                unlockMethod = .recoveryKeys
                ingestKeyFiles(keyCandidateURLs)
                return
            }
            if currentSummary != nil && ageURLs.count == fileURLs.count {
                return
            }
        }

        // 3. Single .zip.age dropped -> Open Vault!
        if ageURLs.count == 1 && otherURLs.isEmpty && setupURLs.isEmpty {
            inspectForUnlock(url: ageURLs[0], initialKeyFiles: keyCandidateURLs)
            return
        }

        // 4. Only PDFs/images dropped -> scan for DMS3 recovery keys first
        if !keyCandidateURLs.isEmpty && otherURLs.isEmpty && ageURLs.isEmpty && setupURLs.isEmpty {
            var extracted: [(URL, [String])] = []
            for url in keyCandidateURLs {
                if let payloads = try? KeyCardScanner.scanFile(at: url), !payloads.isEmpty {
                    extracted.append((url, payloads))
                }
            }
            if !extracted.isEmpty {
                destroyAllEphemeralDirectories()
                clearSecrets()
                activeProcess = .open
                unlockMethod = .recoveryKeys
                stage = .unlockingReady(nil)
                for (url, payloads) in extracted {
                    for p in payloads {
                        addKeyPayload(p, label: url.lastPathComponent)
                    }
                }
                return
            }
        }

        // 5. Otherwise -> Seal Vault!
        let lockTargets = fileURLs.filter { $0.pathExtension.lowercased() != "batonsetup" }
        if !lockTargets.isEmpty {
            activeProcess = .lock
            prepareForLock(urls: lockTargets)
        }
    }

    private func isRegularFile(_ url: URL) -> Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && !isDir.boolValue
    }

    private static let keyFileExtensions: Set<String> = ["pdf", "png", "jpg", "jpeg", "heic", "webp", "tiff"]

    private static func inspectVaultFile(at url: URL) throws -> VaultFileSummary {
        let info = try AgeCrypto.inspectEncryptedFile(at: url)
        return VaultFileSummary(url: url, archiveSize: info.fileSize, recipientCount: info.recipientCount)
    }

    // MARK: - Open Panels

    func chooseItemsToLock() {
        if isWorking || hasUndistributedKeys {
            errorMessage = isWorking
                ? "Please wait for the current vault operation to finish first."
                : "You still have undistributed Key PDFs open. Finish sharing or destroy them before starting a new vault."
            return
        }
        let panel = NSOpenPanel()
        panel.title = isUpdateMode ? "Choose Updated Folder or Files" : "Choose Folder or Files to Seal"
        panel.prompt = "Select"
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        if panel.runModal() == .OK, !panel.urls.isEmpty {
            guard !isWorking && !hasUndistributedKeys else { return }
            retainScopedSources(panel.urls)
            activeProcess = .lock
            prepareForLock(urls: panel.urls)
        }
    }

    func chooseSetupManifest() {
        if isWorking || hasUndistributedKeys {
            errorMessage = isWorking
                ? "Please wait for the current vault operation to finish first."
                : "You still have undistributed Key PDFs open. Finish sharing or destroy them before loading another setup."
            return
        }
        let panel = NSOpenPanel()
        panel.title = "Choose .batonsetup File from Baton Keys"
        panel.prompt = "Load"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            guard !isWorking && !hasUndistributedKeys else { return }
            retainScopedSources([url])
            do {
                let loaded = try BatonSetupManifest.load(from: url)
                clearInheritanceNoteBeforeManifestLoad()
                if loaded.isPersonal {
                    personal.loadPersonalManifest(loaded)
                    return
                }
                setupManifest = loaded
                inheritanceFlowSelected = true
                standaloneCustomMode = false
                activeProcess = .lock
                clearError()
            } catch {
                setError(from: error, defaultAction: .openBatonKeys)
            }
        }
    }

    func chooseArchiveToUnlock() {
        if isWorking || hasUndistributedKeys {
            errorMessage = isWorking
                ? "Please wait for the current vault operation to finish first."
                : "You still have undistributed Key PDFs open. Finish sharing or destroy them before opening a vault."
            return
        }
        let panel = NSOpenPanel()
        panel.title = "Open Encrypted Vault (.zip.age)"
        panel.prompt = "Open"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            guard !isWorking && !hasUndistributedKeys else { return }
            retainScopedSources([url])
            if case .unlockingReady = stage {
                do {
                    let s = try Self.inspectVaultFile(at: url)
                    activeProcess = .open
                    stage = .unlockingReady(s)
                    errorMessage = nil
                } catch {
                    errorMessage = error.localizedDescription
                }
            } else {
                inspectForUnlock(url: url, initialKeyFiles: [])
            }
        }
    }

    func chooseKeyFiles() {
        if isWorking || hasUndistributedKeys {
            errorMessage = isWorking
                ? "Please wait for the current vault operation to finish first."
                : "You still have undistributed Key PDFs open. Finish sharing or destroy them before unlocking another vault."
            return
        }
        let panel = NSOpenPanel()
        panel.title = "Choose Recovery Key PDFs or Photos"
        panel.prompt = "Add Keys"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.pdf, .png, .jpeg, .heic]
        if panel.runModal() == .OK, !panel.urls.isEmpty {
            guard !isWorking && !hasUndistributedKeys else { return }
            retainScopedSources(panel.urls)
            activeProcess = .open
            if case .idle = stage {
                clearSecrets()
                unlockMethod = .recoveryKeys
                stage = .unlockingReady(nil)
            }
            ingestKeyFiles(panel.urls)
        }
    }

    private func prepareForLock(urls: [URL]) {
        destroyAllEphemeralDirectories()
        errorMessage = nil
        clearUnlockSecrets()
        do {
            let selection = try ZipArchiveWriter.prepare(urls: urls)
            stage = .lockingReady(.files(selection))
        } catch {
            errorMessage = error.localizedDescription
            stage = .idle
        }
    }

    func prepareNoteForLock() {
        guard canProceedWithInheritanceNote else { return }
        if isWorking || hasUndistributedKeys {
            errorMessage = isWorking
                ? "Please wait for the current vault operation to finish first."
                : "You still have undistributed Key PDFs open. Finish sharing or destroy them before starting a new vault."
            return
        }
        destroyAllEphemeralDirectories()
        releaseScopedSources()
        clearUnlockSecrets()
        errorMessage = nil
        let cleanName = ZipArchiveWriter.sanitizeNoteFilename(inheritanceNoteFilename)
        stage = .lockingReady(.privateNote(text: inheritanceNoteText, filename: cleanName))
    }

    func startUpdatingVaultWithCurrentNote() {
        guard canProceedWithInheritanceNote else { return }
        guard let manifest = setupManifest,
              manifest.mode == .update,
              let publicKey = manifest.publicKey,
              AgeCrypto.isValidPublicKey(publicKey) else {
            setError(
                "This update setup is missing a valid vault public key. Download a fresh update setup from batonkeys.com and try again.",
                action: .openBatonKeys
            )
            return
        }
        let cleanName = ZipArchiveWriter.sanitizeNoteFilename(inheritanceNoteFilename)
        startUpdatingVault(
            input: .privateNote(text: inheritanceNoteText, filename: cleanName),
            setId: manifest.setId,
            publicKey: publicKey,
            returnStageOnCancel: .idle
        )
    }

    private func inspectForUnlock(url: URL, initialKeyFiles: [URL]) {
        do {
            let summary = try Self.inspectVaultFile(at: url)
            destroyAllEphemeralDirectories()
            errorMessage = nil
            clearSecrets()
            activeProcess = .open
            unlockMethod = .recoveryKeys
            stage = .unlockingReady(summary)
            if !initialKeyFiles.isEmpty {
                ingestKeyFiles(initialKeyFiles)
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // MARK: - Recovery Key Ingestion

    func ingestKeyFiles(_ urls: [URL]) {
        errorMessage = nil
        for url in urls {
            do {
                let payloads = try KeyCardScanner.scanFile(at: url)
                for p in payloads {
                    addKeyPayload(p, label: url.lastPathComponent)
                }
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    func addManualKeyText() {
        let raw = manualKeyText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return }
        if addKeyPayload(raw, label: "Typed key #\(scannedKeys.count + 1)") {
            manualKeyText = ""
        }
    }

    @discardableResult
    private func addKeyPayload(_ raw: String, label: String) -> Bool {
        errorMessage = nil
        do {
            let decoded = try BatonCardPayload.decodeCard(raw)
            let normalized = BatonCardPayload.normalize(raw)
            if scannedKeys.contains(where: { $0.payload == normalized }) {
                return true
            }
            let candidatePayloads = scannedKeys.map(\.payload) + [normalized]
            let combined = try BatonCardPayload.combineCards(candidatePayloads)
            scannedKeys.append(ScannedKeyItem(
                label: label,
                setId: decoded.setId,
                threshold: decoded.threshold,
                shareCount: decoded.shares.count,
                payload: normalized
            ))
            recoveredSecretBytes = combined.secretBytes
            recoveredSecretKey = combined.secretKey
            recoveredPublicKey = combined.publicKey
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    func removeScannedKey(id: UUID) {
        scannedKeys.removeAll { $0.id == id }
        errorMessage = nil
        if var bytes = recoveredSecretBytes { ShamirSecretSharing.zeroize(&bytes) }
        recoveredSecretBytes = nil
        recoveredSecretKey = nil
        recoveredPublicKey = nil
        if !scannedKeys.isEmpty,
           let combined = try? BatonCardPayload.combineCards(scannedKeys.map(\.payload)) {
            recoveredSecretBytes = combined.secretBytes
            recoveredSecretKey = combined.secretKey
            recoveredPublicKey = combined.publicKey
        }
    }

    // MARK: - Seal Vault (.zip.age) + Make DMS3 Keys (or Update Vault with saved publicKey)

    private func suggestedArchiveName(for input: VaultLockInput) -> String {
        switch input {
        case .files(let selection):
            return selection.suggestedArchiveName
        case .privateNote:
            if let manifest = setupManifest {
                return "\(manifest.createdDate)-batonkeys-vault-\(manifest.setId).zip.age"
            }
            return "batonkeys-note-\(Self.todayISO()).zip.age"
        }
    }

    func startCreatingVaultAndKeys() {
        guard case .lockingReady(let input) = stage, canCreateVaultAndKeys else { return }

        if let manifest = setupManifest, manifest.mode == .update, let publicKey = manifest.publicKey {
            startUpdatingVault(input: input, setId: manifest.setId, publicKey: publicKey, returnStageOnCancel: .lockingReady(input))
            return
        }

        let panel = NSSavePanel()
        panel.title = "Save Encrypted Vault (.zip.age)"
        panel.prompt = "Seal & Make Keys"
        panel.nameFieldStringValue = suggestedArchiveName(for: input)
        panel.allowedContentTypes = [.data]
        panel.canCreateDirectories = true

        guard panel.runModal() == .OK, let archiveURL = panel.url else { return }

        let setId = setupManifest?.setId ?? BatonCardPayload.randomSetId()
        let createdDate = setupManifest?.createdDate ?? Self.todayISO()
        let owner = (setupManifest?.ownerName ?? ownerName).trimmingCharacters(in: .whitespacesAndNewlines)
        let backupRaw = (setupManifest?.backupContactName ?? backupContactName).trimmingCharacters(in: .whitespacesAndNewlines)
        let backup: String? = backupRaw.isEmpty ? nil : backupRaw
        let holders = activeHolders
        let totalFiles = input.fileCount

        let ephemeralDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("BatonKeys-\(UUID().uuidString)", isDirectory: true)
        let tempZipURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("baton-plain-\(UUID().uuidString).zip")

        errorMessage = nil
        stage = .working(
            mode: .creatingVault,
            fraction: 0,
            currentFile: input.isPrivateNote ? "Encrypting Private Note in memory…" : "Packing folder into standard .zip…",
            filesDone: 0,
            totalFiles: totalFiles
        )

        let opId = UUID()
        activeOperationId = opId
        let model = self
        let lastUI = OSAllocatedUnfairLock<UInt64>(initialState: 0)
        activeTask = Task.detached(priority: .userInitiated) {
            let scoped = archiveURL.startAccessingSecurityScopedResource()
            defer { if scoped { archiveURL.stopAccessingSecurityScopedResource() } }
            let fm = FileManager.default
            var completed = false
            defer {
                Self.zeroAndUnlink(tempZipURL)
                if !completed {
                    if let items = try? fm.contentsOfDirectory(at: ephemeralDir, includingPropertiesForKeys: nil) {
                        for f in items { Self.zeroAndUnlink(f) }
                    }
                    try? fm.removeItem(at: ephemeralDir)
                }
            }
            do {
                try Task.checkCancellation()
                try fm.createDirectory(at: ephemeralDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])

                // 1. Generate fresh X25519/ML-KEM keypair in memory (private key never displayed or copied).
                let kp = try AgeCrypto.generateKeypair()
                var secretBytes = kp.secretBytes
                defer { ShamirSecretSharing.zeroize(&secretBytes) }

                // 2–3. Pack & encrypt -> staged .zip.age inside sandbox temporaryDirectory
                // (never write sibling files next to NSSavePanel's archiveURL in App Sandbox;
                // publish to archiveURL ONLY after self-test and all Key PDFs succeed!).
                let stagedArchiveURL = fm.temporaryDirectory
                    .appendingPathComponent(".baton-staged-\(UUID().uuidString).zip.age")
                defer {
                    try? fm.removeItem(at: stagedArchiveURL)
                }

                let sealedBytes: UInt64
                let sealedFileCount: Int

                switch input {
                case .privateNote(let noteText, let noteFilename):
                    // Zero-disk plaintext path: UTF-8 -> in-memory ZIP -> in-memory age encrypt -> write ciphertext only.
                    try Task.checkCancellation()
                    var noteData = Data(noteText.utf8)
                    defer { AgeCrypto.zeroizeData(&noteData) }
                    guard !noteData.isEmpty, noteData.count <= BatonZipLimits.maxPrivateNoteBytes else {
                        throw ZipWriteError.ioError("Private note must be between 1 byte and 256 KiB.")
                    }
                    let cleanName = ZipArchiveWriter.sanitizeNoteFilename(noteFilename)
                    var plainZip = try ZipArchiveWriter.writePlainInMemory(entries: [(name: cleanName, data: noteData)])
                    defer { AgeCrypto.zeroizeData(&plainZip) }
                    try Task.checkCancellation()
                    let sealedData = try AgeCrypto.encrypt(plainZip, recipientPublicKey: kp.publicKey)
                    AgeCrypto.zeroizeData(&plainZip)
                    AgeCrypto.zeroizeData(&noteData)
                    try Task.checkCancellation()
                    try sealedData.write(to: stagedArchiveURL, options: .atomic)
                    sealedBytes = UInt64(sealedData.count)
                    sealedFileCount = 1

                case .files(let selection):
                    let plainResult = try ZipArchiveWriter.writePlain(
                        selection: selection,
                        to: tempZipURL,
                        onProgress: { progress in
                            let now = DispatchTime.now().uptimeNanoseconds
                            let isFinal = progress.filesCompleted == progress.totalFiles
                            let shouldEmit = lastUI.withLock { prev -> Bool in
                                if isFinal || now &- prev >= 50_000_000 {
                                    prev = now
                                    return true
                                }
                                return false
                            }
                            if shouldEmit {
                                Task { @MainActor in
                                    guard model.activeOperationId == opId else { return }
                                    model.stage = .working(
                                        mode: .creatingVault,
                                        fraction: progress.fraction * 0.55,
                                        currentFile: progress.currentFile,
                                        filesDone: progress.filesCompleted,
                                        totalFiles: progress.totalFiles
                                    )
                                }
                            }
                        }
                    )

                    try Task.checkCancellation()
                    await MainActor.run {
                        guard model.activeOperationId == opId else { return }
                        model.stage = .working(
                            mode: .creatingVault,
                            fraction: 0.60,
                            currentFile: "Encrypting vault…",
                            filesDone: selection.items.count,
                            totalFiles: selection.items.count
                        )
                    }

                    try AgeCrypto.encryptFile(
                        inputURL: tempZipURL,
                        outputURL: stagedArchiveURL,
                        recipientPublicKey: kp.publicKey,
                        progress: { frac in
                            guard !Task.isCancelled else { return }
                            let now = DispatchTime.now().uptimeNanoseconds
                            let shouldEmit = lastUI.withLock { prev -> Bool in
                                if frac >= 1.0 || now &- prev >= 50_000_000 {
                                    prev = now
                                    return true
                                }
                                return false
                            }
                            if shouldEmit {
                                Task { @MainActor in
                                    guard model.activeOperationId == opId else { return }
                                    model.stage = .working(
                                        mode: .creatingVault,
                                        fraction: 0.55 + frac * 0.30,
                                        currentFile: "Encrypting vault…",
                                        filesDone: selection.items.count,
                                        totalFiles: selection.items.count
                                    )
                                }
                            }
                        }
                    )
                    let sealedAttrs = try FileManager.default.attributesOfItem(atPath: stagedArchiveURL.path)
                    sealedBytes = (sealedAttrs[.size] as? NSNumber)?.uint64Value ?? 0
                    sealedFileCount = plainResult.fileCount
                    Self.zeroAndUnlink(tempZipURL)
                }

                // 4. Split private key into DMS3 Shamir shares & run full quorum self-test.
                try Task.checkCancellation()
                await MainActor.run {
                    guard model.activeOperationId == opId else { return }
                    model.stage = .working(
                        mode: .creatingVault,
                        fraction: 0.88,
                        currentFile: "Self-testing recovery key quorums…",
                        filesDone: totalFiles,
                        totalFiles: totalFiles
                    )
                }

                let keySet = try BatonKeyGenerator.generateKeySet(
                    secretBytes: secretBytes,
                    publicKey: kp.publicKey,
                    setId: setId,
                    createdDate: createdDate,
                    holders: holders
                )
                ShamirSecretSharing.zeroize(&secretBytes)

                // 5. Render ephemeral A4 Key PDFs inside private sandbox temp dir (mode 0600).
                try Task.checkCancellation()
                await MainActor.run {
                    guard model.activeOperationId == opId else { return }
                    model.stage = .working(
                        mode: .creatingVault,
                        fraction: 0.95,
                        currentFile: "Generating ephemeral recovery key PDFs…",
                        filesDone: totalFiles,
                        totalFiles: totalFiles
                    )
                }

                var keyFiles: [EphemeralKeyFile] = []
                for k in keySet.keys {
                    if Task.isCancelled { throw CancellationError() }
                    let pdfData = try KeyCardPDF.render(
                        holderName: k.holder.name,
                        setId: keySet.setId,
                        createdDate: keySet.createdDate,
                        ownerName: owner,
                        backupContactName: backup,
                        payload: k.payload,
                        holderCircle: k.holder.circle,
                        holderEmail: k.holder.email
                    )
                    let pdfURL = Self.uniqueFileURL(in: ephemeralDir, filename: k.pdfFilename)
                    guard fm.createFile(atPath: pdfURL.path, contents: pdfData, attributes: [.posixPermissions: 0o600]) else {
                        throw ZipWriteError.ioError("Could not create ephemeral key PDF.")
                    }
                    keyFiles.append(EphemeralKeyFile(
                        id: UUID(),
                        holderName: k.holder.name,
                        circle: k.holder.circle,
                        filename: pdfURL.lastPathComponent,
                        url: pdfURL,
                        destroyed: false
                    ))
                }

                // 6. All recovery PDFs and quorum self-tests succeeded — claim exclusive publish
                // ownership on MainActor, then copy off the main thread so large vaults never freeze UI.
                let finalResult = VaultCreatedResult(
                    archiveURL: archiveURL,
                    archiveSize: sealedBytes,
                    fileCount: sealedFileCount,
                    setId: keySet.setId,
                    publicKey: kp.publicKey,
                    testedGroups: keySet.testedGroups,
                    ephemeralDir: ephemeralDir,
                    keyFiles: keyFiles
                )
                let canPublish = await MainActor.run { () -> Bool in
                    guard model.activeOperationId == opId, !Task.isCancelled else { return false }
                    model.isPublishing = true
                    return true
                }
                guard canPublish else { return }
                try AgeCrypto.publishStagedFile(from: stagedArchiveURL, to: archiveURL)
                completed = true
                await MainActor.run {
                    model.isPublishing = false
                    model.activeOperationId = nil
                    model.pendingNoteDiscardAction = nil
                    model.ephemeralDirs.append(ephemeralDir)
                    model.releaseScopedSources()
                    model.clearSecrets()
                    model.stage = .vaultCreatedDone(finalResult)
                }
            } catch is CancellationError {
                await MainActor.run {
                    guard model.activeOperationId == opId else { return }
                    model.isPublishing = false
                    model.activeOperationId = nil
                    model.stage = .lockingReady(input)
                }
            } catch ZipWriteError.cancelled {
                await MainActor.run {
                    guard model.activeOperationId == opId else { return }
                    model.isPublishing = false
                    model.activeOperationId = nil
                    model.stage = .lockingReady(input)
                }
            } catch {
                await MainActor.run {
                    guard model.activeOperationId == opId else { return }
                    model.isPublishing = false
                    model.activeOperationId = nil
                    model.errorMessage = error.localizedDescription
                    model.stage = .lockingReady(input)
                }
            }
        }
    }

    private func startUpdatingVault(
        input: VaultLockInput,
        setId: String,
        publicKey: String,
        returnStageOnCancel: VaultStage
    ) {
        let panel = NSSavePanel()
        panel.title = "Save Updated Vault (.zip.age)"
        panel.prompt = "Seal Updated Vault"
        panel.nameFieldStringValue = suggestedArchiveName(for: input)
        panel.allowedContentTypes = [.data]
        panel.canCreateDirectories = true

        guard panel.runModal() == .OK, let archiveURL = panel.url else { return }

        let tempZipURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("baton-update-\(UUID().uuidString).zip")
        let totalFiles = input.fileCount

        errorMessage = nil
        stage = .working(
            mode: .updatingVault,
            fraction: 0,
            currentFile: input.isPrivateNote ? "Encrypting updated Private Note in memory…" : "Packing updated folder into .zip…",
            filesDone: 0,
            totalFiles: totalFiles
        )

        let opId = UUID()
        activeOperationId = opId
        let model = self
        let lastUI = OSAllocatedUnfairLock<UInt64>(initialState: 0)
        activeTask = Task.detached(priority: .userInitiated) {
            let scoped = archiveURL.startAccessingSecurityScopedResource()
            let fm = FileManager.default
            let stagedArchiveURL = fm.temporaryDirectory
                .appendingPathComponent(".baton-update-staged-\(UUID().uuidString).zip.age")
            defer {
                if scoped { archiveURL.stopAccessingSecurityScopedResource() }
                Self.zeroAndUnlink(tempZipURL)
                try? fm.removeItem(at: stagedArchiveURL)
            }
            do {
                try Task.checkCancellation()
                let sealedBytes: UInt64
                let sealedFileCount: Int

                switch input {
                case .privateNote(let noteText, let noteFilename):
                    try Task.checkCancellation()
                    var noteData = Data(noteText.utf8)
                    defer { AgeCrypto.zeroizeData(&noteData) }
                    guard !noteData.isEmpty, noteData.count <= BatonZipLimits.maxPrivateNoteBytes else {
                        throw ZipWriteError.ioError("Private note must be between 1 byte and 256 KiB.")
                    }
                    let cleanName = ZipArchiveWriter.sanitizeNoteFilename(noteFilename)
                    var plainZip = try ZipArchiveWriter.writePlainInMemory(entries: [(name: cleanName, data: noteData)])
                    defer { AgeCrypto.zeroizeData(&plainZip) }
                    try Task.checkCancellation()
                    let sealedData = try AgeCrypto.encrypt(plainZip, recipientPublicKey: publicKey)
                    AgeCrypto.zeroizeData(&plainZip)
                    AgeCrypto.zeroizeData(&noteData)
                    try Task.checkCancellation()
                    try sealedData.write(to: stagedArchiveURL, options: .atomic)
                    sealedBytes = UInt64(sealedData.count)
                    sealedFileCount = 1

                case .files(let selection):
                    let plainResult = try ZipArchiveWriter.writePlain(
                        selection: selection,
                        to: tempZipURL,
                        onProgress: { progress in
                            let now = DispatchTime.now().uptimeNanoseconds
                            let isFinal = progress.filesCompleted == progress.totalFiles
                            let shouldEmit = lastUI.withLock { prev -> Bool in
                                if isFinal || now &- prev >= 50_000_000 {
                                    prev = now
                                    return true
                                }
                                return false
                            }
                            if shouldEmit {
                                Task { @MainActor in
                                    guard model.activeOperationId == opId else { return }
                                    model.stage = .working(
                                        mode: .updatingVault,
                                        fraction: progress.fraction * 0.60,
                                        currentFile: progress.currentFile,
                                        filesDone: progress.filesCompleted,
                                        totalFiles: progress.totalFiles
                                    )
                                }
                            }
                        }
                    )

                    try Task.checkCancellation()
                    try AgeCrypto.encryptFile(
                        inputURL: tempZipURL,
                        outputURL: stagedArchiveURL,
                        recipientPublicKey: publicKey,
                        progress: { frac in
                            guard !Task.isCancelled else { return }
                            let now = DispatchTime.now().uptimeNanoseconds
                            let shouldEmit = lastUI.withLock { prev -> Bool in
                                if frac >= 1.0 || now &- prev >= 50_000_000 {
                                    prev = now
                                    return true
                                }
                                return false
                            }
                            if shouldEmit {
                                Task { @MainActor in
                                    guard model.activeOperationId == opId else { return }
                                    model.stage = .working(
                                        mode: .updatingVault,
                                        fraction: 0.60 + frac * 0.40,
                                        currentFile: "Encrypting updated vault…",
                                        filesDone: selection.items.count,
                                        totalFiles: selection.items.count
                                    )
                                }
                            }
                        }
                    )
                    let sealedAttrs = try FileManager.default.attributesOfItem(atPath: stagedArchiveURL.path)
                    sealedBytes = (sealedAttrs[.size] as? NSNumber)?.uint64Value ?? 0
                    sealedFileCount = plainResult.fileCount
                    Self.zeroAndUnlink(tempZipURL)
                }

                let result = VaultUpdatedResult(
                    setId: setId,
                    archiveURL: archiveURL,
                    archiveSize: sealedBytes,
                    fileCount: sealedFileCount
                )
                let canPublish = await MainActor.run { () -> Bool in
                    guard model.activeOperationId == opId, !Task.isCancelled else { return false }
                    model.isPublishing = true
                    return true
                }
                guard canPublish else { return }
                try AgeCrypto.publishStagedFile(from: stagedArchiveURL, to: archiveURL)
                await MainActor.run {
                    model.isPublishing = false
                    model.activeOperationId = nil
                    model.pendingNoteDiscardAction = nil
                    model.releaseScopedSources()
                    model.clearSecrets()
                    model.stage = .vaultUpdatedDone(result)
                }
            } catch is CancellationError {
                await MainActor.run {
                    guard model.activeOperationId == opId else { return }
                    model.isPublishing = false
                    model.activeOperationId = nil
                    model.stage = returnStageOnCancel
                }
            } catch ZipWriteError.cancelled {
                await MainActor.run {
                    guard model.activeOperationId == opId else { return }
                    model.isPublishing = false
                    model.activeOperationId = nil
                    model.stage = returnStageOnCancel
                }
            } catch {
                await MainActor.run {
                    guard model.activeOperationId == opId else { return }
                    model.isPublishing = false
                    model.activeOperationId = nil
                    model.errorMessage = error.localizedDescription
                    model.stage = returnStageOnCancel
                }
            }
        }
    }

    // MARK: - Unlock Execution (age v1 streaming decrypt -> plain ZIP extract)

    func startUnlocking() {
        guard case .unlockingReady(let maybeSummary) = stage, let summary = maybeSummary else { return }
        let secretBytes: [UInt8]
        switch unlockMethod {
        case .secretKey:
            let compact = manualSecretKey.components(separatedBy: .whitespacesAndNewlines).joined().uppercased()
            guard let decoded = try? AgeCrypto.decodeSecretKey(compact) else {
                setError("That doesn’t look like a valid decryption key (it should start with AGE-SECRET-KEY-PQ-1… or AGE-SECRET-KEY-1…). Double-check the characters or scan your trustees’ Key PDFs instead.")
                return
            }
            secretBytes = decoded
        case .recoveryKeys:
            guard let recovered = recoveredSecretBytes else { return }
            secretBytes = recovered
        }

        // True in-memory Private Note path (<= 1 MiB ciphertext): decrypt and inspect
        // strictly in RAM BEFORE prompting for a destination folder or touching disk.
        let inMemoryThresholdBytes: UInt64 = 1_048_576
        if summary.archiveSize <= inMemoryThresholdBytes {
            var localKey = secretBytes
            defer { ShamirSecretSharing.zeroize(&localKey) }
            do {
                let ctData = try Data(contentsOf: summary.url)
                var plainZip = try AgeCrypto.decrypt(ctData, secretBytes: localKey)
                defer { AgeCrypto.zeroizeData(&plainZip) }
                if let note = try ZipArchiveReader.extractSingleTextNoteInMemory(from: plainZip) {
                    AgeCrypto.zeroizeData(&plainZip)
                    ShamirSecretSharing.zeroize(&localKey)
                    releaseScopedSources()
                    clearSecrets()
                    errorMessage = nil
                    stage = .unlockedNoteDone(note, sourceArchiveURL: summary.url)
                    return
                }
            } catch {
                errorMessage = error.localizedDescription
                return
            }
        }

        let panel = NSOpenPanel()
        panel.title = "Choose Folder for Unlocked Files"
        panel.prompt = "Unlock Here"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = summary.url.deletingLastPathComponent()

        guard panel.runModal() == .OK, let chosenParent = panel.url else { return }

        var stem = summary.url.lastPathComponent
        if stem.lowercased().hasSuffix(".zip.age") {
            stem = String(stem.dropLast(8))
        } else if stem.lowercased().hasSuffix(".age") {
            stem = String(stem.dropLast(4))
        }
        let baseName = stem.isEmpty ? "Unlocked Vault" : stem
        let targetDir = uniqueDirectoryURL(in: chosenParent, baseName: baseName)
        let tempZipURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("baton-dec-\(UUID().uuidString).zip")

        errorMessage = nil
        stage = .working(
            mode: .unlocking,
            fraction: 0,
            currentFile: "Decrypting vault…",
            filesDone: 0,
            totalFiles: 1
        )

        let model = self
        let lastUI = OSAllocatedUnfairLock<UInt64>(initialState: 0)
        activeTask = Task.detached(priority: .userInitiated) {
            var localKey = secretBytes
            let parentScoped = chosenParent.startAccessingSecurityScopedResource()
            defer {
                ShamirSecretSharing.zeroize(&localKey)
                Self.zeroAndUnlink(tempZipURL)
                if parentScoped { chosenParent.stopAccessingSecurityScopedResource() }
            }
            do {
                try AgeCrypto.decryptFile(
                    inputURL: summary.url,
                    outputURL: tempZipURL,
                    secretBytes: localKey,
                    progress: { frac in
                        let now = DispatchTime.now().uptimeNanoseconds
                        let shouldEmit = lastUI.withLock { prev -> Bool in
                            if frac >= 1.0 || now &- prev >= 50_000_000 {
                                prev = now
                                return true
                            }
                            return false
                        }
                        if shouldEmit {
                            Task { @MainActor in
                                model.stage = .working(
                                    mode: .unlocking,
                                    fraction: frac * 0.50,
                                    currentFile: "Decrypting vault…",
                                    filesDone: 0,
                                    totalFiles: 1
                                )
                            }
                        }
                    }
                )
                ShamirSecretSharing.zeroize(&localKey)

                let result = try ZipArchiveReader.extractPlain(
                    url: tempZipURL,
                    to: targetDir,
                    onProgress: { progress in
                        let now = DispatchTime.now().uptimeNanoseconds
                        let isFinal = progress.filesCompleted == progress.totalFiles
                        let shouldEmit = lastUI.withLock { prev -> Bool in
                            if isFinal || now &- prev >= 50_000_000 {
                                prev = now
                                return true
                            }
                            return false
                        }
                        if shouldEmit {
                            Task { @MainActor in
                                model.stage = .working(
                                    mode: .unlocking,
                                    fraction: 0.50 + progress.fraction * 0.50,
                                    currentFile: progress.currentFile,
                                    filesDone: progress.filesCompleted,
                                    totalFiles: progress.totalFiles
                                )
                            }
                        }
                    }
                )
                await MainActor.run {
                    model.releaseScopedSources()
                    model.clearSecrets()
                    model.stage = .unlockedDone(result)
                }
            } catch ZipReadError.cancelled {
                await MainActor.run { model.stage = .unlockingReady(summary) }
            } catch {
                await MainActor.run {
                    model.errorMessage = error.localizedDescription
                    model.stage = .unlockingReady(summary)
                }
            }
        }
    }

    func saveUnlockedNoteToDisk(_ note: InMemoryNote) {
        let panel = NSSavePanel()
        panel.title = "Save Unlocked Note"
        panel.nameFieldStringValue = ZipArchiveWriter.sanitizeNoteFilename((note.filename as NSString).lastPathComponent)
        panel.allowedContentTypes = [.plainText]
        if panel.runModal() == .OK, let dst = panel.url {
            do {
                try Data(note.text.utf8).write(to: dst, options: .atomic)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    // MARK: - Finder actions

    func revealInFinder(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    func openInFinder(_ url: URL) {
        NSWorkspace.shared.open(url)
    }

    // MARK: - Helpers

    private func uniqueDirectoryURL(in parent: URL, baseName: String) -> URL {
        let fm = FileManager.default
        var candidate = parent.appendingPathComponent(baseName, isDirectory: true)
        var n = 2
        while fm.fileExists(atPath: candidate.path) {
            candidate = parent.appendingPathComponent("\(baseName) \(n)", isDirectory: true)
            n += 1
        }
        return candidate
    }

    private nonisolated static func uniqueFileURL(in parent: URL, filename: String) -> URL {
        let fm = FileManager.default
        var candidate = parent.appendingPathComponent(filename)
        if !fm.fileExists(atPath: candidate.path) { return candidate }
        let ns = filename as NSString
        let ext = ns.pathExtension
        let stem = ns.deletingPathExtension
        var n = 2
        while fm.fileExists(atPath: candidate.path) {
            let name = ext.isEmpty ? "\(stem)-\(n)" : "\(stem)-\(n).\(ext)"
            candidate = parent.appendingPathComponent(name)
            n += 1
        }
        return candidate
    }

    private static func todayISO() -> String {
        let df = DateFormatter()
        df.calendar = Calendar(identifier: .gregorian)
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "yyyy-MM-dd"
        return df.string(from: Date())
    }
}
