import AppKit
import BatonCardCore
import BatonZipCore
import Foundation
import Observation
import PDFKit
import SwiftUI
import UniformTypeIdentifiers

enum PersonalInputMode: String, CaseIterable {
    case privateNote = "Private Note"
    case files = "Files or Folder"
}

enum PersonalRulePreset: String, CaseIterable, Identifiable {
    case twoOfThree = "2 of 3 keys"
    case threeOfFive = "3 of 5 keys"
    case custom = "Custom…"
    var id: String { rawValue }
}

struct PersonalKeyFileRecord: Identifiable, Codable, Sendable, Equatable {
    let id: UUID
    let keyIndex: Int
    let label: String
    let filename: String
    var savedOrPrinted: Bool
}

struct PersonalVaultSession: Codable, Sendable, Equatable {
    let sessionId: String
    let setId: String
    let createdDate: String
    let vaultName: String
    let threshold: Int
    let totalKeys: Int
    let keyLabels: [String]
    let publicKey: String
    let ciphertextSize: UInt64
    let ciphertextSha256: String
    let archiveFilename: String
    let testedGroups: Int
    let hosted: Bool
    let handoffId: String?
    var uploadConfirmed: Bool
    var keyFiles: [PersonalKeyFileRecord]
}

enum PersonalStage {
    case configure
    case sealing(String)
    case exportKeys(PersonalVaultSession, archiveURL: URL?)
    case updateVerify(manifest: BatonSetupManifest)
    case updateDone(setId: String, vaultName: String, archiveURL: URL, size: UInt64, sha256: String)
}

@MainActor
@Observable
final class PersonalVaultModel {
    var isActive: Bool = false
    var stage: PersonalStage = .configure

    // Creation inputs
    var configureStep: Int = 1
    var vaultName: String = ""
    var rulePreset: PersonalRulePreset = .twoOfThree
    var threshold: Int = 2
    var totalKeys: Int = 3
    var keyLabels: [String] = ["", "", ""]
    var inputMode: PersonalInputMode = .privateNote
    var noteFilename: String = "secret-note.txt"
    var noteText: String = ""
    var selectedFiles: PreparedSelection?

    // Hosted manifest (optional)
    var hostedManifest: BatonSetupManifest?

    // Update verification state
    var updateFingerprintInput: String = ""
    var updateVerifiedPublicKey: String?
    var updateVerifiedByQuorum: Bool = false
    var updateScannedKeys: [String] = []
    var updateReplaceConfirmed: Bool = false
    var updateArchiveToEditURL: URL?

    // UI state
    var errorMessage: String?
    var showClearConfirm: Bool = false
    var showPublicKey: Bool = false

    private var activeTask: Task<Void, Never>?
    private var scopedURLs: [URL] = []

    init() {
        restorePendingSessionIfPresent()
    }

    var noteByteCount: Int { noteText.utf8.count }
    var noteExceedsLimit: Bool { noteByteCount > BatonZipLimits.maxPrivateNoteBytes }
    var hasNoteDraft: Bool { !noteText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    func clearNoteDraft() {
        noteText = ""
        noteFilename = "secret-note.txt"
    }

    func clearSelectedFiles() {
        selectedFiles = nil
        releaseScoped()
    }

    var canSealCurrentContent: Bool {
        switch inputMode {
        case .privateNote:
            return hasNoteDraft && !noteExceedsLimit
        case .files:
            return selectedFiles != nil
        }
    }

    var hasPendingKeys: Bool {
        if case .exportKeys = stage { return true }
        return false
    }

    var effectiveVaultName: String {
        let trimmed = vaultName.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "Personal Vault" : String(trimmed.prefix(60))
    }

    var canSealNewVault: Bool {
        guard threshold >= 2, totalKeys >= threshold, totalKeys <= BatonKeyGenerator.maxPersonalKeys else { return false }
        switch inputMode {
        case .privateNote:
            return !noteText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !noteExceedsLimit
        case .files:
            return selectedFiles != nil
        }
    }

    func applyPreset(needed: Int, total: Int) {
        totalKeys = max(2, min(BatonKeyGenerator.maxPersonalKeys, total))
        threshold = max(2, min(totalKeys, needed))
        syncKeyLabelsCount()
    }

    func selectRulePreset(_ preset: PersonalRulePreset) {
        rulePreset = preset
        switch preset {
        case .twoOfThree:
            applyPreset(needed: 2, total: 3)
        case .threeOfFive:
            applyPreset(needed: 3, total: 5)
        case .custom:
            syncKeyLabelsCount()
        }
    }

    private func syncRulePresetFromCounts() {
        if threshold == 2 && totalKeys == 3 {
            rulePreset = .twoOfThree
        } else if threshold == 3 && totalKeys == 5 {
            rulePreset = .threeOfFive
        } else {
            rulePreset = .custom
        }
    }

    func syncKeyLabelsCount() {
        if totalKeys < 2 { totalKeys = 2 }
        if totalKeys > BatonKeyGenerator.maxPersonalKeys { totalKeys = BatonKeyGenerator.maxPersonalKeys }
        if threshold < 2 { threshold = 2 }
        if threshold > totalKeys { threshold = totalKeys }
        while keyLabels.count < totalKeys { keyLabels.append("") }
        if keyLabels.count > totalKeys { keyLabels = Array(keyLabels.prefix(totalKeys)) }
    }

    var isSealing: Bool {
        if case .sealing = stage { return true }
        return false
    }

    func startStandalone() {
        if isSealing || hasPendingKeys {
            errorMessage = isSealing
                ? "Wait for the current Personal Vault to finish sealing."
                : "You still have unsaved Personal Vault Key PDFs. Save or clear them before starting another vault."
            isActive = true
            return
        }
        resetInputs()
        configureStep = 1
        vaultName = ""
        rulePreset = .twoOfThree
        threshold = 2
        totalKeys = 3
        keyLabels = ["", "", ""]
        hostedManifest = nil
        stage = .configure
        isActive = true
    }

    func loadPersonalManifest(_ manifest: BatonSetupManifest) {
        guard manifest.vaultKind == .personal else { return }
        if isSealing || hasPendingKeys {
            errorMessage = isSealing
                ? "Wait for the current Personal Vault to finish sealing."
                : "You still have unsaved Personal Vault Key PDFs. Save or clear them before loading another setup."
            isActive = true
            return
        }
        resetInputs()
        configureStep = 1
        errorMessage = nil
        hostedManifest = manifest
        vaultName = manifest.vaultName ?? ""
        threshold = manifest.threshold ?? 2
        totalKeys = manifest.totalKeys ?? 3
        keyLabels = manifest.keyLabels ?? Array(repeating: "", count: totalKeys)
        syncKeyLabelsCount()
        syncRulePresetFromCounts()
        isActive = true

        switch manifest.mode {
        case .create:
            stage = .configure
        case .update:
            stage = .updateVerify(manifest: manifest)
        case .receipt:
            // Convert local receipt into an update flow (defaulting to replace; user can switch to edit)
            let updateManifest = BatonSetupManifest.personal(
                mode: .update,
                setId: manifest.setId,
                createdDate: manifest.createdDate,
                vaultName: manifest.vaultName ?? "Personal Vault",
                threshold: manifest.threshold ?? 2,
                totalKeys: manifest.totalKeys ?? 3,
                keyLabels: manifest.keyLabels,
                hosted: false,
                updateKind: .replace,
                publicKey: manifest.publicKey
            )
            hostedManifest = updateManifest
            stage = .updateVerify(manifest: updateManifest)
        }
    }

    func confirmHostedUpload(setId: String, handoffId: String) -> Bool {
        guard case .exportKeys(var session, let archiveURL) = stage,
              session.setId == setId,
              let expected = session.handoffId,
              expected == handoffId else {
            return false
        }
        session.uploadConfirmed = true
        persistSession(session)
        stage = .exportKeys(session, archiveURL: archiveURL)
        NSApp.activate(ignoringOtherApps: true)
        return true
    }

    func setSelectedFiles(from urls: [URL]) {
        guard !urls.isEmpty else { return }
        retainScoped(urls)
        do {
            selectedFiles = try ZipArchiveWriter.prepare(urls: urls)
            inputMode = .files
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func chooseFilesToSeal() {
        let panel = NSOpenPanel()
        panel.title = "Choose Folder or Files for Personal Vault"
        panel.prompt = "Select"
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        if panel.runModal() == .OK, !panel.urls.isEmpty {
            setSelectedFiles(from: panel.urls)
        }
    }

    // MARK: - Seal New Personal Vault

    func startSealingNewVault() {
        guard canSealNewVault else { return }
        let setId = hostedManifest?.setId ?? BatonCardPayload.randomSetId()
        let createdDate = hostedManifest?.createdDate ?? Self.todayISO()
        let name = effectiveVaultName
        let slug = KeyCardPDF.nameSlug(name)

        let panel = NSSavePanel()
        panel.title = "Save Encrypted Personal Vault (.zip.age)"
        panel.prompt = "Encrypt & Make Keys"
        panel.nameFieldStringValue = "\(slug)-\(setId).zip.age"
        panel.allowedContentTypes = [.data]
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let archiveURL = panel.url else { return }

        let chosenMode = inputMode
        let noteCopy = noteText
        let noteName = ZipArchiveWriter.sanitizeNoteFilename(noteFilename)
        let selection = selectedFiles
        let n = threshold
        let m = totalKeys
        let labels = keyLabels
        let hosted = hostedManifest?.hosted ?? false
        let handoffId = hostedManifest?.handoffId
        let specs = (0..<m).map { PersonalKeySpec(index: $0 + 1, label: labels[$0]) }

        let sessionId = UUID().uuidString
        guard let sessionDir = Self.sessionDirectory(for: sessionId) else {
            errorMessage = "Could not create protected local session directory."
            return
        }

        errorMessage = nil
        stage = .sealing("Encrypting vault and self-testing \(n)-of-\(m) keys…")
        let model = self

        activeTask = Task.detached(priority: .userInitiated) {
            let scoped = archiveURL.startAccessingSecurityScopedResource()
            defer { if scoped { archiveURL.stopAccessingSecurityScopedResource() } }
            let fm = FileManager.default
            var succeeded = false
            let tempZipURL = fm.temporaryDirectory.appendingPathComponent("baton-pv-\(UUID().uuidString).zip")
            let stagedAgeURL = fm.temporaryDirectory.appendingPathComponent(".baton-pv-staged-\(UUID().uuidString).zip.age")
            defer {
                VaultModel.zeroAndUnlink(tempZipURL)
                try? fm.removeItem(at: stagedAgeURL)
                if !succeeded {
                    Self.secureWipeDirectory(sessionDir)
                }
            }

            do {
                try fm.createDirectory(at: sessionDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                Self.excludeFromBackup(sessionDir)

                let kp = try AgeCrypto.generateKeypair()
                var secretBytes = kp.secretBytes
                defer { ShamirSecretSharing.zeroize(&secretBytes) }

                let ciphertextSize: UInt64
                let ciphertextSha256: String

                switch chosenMode {
                case .privateNote:
                    // Zero-disk plaintext path: UTF-8 -> in-memory ZIP -> in-memory age encrypt -> write ciphertext only.
                    var noteData = Data(noteCopy.utf8)
                    defer { AgeCrypto.zeroizeData(&noteData) }
                    guard noteData.count <= BatonZipLimits.maxPrivateNoteBytes else {
                        throw ZipWriteError.ioError("Private note exceeds the 256 KiB limit.")
                    }
                    var plainZip = try ZipArchiveWriter.writePlainInMemory(entries: [(name: noteName, data: noteData)])
                    defer { AgeCrypto.zeroizeData(&plainZip) }
                    let sealedBytes = try AgeCrypto.encrypt(plainZip, recipientPublicKey: kp.publicKey)
                    AgeCrypto.zeroizeData(&plainZip)
                    AgeCrypto.zeroizeData(&noteData)
                    try sealedBytes.write(to: stagedAgeURL, options: .atomic)
                    ciphertextSize = UInt64(sealedBytes.count)
                    ciphertextSha256 = AgeCrypto.sha256Hex(of: sealedBytes)
                case .files:
                    guard let selection else { throw ZipWriteError.noFiles }
                    _ = try ZipArchiveWriter.writePlain(selection: selection, to: tempZipURL)
                    try AgeCrypto.encryptFile(inputURL: tempZipURL, outputURL: stagedAgeURL, recipientPublicKey: kp.publicKey)
                    VaultModel.zeroAndUnlink(tempZipURL)
                    let digest = try AgeCrypto.sha256Hex(fileAt: stagedAgeURL)
                    ciphertextSize = digest.size
                    ciphertextSha256 = digest.sha256
                }

                // Exhaustive n-of-m Shamir split & quorum self-test
                let keySet = try BatonKeyGenerator.generatePersonalKeySet(
                    secretBytes: secretBytes,
                    publicKey: kp.publicKey,
                    setId: setId,
                    createdDate: createdDate,
                    vaultName: name,
                    threshold: n,
                    keys: specs
                )
                ShamirSecretSharing.zeroize(&secretBytes)

                // Render A4 Personal Vault Key PDFs (strictly 1 QR + selectable 128-bit DMS4FP text)
                var keyRecords: [PersonalKeyFileRecord] = []
                for k in keySet.keys {
                    let pdfData = try KeyCardPDF.renderPersonal(
                        vaultName: name,
                        keyIndex: k.spec.index,
                        totalKeys: m,
                        threshold: n,
                        keyLabel: k.spec.label,
                        setId: setId,
                        createdDate: createdDate,
                        publicKey: kp.publicKey,
                        payload: k.payload
                    )
                    let pdfURL = sessionDir.appendingPathComponent(k.pdfFilename)
                    guard fm.createFile(atPath: pdfURL.path, contents: pdfData, attributes: [.posixPermissions: 0o600]) else {
                        throw ZipWriteError.ioError("Could not write key PDF \(k.pdfFilename).")
                    }
                    Self.excludeFromBackup(pdfURL)
                    keyRecords.append(PersonalKeyFileRecord(
                        id: UUID(),
                        keyIndex: k.spec.index,
                        label: k.spec.displayTitle,
                        filename: k.pdfFilename,
                        savedOrPrinted: false
                    ))
                }

                let session = PersonalVaultSession(
                    sessionId: sessionId,
                    setId: setId,
                    createdDate: createdDate,
                    vaultName: name,
                    threshold: n,
                    totalKeys: m,
                    keyLabels: labels,
                    publicKey: kp.publicKey,
                    ciphertextSize: ciphertextSize,
                    ciphertextSha256: ciphertextSha256,
                    archiveFilename: archiveURL.lastPathComponent,
                    testedGroups: keySet.testedGroups,
                    hosted: hosted,
                    handoffId: handoffId,
                    uploadConfirmed: false,
                    keyFiles: keyRecords
                )
                // Persist recoverable session metadata BEFORE publishing the ciphertext archive
                // so a crash or write failure can never leave an archive whose Key PDFs are orphaned.
                try Self.writeSessionMetadata(session)
                try AgeCrypto.publishStagedFile(from: stagedAgeURL, to: archiveURL)
                succeeded = true

                await MainActor.run {
                    model.noteText = ""
                    model.selectedFiles = nil
                    model.releaseScoped()
                    model.stage = .exportKeys(session, archiveURL: archiveURL)
                }
            } catch {
                await MainActor.run {
                    model.errorMessage = error.localizedDescription
                    model.stage = .configure
                }
            }
        }
    }

    // MARK: - Key Export Actions

    func pdfURL(for record: PersonalKeyFileRecord, session: PersonalVaultSession) -> URL? {
        Self.sessionDirectory(for: session.sessionId)?.appendingPathComponent(record.filename)
    }

    func toggleKeySaved(_ id: UUID) {
        guard case .exportKeys(var session, let archiveURL) = stage,
              let idx = session.keyFiles.firstIndex(where: { $0.id == id }) else { return }
        session.keyFiles[idx].savedOrPrinted.toggle()
        persistSession(session)
        stage = .exportKeys(session, archiveURL: archiveURL)
    }

    func printKey(_ record: PersonalKeyFileRecord, session: PersonalVaultSession) {
        guard let url = pdfURL(for: record, session: session),
              let doc = PDFDocument(url: url),
              let op = doc.printOperation(for: .shared, scalingMode: .pageScaleToFit, autoRotate: true) else {
            errorMessage = "Could not open print dialog for \(record.filename)."
            return
        }
        op.showsPrintPanel = true
        op.showsProgressPanel = true
        if op.run() {
            markKeySaved(record.id)
        }
    }

    func printAllKeys(session: PersonalVaultSession) {
        let combined = PDFDocument()
        for rec in session.keyFiles {
            guard let url = pdfURL(for: rec, session: session),
                  let doc = PDFDocument(url: url) else {
                errorMessage = "Could not read \(rec.filename) for printing."
                return
            }
            for pageIndex in 0..<doc.pageCount {
                if let page = doc.page(at: pageIndex) {
                    combined.insert(page, at: combined.pageCount)
                }
            }
        }
        guard combined.pageCount > 0,
              let op = combined.printOperation(for: .shared, scalingMode: .pageScaleToFit, autoRotate: true) else {
            errorMessage = "Could not open print dialog for these keys."
            return
        }
        op.showsPrintPanel = true
        op.showsProgressPanel = true
        if op.run() {
            markAllKeysSaved()
        }
    }

    func saveAllKeyCopies(session: PersonalVaultSession) {
        let panel = NSOpenPanel()
        panel.title = "Choose Folder to Save All \(session.totalKeys) Key PDFs"
        panel.prompt = "Save All PDFs"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let folderURL = panel.url else { return }

        let scoped = folderURL.startAccessingSecurityScopedResource()
        defer { if scoped { folderURL.stopAccessingSecurityScopedResource() } }

        var savedURLs: [URL] = []
        do {
            for rec in session.keyFiles {
                guard let src = pdfURL(for: rec, session: session) else {
                    throw ZipWriteError.ioError("Missing local PDF for \(rec.filename).")
                }
                let dst = folderURL.appendingPathComponent(rec.filename)
                let pdfBytes = try Data(contentsOf: src)
                try pdfBytes.write(to: dst, options: .atomic)
                savedURLs.append(dst)
            }
            markAllKeysSaved()
            errorMessage = nil
            if !savedURLs.isEmpty {
                NSWorkspace.shared.activateFileViewerSelecting(savedURLs)
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func saveKeyCopy(_ record: PersonalKeyFileRecord, session: PersonalVaultSession) {
        guard let src = pdfURL(for: record, session: session) else { return }
        let panel = NSSavePanel()
        panel.title = "Save \(record.label) Key PDF"
        panel.nameFieldStringValue = record.filename
        panel.allowedContentTypes = [.pdf]
        if panel.runModal() == .OK, let dst = panel.url {
            do {
                // Write fresh PDF bytes rather than copyItem so the local session's
                // Time Machine backup-exclusion extended attribute is NOT copied to the user's file.
                let pdfBytes = try Data(contentsOf: src)
                try pdfBytes.write(to: dst, options: .atomic)
                markKeySaved(record.id)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    func saveUpdateReceiptFile(setId: String, vaultName: String, size: UInt64, sha256: String) {
        guard let pk = updateVerifiedPublicKey else { return }
        let m = hostedManifest
        let evidence = SealingEvidence(
            setId: setId,
            publicKey: pk,
            ciphertextSize: size,
            ciphertextSha256: sha256,
            evidenceOrigin: .sealed,
            handoffId: m?.handoffId,
            vaultUid: m?.vaultUid
        )
        let manifest = BatonSetupManifest.personal(
            mode: .receipt,
            setId: setId,
            createdDate: Self.todayISO(),
            vaultName: vaultName,
            threshold: m?.threshold ?? threshold,
            totalKeys: m?.totalKeys ?? totalKeys,
            keyLabels: nil,
            hosted: false,
            publicKey: pk,
            sealingEvidence: evidence
        )
        let panel = NSSavePanel()
        panel.title = "Save Updated Personal Vault Receipt"
        panel.nameFieldStringValue = "\(KeyCardPDF.nameSlug(vaultName))-\(setId)-update.batonsetup"
        panel.allowedContentTypes = [.data]
        if panel.runModal() == .OK, let dst = panel.url {
            do {
                let enc = JSONEncoder()
                enc.outputFormatting = [.prettyPrinted, .sortedKeys]
                try enc.encode(manifest).write(to: dst, options: .atomic)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    func saveReceiptFile(session: PersonalVaultSession) {
        let evidence = SealingEvidence(
            setId: session.setId,
            publicKey: session.publicKey,
            ciphertextSize: session.ciphertextSize,
            ciphertextSha256: session.ciphertextSha256,
            evidenceOrigin: .sealed,
            handoffId: session.handoffId,
            vaultUid: hostedManifest?.vaultUid
        )
        let manifest = BatonSetupManifest.personal(
            mode: .receipt,
            setId: session.setId,
            createdDate: session.createdDate,
            vaultName: session.vaultName,
            threshold: session.threshold,
            totalKeys: session.totalKeys,
            keyLabels: nil,
            hosted: false,
            publicKey: session.publicKey,
            sealingEvidence: evidence
        )
        let panel = NSSavePanel()
        panel.title = "Save Personal Vault Update & Import Receipt"
        panel.nameFieldStringValue = "\(KeyCardPDF.nameSlug(session.vaultName))-\(session.setId).batonsetup"
        panel.allowedContentTypes = [.data]
        if panel.runModal() == .OK, let dst = panel.url {
            do {
                let enc = JSONEncoder()
                enc.outputFormatting = [.prettyPrinted, .sortedKeys]
                let data = try enc.encode(manifest)
                try data.write(to: dst, options: .atomic)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    func clearSessionAndFinish() {
        if case .exportKeys(let session, _) = stage {
            if let dir = Self.sessionDirectory(for: session.sessionId) {
                Self.secureWipeDirectory(dir)
            }
        }
        Self.clearPersistedSessionMetadata()
        resetInputs()
        hostedManifest = nil
        stage = .configure
        isActive = false
    }

    private func markKeySaved(_ id: UUID) {
        guard case .exportKeys(var session, let archiveURL) = stage,
              let idx = session.keyFiles.firstIndex(where: { $0.id == id }) else { return }
        session.keyFiles[idx].savedOrPrinted = true
        persistSession(session)
        stage = .exportKeys(session, archiveURL: archiveURL)
    }

    private func markAllKeysSaved() {
        guard case .exportKeys(var session, let archiveURL) = stage else { return }
        for i in session.keyFiles.indices {
            session.keyFiles[i].savedOrPrinted = true
        }
        persistSession(session)
        stage = .exportKeys(session, archiveURL: archiveURL)
    }

    // MARK: - Update Verification (128-bit Printed Fingerprint OR n-Key Quorum Derivation)

    func verifyUpdateWithPrintedFingerprint(manifest: BatonSetupManifest) {
        guard let pk = manifest.publicKey else { return }
        if BatonCardPayload.verifyPublicKeyFingerprint(
            setId: manifest.setId,
            publicKey: pk,
            fingerprintInput: updateFingerprintInput
        ) {
            updateVerifiedPublicKey = pk
            updateVerifiedByQuorum = false
            errorMessage = nil
        } else {
            updateVerifiedPublicKey = nil
            errorMessage = "That 128-bit Update check code does not match Set \(manifest.setId)’s public key. Check the printed Key PDF or verify with \(manifest.threshold ?? 2) keys instead."
        }
    }

    func chooseKeyPDFForFingerprintVerification(manifest: BatonSetupManifest) {
        let panel = NSOpenPanel()
        panel.title = "Choose One Personal Vault Key PDF"
        panel.allowedContentTypes = [.pdf]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let found = try KeyCardScanner.scanFingerprintFromPDF(at: url)
            updateFingerprintInput = "DMS4FP/\(found.setId)/\(found.fingerprint)"
            verifyUpdateWithPrintedFingerprint(manifest: manifest)
        } catch {
            errorMessage = "Could not find a 128-bit Update check code in \(url.lastPathComponent). You can type the 26-character code from your printed PDF or verify using \(manifest.threshold ?? 2) keys."
        }
    }

    func chooseKeysForQuorumVerification(manifest: BatonSetupManifest) {
        let panel = NSOpenPanel()
        panel.title = "Choose \(manifest.threshold ?? 2) Existing Recovery Key PDFs"
        panel.allowedContentTypes = [.pdf, .png, .jpeg, .heic]
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        var payloads = updateScannedKeys
        var rejectedWrongSet = false
        for url in panel.urls {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            if let scanned = try? KeyCardScanner.scanFile(at: url) {
                for p in scanned {
                    guard let parsed = try? BatonCardPayload.decodeCard(p), parsed.setId == manifest.setId else {
                        rejectedWrongSet = true
                        continue
                    }
                    if !payloads.contains(p) { payloads.append(p) }
                }
            }
        }
        updateScannedKeys = payloads
        if rejectedWrongSet && payloads.isEmpty {
            errorMessage = "That key belongs to a different vault (expected set \(manifest.setId))."
            return
        }
        do {
            let derived = try BatonKeyGenerator.deriveVerifiedPublicKey(
                setId: manifest.setId,
                expectedPublicKey: manifest.publicKey,
                cardPayloads: payloads
            )
            updateVerifiedPublicKey = derived
            updateVerifiedByQuorum = true
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func sealVerifiedUpdate(manifest: BatonSetupManifest) {
        guard let verifiedPK = updateVerifiedPublicKey else {
            errorMessage = "Verify the vault’s public key before sealing an update."
            return
        }
        if !updateReplaceConfirmed {
            errorMessage = "Confirm that sealing replaces all previous contents inside the vault."
            return
        }

        let slug = KeyCardPDF.nameSlug(manifest.vaultName ?? "Personal Vault")
        let panel = NSSavePanel()
        panel.title = "Save Updated Personal Vault (.zip.age)"
        panel.prompt = "Seal Updated Vault"
        // Never overwrite sole local archive in place: include date suffix by default
        panel.nameFieldStringValue = "\(slug)-\(manifest.setId)-\(Self.todayISO()).zip.age"
        panel.allowedContentTypes = [.data]
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let archiveURL = panel.url else { return }

        let chosenMode = inputMode
        let noteCopy = noteText
        let noteName = ZipArchiveWriter.sanitizeNoteFilename(noteFilename)
        let selection = selectedFiles
        let setId = manifest.setId
        let vName = manifest.vaultName ?? "Personal Vault"

        errorMessage = nil
        stage = .sealing("Sealing updated Personal Vault…")
        let model = self

        activeTask = Task.detached(priority: .userInitiated) {
            let scoped = archiveURL.startAccessingSecurityScopedResource()
            defer { if scoped { archiveURL.stopAccessingSecurityScopedResource() } }
            let fm = FileManager.default
            let tempZipURL = fm.temporaryDirectory.appendingPathComponent("baton-pv-upd-\(UUID().uuidString).zip")
            let stagedAgeURL = fm.temporaryDirectory.appendingPathComponent(".baton-pv-upd-\(UUID().uuidString).zip.age")
            defer {
                VaultModel.zeroAndUnlink(tempZipURL)
                try? fm.removeItem(at: stagedAgeURL)
            }
            do {
                let size: UInt64
                let sha: String
                switch chosenMode {
                case .privateNote:
                    var noteData = Data(noteCopy.utf8)
                    defer { AgeCrypto.zeroizeData(&noteData) }
                    guard !noteData.isEmpty, noteData.count <= BatonZipLimits.maxPrivateNoteBytes else {
                        throw ZipWriteError.ioError("Private note must be between 1 byte and 256 KiB.")
                    }
                    var plainZip = try ZipArchiveWriter.writePlainInMemory(entries: [(name: noteName, data: noteData)])
                    defer { AgeCrypto.zeroizeData(&plainZip) }
                    let sealed = try AgeCrypto.encrypt(plainZip, recipientPublicKey: verifiedPK)
                    AgeCrypto.zeroizeData(&plainZip)
                    AgeCrypto.zeroizeData(&noteData)
                    try sealed.write(to: stagedAgeURL, options: .atomic)
                    size = UInt64(sealed.count)
                    sha = AgeCrypto.sha256Hex(of: sealed)
                case .files:
                    guard let selection else { throw ZipWriteError.noFiles }
                    _ = try ZipArchiveWriter.writePlain(selection: selection, to: tempZipURL)
                    try AgeCrypto.encryptFile(inputURL: tempZipURL, outputURL: stagedAgeURL, recipientPublicKey: verifiedPK)
                    VaultModel.zeroAndUnlink(tempZipURL)
                    let digest = try AgeCrypto.sha256Hex(fileAt: stagedAgeURL)
                    size = digest.size
                    sha = digest.sha256
                }
                try AgeCrypto.publishStagedFile(from: stagedAgeURL, to: archiveURL)
                await MainActor.run {
                    model.noteText = ""
                    model.selectedFiles = nil
                    model.releaseScoped()
                    model.stage = .updateDone(setId: setId, vaultName: vName, archiveURL: archiveURL, size: size, sha256: sha)
                }
            } catch {
                await MainActor.run {
                    model.errorMessage = error.localizedDescription
                    model.stage = .updateVerify(manifest: manifest)
                }
            }
        }
    }

    // MARK: - Helpers & Protected Session Persistence (0700 / 0600, backup-excluded)

    func resetInputs() {
        configureStep = 1
        noteText = ""
        noteFilename = "secret-note.txt"
        selectedFiles = nil
        updateFingerprintInput = ""
        updateVerifiedPublicKey = nil
        updateVerifiedByQuorum = false
        updateScannedKeys = []
        updateReplaceConfirmed = false
        updateArchiveToEditURL = nil
        errorMessage = nil
        showPublicKey = false
        releaseScoped()
    }

    private func retainScoped(_ urls: [URL]) {
        for u in urls where u.startAccessingSecurityScopedResource() {
            scopedURLs.append(u)
        }
    }

    private func releaseScoped() {
        for u in scopedURLs { u.stopAccessingSecurityScopedResource() }
        scopedURLs.removeAll()
    }

    private nonisolated static var sessionsRoot: URL? {
        guard let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return nil
        }
        let dir = appSupport.appendingPathComponent("BatonLock/PersonalVaultSessions", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        excludeFromBackup(dir)
        return dir
    }

    private nonisolated static func sessionDirectory(for sessionId: String) -> URL? {
        sessionsRoot?.appendingPathComponent(sessionId, isDirectory: true)
    }

    private nonisolated static var activeMetaURL: URL? {
        sessionsRoot?.appendingPathComponent("active-session.json")
    }

    private nonisolated static func writeSessionMetadata(_ session: PersonalVaultSession) throws {
        guard let metaURL = Self.activeMetaURL else {
            throw ZipWriteError.ioError("Could not locate local session storage.")
        }
        let data = try JSONEncoder().encode(session)
        try data.write(to: metaURL, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: metaURL.path)
        Self.excludeFromBackup(metaURL)
    }

    private func persistSession(_ session: PersonalVaultSession) {
        do {
            try Self.writeSessionMetadata(session)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func restorePendingSessionIfPresent() {
        guard let metaURL = Self.activeMetaURL,
              let data = try? Data(contentsOf: metaURL),
              let session = try? JSONDecoder().decode(PersonalVaultSession.self, from: data),
              let dir = Self.sessionDirectory(for: session.sessionId),
              FileManager.default.fileExists(atPath: dir.path) else {
            return
        }
        stage = .exportKeys(session, archiveURL: nil)
        isActive = true
    }

    private static func clearPersistedSessionMetadata() {
        if let metaURL = activeMetaURL {
            VaultModel.zeroAndUnlink(metaURL)
        }
    }

    private nonisolated static func secureWipeDirectory(_ dir: URL) {
        let fm = FileManager.default
        if let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
            for f in items { VaultModel.zeroAndUnlink(f) }
        }
        try? fm.removeItem(at: dir)
    }

    private nonisolated static func excludeFromBackup(_ url: URL) {
        var mutable = url
        var rv = URLResourceValues()
        rv.isExcludedFromBackup = true
        try? mutable.setResourceValues(rv)
    }

    private static func todayISO() -> String {
        let df = DateFormatter()
        df.calendar = Calendar(identifier: .gregorian)
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "yyyy-MM-dd"
        return df.string(from: Date())
    }
}

// MARK: - Hardened Native NSTextView for Seed Phrases / Private Notes

struct HardenedNoteTextView: NSViewRepresentable {
    @Binding var text: String

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.hasVerticalScroller = true
        scroll.borderType = .noBorder
        scroll.drawsBackground = false

        if let tv = scroll.documentView as? NSTextView {
            tv.delegate = context.coordinator
            tv.allowsUndo = false
            tv.isAutomaticQuoteSubstitutionEnabled = false
            tv.isAutomaticDashSubstitutionEnabled = false
            tv.isAutomaticTextReplacementEnabled = false
            tv.isAutomaticSpellingCorrectionEnabled = false
            tv.isContinuousSpellCheckingEnabled = false
            tv.isGrammarCheckingEnabled = false
            tv.smartInsertDeleteEnabled = false
            tv.isRichText = false
            tv.font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
            tv.textColor = NSColor(Heirloom.ink)
            tv.backgroundColor = .clear
            tv.textContainerInset = NSSize(width: 6, height: 6)
            tv.string = text
        }
        return scroll
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) {
        guard let tv = nsView.documentView as? NSTextView else { return }
        if tv.string != text {
            tv.string = text
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: HardenedNoteTextView
        init(_ parent: HardenedNoteTextView) { self.parent = parent }
        func textDidChange(_ notification: Notification) {
            guard let tv = notification.object as? NSTextView else { return }
            parent.text = tv.string
        }
    }
}

// MARK: - Personal Vault Studio View (macOS)

struct PersonalVaultStudioView: View {
    @Bindable var model: PersonalVaultModel
    var onClose: () -> Void
    @State private var showReceiptInfo = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let err = model.errorMessage {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(Heirloom.crimson)
                    Text(err)
                        .font(.system(size: 12))
                        .foregroundStyle(Heirloom.crimson)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button { model.errorMessage = nil } label: {
                        Image(systemName: "xmark").font(.system(size: 10, weight: .bold))
                    }.buttonStyle(.plain)
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 9).fill(Heirloom.crimsonSoft))
                .overlay(RoundedRectangle(cornerRadius: 9).stroke(Heirloom.crimsonLine, lineWidth: 1))
            }

            switch model.stage {
            case .configure:
                configureView
            case .sealing(let message):
                VStack(spacing: 14) {
                    ProgressView().scaleEffect(1.1)
                    Text(message)
                        .font(Heirloom.serif(16, weight: .semibold))
                        .foregroundStyle(Heirloom.ink)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .exportKeys(let session, let archiveURL):
                exportKeysView(session: session, archiveURL: archiveURL)
            case .updateVerify(let manifest):
                updateVerifyView(manifest: manifest)
            case .updateDone(let setId, let name, let url, let size, let sha):
                updateDoneView(setId: setId, vaultName: name, archiveURL: url, size: size, sha256: sha)
            }
        }
        .alert("Clear local Key PDFs?", isPresented: $model.showClearConfirm) {
            Button("Keep Working", role: .cancel) {}
            Button("Clear Local Copies & Finish", role: .destructive) {
                model.clearSessionAndFinish()
                onClose()
            }
        } message: {
            Text("This permanently overwrites and deletes the temporary Key PDFs from Baton Lock. Confirm you have printed or saved recoverable copies of all keys first.")
        }
    }

    private var configureView: some View {
        Group {
            if model.configureStep == 1 {
                configureStep1View
            } else {
                configureStep2View
            }
        }
    }

    private var configureStep1View: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Button {
                    model.resetInputs()
                    model.isActive = false
                    onClose()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 10.5, weight: .semibold))
                        Text("Back")
                            .font(.system(size: 12, weight: .medium))
                    }
                    .foregroundStyle(Heirloom.muted)
                }
                .buttonStyle(.plain)
                .padding(.bottom, 4)

                Text("PERSONAL VAULT · STEP 1 OF 2")
                    .font(.system(size: 10, weight: .semibold))
                    .tracking(1.0)
                    .foregroundStyle(Heirloom.brass)
                Text("Configure your vault & keys")
                    .font(Heirloom.serif(19, weight: .semibold))
                    .foregroundStyle(Heirloom.ink)
            }

            Text("Any \(model.threshold) of \(model.totalKeys) keys will unlock this vault. No check-ins or trustees—keep a copy of the encrypted .zip.age file alongside your distributed keys.")
                .font(.system(size: 11.5))
                .foregroundStyle(Heirloom.muted)
                .fixedSize(horizontal: false, vertical: true)

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("VAULT NAME")
                            .font(.system(size: 9.5, weight: .semibold))
                            .tracking(0.8)
                            .foregroundStyle(Heirloom.subtle)
                        TextField("e.g., Bitcoin Cold Storage", text: $model.vaultName)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 12.5))
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 12) {
                            Text("Unlock rule")
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(Heirloom.ink)
                            Spacer()
                            Picker("Unlock rule", selection: Binding(
                                get: { model.rulePreset },
                                set: { model.selectRulePreset($0) }
                            )) {
                                ForEach(PersonalRulePreset.allCases) { preset in
                                    Text(preset.rawValue).tag(preset)
                                }
                            }
                            .labelsHidden()
                            .pickerStyle(.menu)
                            .frame(width: 170)
                        }

                        if model.rulePreset == .custom {
                            HStack(spacing: 16) {
                                Stepper("Keys needed (n): \(model.threshold)", value: $model.threshold, in: 2...model.totalKeys)
                                    .font(.system(size: 12, weight: .medium))
                                Stepper("Total keys (m): \(model.totalKeys)", value: $model.totalKeys, in: 2...BatonKeyGenerator.maxPersonalKeys)
                                    .font(.system(size: 12, weight: .medium))
                                    .onChange(of: model.totalKeys) { _, _ in model.syncKeyLabelsCount() }
                            }
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Heirloom.parchment))
                            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(Heirloom.stoneLine, lineWidth: 1))
                        }

                        if model.threshold == model.totalKeys {
                            HStack(spacing: 8) {
                                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Heirloom.brass)
                                Text("All \(model.totalKeys) keys will be required to unlock this vault. Losing even one key permanently locks it.")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(Heirloom.brassInk)
                            }
                            .padding(9)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(RoundedRectangle(cornerRadius: 8).fill(Heirloom.brassSoft))
                            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Heirloom.brassLine, lineWidth: 1))
                        }
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        Text("OPTIONAL KEY LABELS (PRINTED ONLY ON EACH KEY’S PDF)")
                            .font(.system(size: 9.5, weight: .semibold))
                            .tracking(0.8)
                            .foregroundStyle(Heirloom.subtle)
                        ForEach(0..<model.totalKeys, id: \.self) { i in
                            HStack(spacing: 8) {
                                Text("Key \(i + 1)")
                                    .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                                    .foregroundStyle(Heirloom.muted)
                                    .frame(width: 44, alignment: .leading)
                                TextField("e.g., Home Safe, Bank Box, Parents’ House", text: Binding(
                                    get: { i < model.keyLabels.count ? model.keyLabels[i] : "" },
                                    set: { val in
                                        model.syncKeyLabelsCount()
                                        if i < model.keyLabels.count { model.keyLabels[i] = val }
                                    }
                                ))
                                .textFieldStyle(.roundedBorder)
                                .font(.system(size: 12))
                            }
                        }
                    }
                }
                .padding(.trailing, 2)
            }
            .frame(maxHeight: .infinity)

            Button {
                model.errorMessage = nil
                model.configureStep = 2
            } label: {
                HStack(spacing: 6) {
                    Text("Next: Add contents")
                    Image(systemName: "arrow.right")
                        .font(.system(size: 11.5, weight: .semibold))
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(EmeraldPillButtonStyle())
        }
    }

    private var configureStep2View: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center) {
                Button {
                    model.errorMessage = nil
                    model.configureStep = 1
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 10.5, weight: .semibold))
                        Text("Back")
                            .font(.system(size: 12, weight: .medium))
                    }
                    .foregroundStyle(Heirloom.muted)
                }
                .buttonStyle(.plain)

                Spacer()

                Text("\(model.effectiveVaultName) · \(model.threshold) of \(model.totalKeys) keys")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Heirloom.muted)
                    .lineLimit(1)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(Heirloom.parchment))
                    .overlay(Capsule().stroke(Heirloom.stoneLine, lineWidth: 1))
            }

            VStack(alignment: .leading, spacing: 2) {
                Text("PERSONAL VAULT · STEP 2 OF 2")
                    .font(.system(size: 10, weight: .semibold))
                    .tracking(1.0)
                    .foregroundStyle(Heirloom.brass)
                Text("Add vault contents")
                    .font(Heirloom.serif(19, weight: .semibold))
                    .foregroundStyle(Heirloom.ink)
            }

            Picker("Contents", selection: $model.inputMode) {
                ForEach(PersonalInputMode.allCases, id: \.self) { m in
                    Text(m.rawValue).tag(m)
                }
            }
            .pickerStyle(.segmented)

            if model.inputMode == .privateNote {
                if model.selectedFiles != nil {
                    personalCrossTabWarning(
                        title: "Selected files won’t be included.",
                        body: "Vaults hold either a note or files—not both. Sealing here encrypts only your Private Note.",
                        clearLabel: "Clear files"
                    ) {
                        model.clearSelectedFiles()
                    }
                }
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("In-memory Private Note (never written to disk by Baton Lock)")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(Heirloom.ink)
                        Spacer()
                        Text("\(model.noteByteCount) / \(BatonZipLimits.maxPrivateNoteBytes) B")
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(model.noteExceedsLimit ? Heirloom.crimson : Heirloom.subtle)
                    }
                    HardenedNoteTextView(text: $model.noteText)
                        .frame(maxWidth: .infinity, minHeight: 165, maxHeight: .infinity)
                        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Heirloom.parchment))
                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Heirloom.stoneLine, lineWidth: 1))
                    HStack(spacing: 8) {
                        Text("Filename inside vault:")
                            .font(.system(size: 11))
                            .foregroundStyle(Heirloom.muted)
                        TextField("secret-note.txt", text: $model.noteFilename)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 11.5, design: .monospaced))
                            .frame(width: 190)
                        Spacer()
                    }
                }
                .frame(maxHeight: .infinity)
            } else {
                if model.hasNoteDraft {
                    personalCrossTabWarning(
                        title: "Private Note won’t be included.",
                        body: "Vaults hold either files or a note—not both. Sealing here encrypts only your selected files and discards the unsaved note.",
                        clearLabel: "Clear note"
                    ) {
                        model.clearNoteDraft()
                    }
                }
                Button {
                    model.chooseFilesToSeal()
                } label: {
                    VStack(spacing: 12) {
                        ZStack {
                            Circle()
                                .fill(Heirloom.emeraldSoft)
                                .frame(width: 54, height: 54)
                            Image(systemName: model.selectedFiles == nil ? "folder.badge.plus" : "checkmark.circle.fill")
                                .font(.system(size: 22, weight: .medium))
                                .foregroundStyle(Heirloom.emerald)
                        }
                        if let sel = model.selectedFiles {
                            Text(sel.sourceLabel)
                                .font(Heirloom.serif(18, weight: .semibold))
                                .foregroundStyle(Heirloom.ink)
                            Text("\(sel.items.count) \(sel.items.count == 1 ? "file" : "files") selected · Click here or drop more to replace")
                                .font(.system(size: 12))
                                .foregroundStyle(Heirloom.muted)
                        } else {
                            Text("Drop files or a folder here")
                                .font(Heirloom.serif(19, weight: .regular))
                                .foregroundStyle(Heirloom.ink)
                            HStack(spacing: 4) {
                                Text("or")
                                    .font(.system(size: 12.5))
                                    .foregroundStyle(Heirloom.muted)
                                Text("choose files or a folder…")
                                    .font(.system(size: 12.5, weight: .medium))
                                    .foregroundStyle(Heirloom.emerald)
                                    .underline()
                            }
                        }
                    }
                    .padding(20)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Heirloom.parchment.opacity(0.65)))
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(Heirloom.stoneLine, style: StrokeStyle(lineWidth: 1.5, dash: [6, 5]))
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            Button {
                model.startSealingNewVault()
            } label: {
                Label("Encrypt & Make \(model.totalKeys) Keys…", systemImage: "lock.shield.fill")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(EmeraldPillButtonStyle())
            .disabled(!model.canSealNewVault)
        }
    }

    private func exportKeysView(session: PersonalVaultSession, archiveURL: URL?) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("VAULT ENCRYPTED · SET \(session.setId)")
                        .font(.system(size: 10, weight: .semibold))
                        .tracking(1.0)
                        .foregroundStyle(Heirloom.emerald)
                    Text(session.vaultName)
                        .font(Heirloom.serif(19, weight: .semibold))
                        .foregroundStyle(Heirloom.ink)
                    Text("Verified \(session.testedGroups) combinations (\(session.threshold) of \(session.totalKeys) unlock). Save or print each key below, then clear local copies.")
                        .font(.system(size: 12))
                        .foregroundStyle(Heirloom.muted)
                }
                Spacer()
                if let url = archiveURL {
                    Button("Reveal .zip.age") {
                        NSWorkspace.shared.activateFileViewerSelecting([url])
                    }
                    .buttonStyle(VellumPillButtonStyle())
                }
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 10).fill(Heirloom.emeraldSoft))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Heirloom.emeraldLine, lineWidth: 1))

            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(session.keyFiles) { rec in
                        HStack(spacing: 10) {
                            Button {
                                model.toggleKeySaved(rec.id)
                            } label: {
                                Image(systemName: rec.savedOrPrinted ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(rec.savedOrPrinted ? Heirloom.emerald : Heirloom.subtle)
                                    .font(.system(size: 16))
                            }
                            .buttonStyle(.plain)

                            VStack(alignment: .leading, spacing: 1) {
                                Text("Key \(rec.keyIndex) of \(session.totalKeys) · \(rec.label)")
                                    .font(.system(size: 12.5, weight: .semibold))
                                    .foregroundStyle(Heirloom.ink)
                                Text(rec.filename)
                                    .font(.system(size: 10.5, design: .monospaced))
                                    .foregroundStyle(Heirloom.subtle)
                                    .lineLimit(1)
                            }
                            Spacer()
                            Button("Print") { model.printKey(rec, session: session) }
                                .buttonStyle(VellumPillButtonStyle())
                            Button("Save PDF…") { model.saveKeyCopy(rec, session: session) }
                                .buttonStyle(VellumPillButtonStyle())
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .background(RoundedRectangle(cornerRadius: 8).fill(Heirloom.parchment))
                    }

                    HStack(spacing: 8) {
                        Button("Print All Keys") { model.printAllKeys(session: session) }
                            .buttonStyle(VellumPillButtonStyle())
                        Button("Save All PDFs…") { model.saveAllKeyCopies(session: session) }
                            .buttonStyle(VellumPillButtonStyle())
                        Spacer(minLength: 0)
                        HStack(spacing: 5) {
                            Button("Save Receipt…") { model.saveReceiptFile(session: session) }
                                .buttonStyle(VellumPillButtonStyle())
                            Button {
                                showReceiptInfo.toggle()
                            } label: {
                                Image(systemName: "info.circle")
                                    .font(.system(size: 14, weight: .medium))
                                    .foregroundStyle(Heirloom.muted)
                            }
                            .buttonStyle(.plain)
                            .help("What is the vault receipt?")
                            .popover(isPresented: $showReceiptInfo, arrowEdge: .top) {
                                VStack(alignment: .leading, spacing: 8) {
                                    Text("What is the vault receipt?")
                                        .font(.system(size: 13, weight: .semibold))
                                        .foregroundStyle(Heirloom.ink)
                                    Text("An optional, non-secret metadata file (.batonsetup) with no keys or vault contents. Use it to host and monitor this vault on batonkeys.com (redundant storage and automatic integrity checks), or drop it back into Baton Lock later to update your vault’s contents without printing new keys.")
                                        .font(.system(size: 12))
                                        .foregroundStyle(Heirloom.muted)
                                        .lineSpacing(3)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                .padding(14)
                                .frame(width: 300)
                                .background(Heirloom.vellum)
                            }
                        }
                    }

                    DisclosureGroup("Vault public key & digest (non-secret)", isExpanded: $model.showPublicKey) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Public key: \(session.publicKey)")
                                .font(.system(size: 10, design: .monospaced))
                                .textSelection(.enabled)
                            Text("SHA-256: \(session.ciphertextSha256) (\(session.ciphertextSize) bytes)")
                                .font(.system(size: 10, design: .monospaced))
                                .textSelection(.enabled)
                        }
                        .padding(.top, 4)
                    }
                    .font(.system(size: 11.5))
                    .foregroundStyle(Heirloom.muted)
                }
                .padding(.trailing, 4)
            }
            .scrollIndicators(.visible)
            .frame(maxHeight: .infinity)

            Button {
                model.showClearConfirm = true
            } label: {
                Text("Clear Local Copies & Finish")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(EmeraldPillButtonStyle())
        }
    }

    private func updateVerifyView(manifest: BatonSetupManifest) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("UPDATE PERSONAL VAULT · SET \(manifest.setId)")
                            .font(.system(size: 10, weight: .semibold))
                            .tracking(1.0)
                            .foregroundStyle(Heirloom.brass)
                        Text(manifest.vaultName ?? "Personal Vault")
                            .font(Heirloom.serif(19, weight: .semibold))
                            .foregroundStyle(Heirloom.ink)
                    }
                    Spacer()
                    Button("Cancel") {
                        model.resetInputs()
                        model.isActive = false
                        onClose()
                    }
                    .buttonStyle(VellumPillButtonStyle())
                }

                // Step 1: Independent 128-bit or quorum key verification
                VStack(alignment: .leading, spacing: 8) {
                    Text("1. Verify the vault’s public key offline")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(Heirloom.ink)
                    if model.updateVerifiedPublicKey != nil {
                        HStack(spacing: 8) {
                            Image(systemName: "checkmark.seal.fill").foregroundStyle(Heirloom.emerald)
                            Text(model.updateVerifiedByQuorum
                                 ? "Public key derived directly from your existing recovery keys."
                                 : "Public key verified against your printed 128-bit Update check code.")
                                .font(.system(size: 12))
                                .foregroundStyle(Heirloom.emerald)
                        }
                    } else {
                        Text("Confirm this update seals to the same key your physical cards unlock—either drop/type the 128-bit Update check code from one printed Key PDF, or verify with \(manifest.threshold ?? 2) keys.")
                            .font(.system(size: 11.5))
                            .foregroundStyle(Heirloom.muted)
                        HStack(spacing: 8) {
                            TextField("DMS4FP/\(manifest.setId)/XXXX-… or 26 chars", text: $model.updateFingerprintInput)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(size: 11, design: .monospaced))
                            Button("Verify") { model.verifyUpdateWithPrintedFingerprint(manifest: manifest) }
                                .buttonStyle(VellumPillButtonStyle())
                        }
                        HStack(spacing: 8) {
                            Button("Read Code from Key PDF…") {
                                model.chooseKeyPDFForFingerprintVerification(manifest: manifest)
                            }
                            .buttonStyle(VellumPillButtonStyle())
                            Button("Verify with \(manifest.threshold ?? 2) Keys…") {
                                model.chooseKeysForQuorumVerification(manifest: manifest)
                            }
                            .buttonStyle(VellumPillButtonStyle())
                        }
                    }
                }
                .padding(11)
                .background(RoundedRectangle(cornerRadius: 10).fill(Heirloom.parchment))

                Toggle(isOn: $model.updateReplaceConfirmed) {
                    Text("I understand sealing this update replaces everything currently inside \(manifest.vaultName ?? "this vault")—previous contents are not merged automatically.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(Heirloom.brassInk)
                }
                .padding(9)
                .background(RoundedRectangle(cornerRadius: 8).fill(Heirloom.brassSoft))

                Picker("New contents", selection: $model.inputMode) {
                    ForEach(PersonalInputMode.allCases, id: \.self) { m in
                        Text(m.rawValue).tag(m)
                    }
                }
                .pickerStyle(.segmented)

                if model.inputMode == .privateNote {
                    if model.selectedFiles != nil {
                        personalCrossTabWarning(
                            title: "Selected files won’t be included.",
                            body: "Vaults hold either a note or files—not both. Sealing here encrypts only your Private Note.",
                            clearLabel: "Clear files"
                        ) {
                            model.clearSelectedFiles()
                        }
                    }
                    HardenedNoteTextView(text: $model.noteText)
                        .frame(height: 100)
                        .background(RoundedRectangle(cornerRadius: 8).fill(Heirloom.parchment))
                        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Heirloom.stoneLine, lineWidth: 1))
                } else {
                    if model.hasNoteDraft {
                        personalCrossTabWarning(
                            title: "Private Note won’t be included.",
                            body: "Vaults hold either files or a note—not both. Sealing here encrypts only your selected files and discards the unsaved note.",
                            clearLabel: "Clear note"
                        ) {
                            model.clearNoteDraft()
                        }
                    }
                    HStack {
                        Text(model.selectedFiles.map { "\($0.sourceLabel) · \($0.items.count) files" } ?? "No files selected")
                            .font(.system(size: 12))
                        Spacer()
                        Button("Choose Folder or Files…") { model.chooseFilesToSeal() }
                            .buttonStyle(VellumPillButtonStyle())
                    }
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Heirloom.parchment))
                }

                Button {
                    model.sealVerifiedUpdate(manifest: manifest)
                } label: {
                    Text("Seal Updated Vault…")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(EmeraldPillButtonStyle())
                .disabled(model.updateVerifiedPublicKey == nil || !model.updateReplaceConfirmed || !model.canSealCurrentContent)
            }
        }
    }

    private func personalCrossTabWarning(
        title: String,
        body: String,
        clearLabel: String,
        onClear: @escaping () -> Void
    ) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 12.5))
                .foregroundStyle(Heirloom.brass)
                .padding(.top, 1)
            Text("\(Text(title).fontWeight(.semibold)) \(body)")
                .font(.system(size: 11.5))
                .foregroundStyle(Heirloom.brassInk)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 6)
            Button(clearLabel, action: onClear)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Heirloom.brassInk)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Capsule().fill(Heirloom.vellum))
                .overlay(Capsule().stroke(Heirloom.brassLine, lineWidth: 1))
                .buttonStyle(.plain)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Heirloom.brassSoft))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).stroke(Heirloom.brassLine, lineWidth: 1))
    }

    private func updateDoneView(setId: String, vaultName: String, archiveURL: URL, size: UInt64, sha256: String) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("UPDATED VAULT SEALED · SET \(setId)")
                .font(.system(size: 10, weight: .semibold))
                .tracking(1.0)
                .foregroundStyle(Heirloom.emerald)
            Text("\(vaultName) updated")
                .font(Heirloom.serif(20, weight: .semibold))
                .foregroundStyle(Heirloom.ink)
            Text("Your existing distributed keys unlock this updated file. Saved to \(archiveURL.lastPathComponent) (\(size) bytes).")
                .font(.system(size: 12.5))
                .foregroundStyle(Heirloom.muted)
            Text("SHA-256: \(sha256)")
                .font(.system(size: 10.5, design: .monospaced))
                .textSelection(.enabled)
                .foregroundStyle(Heirloom.subtle)
            HStack(spacing: 10) {
                Button("Save Updated Receipt…") {
                    model.saveUpdateReceiptFile(setId: setId, vaultName: vaultName, size: size, sha256: sha256)
                }
                .buttonStyle(VellumPillButtonStyle())
                Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([archiveURL]) }
                    .buttonStyle(VellumPillButtonStyle())
                Button("Done") {
                    model.resetInputs()
                    model.isActive = false
                    onClose()
                }
                .buttonStyle(EmeraldPillButtonStyle())
            }
        }
    }
}
