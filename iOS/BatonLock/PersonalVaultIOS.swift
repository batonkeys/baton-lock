import BatonCardCore
import BatonZipCore
import SwiftUI
import UIKit
import UniformTypeIdentifiers

enum PersonalIOSInputMode: String, CaseIterable {
    case privateNote = "Private Note"
    case files = "Files"
}

enum PersonalIOSRulePreset: String, CaseIterable, Identifiable {
    case twoOfThree = "2 of 3 keys"
    case threeOfFive = "3 of 5 keys"
    case custom = "Custom…"
    var id: String { rawValue }
}

struct PersonalIOSKeyRecord: Identifiable, Codable, Equatable {
    let id: UUID
    let keyIndex: Int
    let label: String
    let filename: String
    var exported: Bool
}

struct PersonalIOSSession: Codable, Equatable {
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
    var archiveExported: Bool = false
    var handoffStaged: Bool = false
    var handoffError: String? = nil
    var keyFiles: [PersonalIOSKeyRecord]
}

enum PersonalIOSStage: Equatable {
    case configure
    case sealing
    case exportKeys(PersonalIOSSession)
}

@MainActor
final class PersonalVaultIOSModel: ObservableObject {
    @Published var isActive: Bool = false
    @Published var stage: PersonalIOSStage = .configure

    @Published var configureStep: Int = 1
    @Published var vaultName: String = ""
    @Published var rulePreset: PersonalIOSRulePreset = .twoOfThree
    @Published var threshold: Int = 2
    @Published var totalKeys: Int = 3
    @Published var keyLabels: [String] = ["", "", ""]
    @Published var inputMode: PersonalIOSInputMode = .privateNote
    @Published var noteFilename: String = "secret-note.txt"
    @Published var noteText: String = ""
    @Published var selectedSourceURLs: [URL] = []
    @Published var selectedSourceLabel: String = ""
    @Published var hostedManifest: BatonSetupManifest?
    @Published var errorMessage: String?

    private var scopedURLs: [URL] = []

    init() {
        restoreSessionIfPresent()
    }

    var noteByteCount: Int { noteText.utf8.count }
    var noteExceedsLimit: Bool { noteByteCount > BatonZipLimits.maxPrivateNoteBytes }
    var hasNoteDraft: Bool { !noteText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    func clearNoteDraft() {
        noteText = ""
        noteFilename = "secret-note.txt"
    }

    func clearSelectedSources() {
        selectedSourceURLs = []
        selectedSourceLabel = ""
        releaseScoped()
    }

    var hasPendingKeys: Bool {
        if case .exportKeys = stage { return true }
        return false
    }

    var effectiveVaultName: String {
        let trimmed = vaultName.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "Personal Vault" : String(trimmed.prefix(60))
    }

    var canSeal: Bool {
        guard threshold >= 2, totalKeys >= threshold, totalKeys <= BatonKeyGenerator.maxPersonalKeys else { return false }
        switch inputMode {
        case .privateNote:
            return !noteText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !noteExceedsLimit
        case .files:
            return !selectedSourceURLs.isEmpty
        }
    }

    func syncLabels() {
        totalKeys = max(2, min(BatonKeyGenerator.maxPersonalKeys, totalKeys))
        threshold = max(2, min(totalKeys, threshold))
        while keyLabels.count < totalKeys { keyLabels.append("") }
        if keyLabels.count > totalKeys { keyLabels = Array(keyLabels.prefix(totalKeys)) }
    }

    func applyPreset(needed: Int, total: Int) {
        totalKeys = total
        threshold = needed
        syncLabels()
    }

    func selectRulePreset(_ preset: PersonalIOSRulePreset) {
        rulePreset = preset
        switch preset {
        case .twoOfThree:
            applyPreset(needed: 2, total: 3)
        case .threeOfFive:
            applyPreset(needed: 3, total: 5)
        case .custom:
            syncLabels()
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

    func wipeDraftOnBackground() {
        if !noteText.isEmpty || noteFilename != "secret-note.txt" {
            noteText = ""
            noteFilename = "secret-note.txt"
        }
    }

    var isSealing: Bool {
        if case .sealing = stage { return true }
        return false
    }

    func startStandalone() {
        if isSealing || hasPendingKeys {
            errorMessage = isSealing
                ? "Wait for the current Personal Vault to finish sealing."
                : "Save or clear your pending Personal Vault Key PDFs before starting another vault."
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
        guard manifest.isPersonal else { return }
        if isSealing || hasPendingKeys {
            errorMessage = isSealing
                ? "Wait for the current Personal Vault to finish sealing."
                : "Save or clear your pending Personal Vault Key PDFs before starting another setup."
            isActive = true
            return
        }
        guard manifest.mode == .create else {
            errorMessage = manifest.mode == .update
                ? "Personal Vault updates require verifying your printed 128-bit update code in Baton Lock for Mac."
                : "This Personal Vault receipt is for Baton Keys web import, not creating a new vault on iOS."
            isActive = true
            return
        }
        resetInputs()
        configureStep = 1
        hostedManifest = manifest
        vaultName = manifest.vaultName ?? ""
        threshold = manifest.threshold ?? 2
        totalKeys = manifest.totalKeys ?? 3
        keyLabels = manifest.keyLabels ?? Array(repeating: "", count: totalKeys)
        syncLabels()
        syncRulePresetFromCounts()
        stage = .configure
        isActive = true
    }

    func confirmHostedUpload(setId: String, handoffId: String) -> Bool {
        guard case .exportKeys(var session) = stage,
              session.setId == setId,
              let expected = session.handoffId,
              expected == handoffId else {
            return false
        }
        HandoffStore.clearPersonalHandoff(for: setId, matchingHandoffId: expected)
        session.uploadConfirmed = true
        persistSession(session)
        stage = .exportKeys(session)
        return true
    }

    func setSelectedSources(_ urls: [URL]) {
        releaseScoped()
        for u in urls where u.startAccessingSecurityScopedResource() {
            scopedURLs.append(u)
        }
        selectedSourceURLs = urls
        selectedSourceLabel = urls.count == 1 ? urls[0].lastPathComponent : "\(urls.count) items"
        errorMessage = nil
    }

    func sessionDir(for session: PersonalIOSSession) -> URL? {
        Self.sessionDirectory(for: session.sessionId)
    }

    func archiveURL(for session: PersonalIOSSession) -> URL? {
        sessionDir(for: session)?.appendingPathComponent(session.archiveFilename)
    }

    func pdfURL(for record: PersonalIOSKeyRecord, session: PersonalIOSSession) -> URL? {
        sessionDir(for: session)?.appendingPathComponent(record.filename)
    }

    func buildReceiptURL(for session: PersonalIOSSession) -> URL? {
        guard let dir = sessionDir(for: session) else { return nil }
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
        let out = dir.appendingPathComponent("\(KeyCardPDF.nameSlug(session.vaultName))-\(session.setId).batonsetup")
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? enc.encode(manifest) else { return nil }
        try? data.write(to: out, options: [.atomic, .completeFileProtection])
        return out
    }

    func markExported(_ id: UUID) {
        guard case .exportKeys(var session) = stage,
              let idx = session.keyFiles.firstIndex(where: { $0.id == id }) else { return }
        session.keyFiles[idx].exported = true
        do { try Self.writeSessionMetadata(session) } catch { errorMessage = error.localizedDescription }
        stage = .exportKeys(session)
    }

    func markArchiveExported() {
        guard case .exportKeys(var session) = stage else { return }
        session.archiveExported = true
        do { try Self.writeSessionMetadata(session) } catch { errorMessage = error.localizedDescription }
        stage = .exportKeys(session)
    }

    func sealPersonalVault() {
        guard canSeal else { return }
        let setId = hostedManifest?.setId ?? BatonCardPayload.randomSetId()
        let createdDate = hostedManifest?.createdDate ?? Self.todayISO()
        let name = effectiveVaultName
        let slug = KeyCardPDF.nameSlug(name)
        let n = threshold
        let m = totalKeys
        let labels = keyLabels
        let specs = (0..<m).map { PersonalKeySpec(index: $0 + 1, label: labels[$0]) }
        let chosenMode = inputMode
        let noteCopy = noteText
        let noteName = ZipArchiveWriter.sanitizeNoteFilename(noteFilename)
        let urls = selectedSourceURLs
        let hosted = hostedManifest?.hosted ?? false
        let handoffId = hostedManifest?.handoffId
        let accountId = hostedManifest?.accountId
        let vaultUid = hostedManifest?.vaultUid

        let sessionId = UUID().uuidString
        guard let dir = Self.sessionDirectory(for: sessionId) else {
            errorMessage = "Could not create protected local session storage."
            return
        }

        errorMessage = nil
        stage = .sealing
        let model = self

        Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            var ok = false
            // Prefix `baton-create-` matches UnlockModel.purgeAllStaleTempFolders() for crash recovery.
            let scratchDir = fm.temporaryDirectory.appendingPathComponent("baton-create-pv-\(UUID().uuidString)", isDirectory: true)
            let tempZipURL = scratchDir.appendingPathComponent("plain.zip")
            defer {
                UnlockModel.secureRemoveDirectory(scratchDir)
                if !ok { Self.wipeDirectory(dir) }
            }
            do {
                try fm.createDirectory(
                    at: scratchDir,
                    withIntermediateDirectories: true,
                    attributes: [.posixPermissions: 0o700, .protectionKey: FileProtectionType.complete]
                )
                try fm.createDirectory(
                    at: dir,
                    withIntermediateDirectories: true,
                    attributes: [
                        .posixPermissions: 0o700,
                        .protectionKey: FileProtectionType.complete,
                    ]
                )
                Self.excludeFromBackup(dir)

                let kp = try AgeCrypto.generateKeypair()
                var secretBytes = kp.secretBytes
                defer { ShamirSecretSharing.zeroize(&secretBytes) }

                let archiveFilename = "\(slug)-\(setId).zip.age"
                let archiveURL = dir.appendingPathComponent(archiveFilename)
                let size: UInt64
                let sha256: String

                switch chosenMode {
                case .privateNote:
                    var noteData = Data(noteCopy.utf8)
                    defer { AgeCrypto.zeroizeData(&noteData) }
                    guard noteData.count <= BatonZipLimits.maxPrivateNoteBytes else {
                        throw ZipWriteError.ioError("Private note exceeds the 256 KiB limit.")
                    }
                    var plainZip = try ZipArchiveWriter.writePlainInMemory(entries: [(name: noteName, data: noteData)])
                    defer { AgeCrypto.zeroizeData(&plainZip) }
                    let sealed = try AgeCrypto.encrypt(plainZip, recipientPublicKey: kp.publicKey)
                    AgeCrypto.zeroizeData(&plainZip)
                    AgeCrypto.zeroizeData(&noteData)
                    try sealed.write(to: archiveURL, options: [.atomic, .completeFileProtection])
                    size = UInt64(sealed.count)
                    sha256 = AgeCrypto.sha256Hex(of: sealed)
                case .files:
                    let selection = try ZipArchiveWriter.prepare(urls: urls, coordinateReads: true)
                    _ = try ZipArchiveWriter.writePlain(selection: selection, to: tempZipURL, coordinateReads: true)
                    try AgeCrypto.encryptFile(inputURL: tempZipURL, outputURL: archiveURL, recipientPublicKey: kp.publicKey)
                    try? UnlockModel.shredAndRemoveFile(at: tempZipURL)
                    let digest = try AgeCrypto.sha256Hex(fileAt: archiveURL)
                    size = digest.size
                    sha256 = digest.sha256
                }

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

                var keyRecords: [PersonalIOSKeyRecord] = []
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
                    let pdfURL = dir.appendingPathComponent(k.pdfFilename)
                    try pdfData.write(to: pdfURL, options: [.atomic, .completeFileProtection])
                    try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: pdfURL.path)
                    Self.excludeFromBackup(pdfURL)
                    keyRecords.append(PersonalIOSKeyRecord(
                        id: UUID(),
                        keyIndex: k.spec.index,
                        label: k.spec.displayTitle,
                        filename: k.pdfFilename,
                        exported: false
                    ))
                }

                var session = PersonalIOSSession(
                    sessionId: sessionId,
                    setId: setId,
                    createdDate: createdDate,
                    vaultName: name,
                    threshold: n,
                    totalKeys: m,
                    keyLabels: labels,
                    publicKey: kp.publicKey,
                    ciphertextSize: size,
                    ciphertextSha256: sha256,
                    archiveFilename: archiveFilename,
                    testedGroups: keySet.testedGroups,
                    hosted: hosted,
                    handoffId: handoffId,
                    uploadConfirmed: false,
                    archiveExported: false,
                    handoffStaged: false,
                    handoffError: nil,
                    keyFiles: keyRecords
                )
                // Persist recoverable session metadata BEFORE staging hosted handoff so a crash
                // can never orphan recovery Key PDFs. Once written, preserve the session directory!
                try Self.writeSessionMetadata(session)
                ok = true

                if hosted, let hid = handoffId {
                    if HandoffStore.isAppGroupAvailable {
                        do {
                            _ = try HandoffStore.stagePersonalVault(
                                encryptedSourceURL: archiveURL,
                                mode: "create",
                                updateKind: nil,
                                accountId: accountId,
                                vaultUid: vaultUid,
                                setId: setId,
                                handoffId: hid,
                                publicKey: kp.publicKey,
                                fileName: archiveFilename,
                                ciphertextSize: size,
                                ciphertextSha256: sha256
                            )
                            session.handoffStaged = true
                        } catch {
                            session.handoffError = "Could not stage upload for Baton Keys: \(error.localizedDescription)"
                        }
                    } else {
                        session.handoffError = "App Group storage is unavailable. Save your .zip.age file and upload it via Baton Keys."
                    }
                    try? Self.writeSessionMetadata(session)
                }

                await MainActor.run {
                    model.noteText = ""
                    model.selectedSourceURLs = []
                    model.selectedSourceLabel = ""
                    model.releaseScoped()
                    model.stage = .exportKeys(session)
                }
            } catch {
                await MainActor.run {
                    model.errorMessage = error.localizedDescription
                    model.stage = .configure
                }
            }
        }
    }

    func clearAndFinish() {
        if case .exportKeys(let session) = stage, let dir = Self.sessionDirectory(for: session.sessionId) {
            Self.wipeDirectory(dir)
            if let hid = session.handoffId {
                HandoffStore.clearPersonalHandoff(for: session.setId, matchingHandoffId: hid)
            }
        }
        if let meta = Self.activeMetaURL {
            try? UnlockModel.shredAndRemoveFile(at: meta)
        }
        resetInputs()
        hostedManifest = nil
        stage = .configure
        isActive = false
    }

    private func resetInputs() {
        noteText = ""
        noteFilename = "secret-note.txt"
        selectedSourceURLs = []
        selectedSourceLabel = ""
        errorMessage = nil
        releaseScoped()
    }

    private func releaseScoped() {
        for u in scopedURLs { u.stopAccessingSecurityScopedResource() }
        scopedURLs.removeAll()
    }

    private nonisolated static var sessionsRoot: URL? {
        guard let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return nil
        }
        let dir = base.appendingPathComponent("BatonLock/PersonalSessions", isDirectory: true)
        try? FileManager.default.createDirectory(
            at: dir,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700, .protectionKey: FileProtectionType.complete]
        )
        excludeFromBackup(dir)
        return dir
    }

    private nonisolated static func sessionDirectory(for id: String) -> URL? {
        sessionsRoot?.appendingPathComponent(id, isDirectory: true)
    }

    private nonisolated static var activeMetaURL: URL? {
        sessionsRoot?.appendingPathComponent("active-personal.json")
    }

    private nonisolated static func writeSessionMetadata(_ session: PersonalIOSSession) throws {
        guard let url = Self.activeMetaURL else {
            throw ZipWriteError.ioError("Could not locate local session storage.")
        }
        let data = try JSONEncoder().encode(session)
        try data.write(to: url, options: [.atomic, .completeFileProtection])
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        Self.excludeFromBackup(url)
    }

    private func persistSession(_ session: PersonalIOSSession) {
        do {
            try Self.writeSessionMetadata(session)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func restoreSessionIfPresent() {
        guard let url = Self.activeMetaURL,
              let data = try? Data(contentsOf: url),
              let session = try? JSONDecoder().decode(PersonalIOSSession.self, from: data),
              let dir = Self.sessionDirectory(for: session.sessionId),
              FileManager.default.fileExists(atPath: dir.path) else { return }
        stage = .exportKeys(session)
        isActive = true
    }

    private nonisolated static func wipeDirectory(_ dir: URL) {
        let fm = FileManager.default
        if let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
            for f in items { try? UnlockModel.shredAndRemoveFile(at: f) }
        }
        try? fm.removeItem(at: dir)
    }

    private nonisolated static func excludeFromBackup(_ url: URL) {
        var m = url
        var rv = URLResourceValues()
        rv.isExcludedFromBackup = true
        try? m.setResourceValues(rv)
    }

    private static func todayISO() -> String {
        let df = DateFormatter()
        df.calendar = Calendar(identifier: .gregorian)
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "yyyy-MM-dd"
        return df.string(from: Date())
    }
}

struct HardenedNoteTextViewIOS: UIViewRepresentable {
    @Binding var text: String

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UITextView {
        let tv = UITextView()
        tv.delegate = context.coordinator
        tv.autocorrectionType = .no
        tv.autocapitalizationType = .none
        tv.spellCheckingType = .no
        tv.smartQuotesType = .no
        tv.smartDashesType = .no
        tv.smartInsertDeleteType = .no
        tv.inlinePredictionType = .no
        tv.font = UIFont.monospacedSystemFont(ofSize: 13.5, weight: .regular)
        tv.backgroundColor = .clear
        tv.text = text
        return tv
    }

    func updateUIView(_ uiView: UITextView, context: Context) {
        if uiView.text != text {
            uiView.text = text
        }
        uiView.undoManager?.removeAllActions()
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: HardenedNoteTextViewIOS
        init(_ parent: HardenedNoteTextViewIOS) { self.parent = parent }
        func textViewDidChange(_ textView: UITextView) {
            parent.text = textView.text ?? ""
            textView.undoManager?.removeAllActions()
        }
    }
}

struct PersonalVaultIOSView: View {
    @ObservedObject var model: PersonalVaultIOSModel
    @Environment(\.scenePhase) private var scenePhase
    @State private var showFileImporter = false
    private enum ShareTarget: Identifiable {
        case archive(URL)
        case key(UUID, URL)
        case receipt(URL)

        var id: String {
            switch self {
            case .archive(let u): return "archive-\(u.path)"
            case .key(let kid, _): return "key-\(kid.uuidString)"
            case .receipt(let u): return "receipt-\(u.path)"
            }
        }
        var url: URL {
            switch self {
            case .archive(let u), .key(_, let u), .receipt(let u): return u
            }
        }
    }
    private struct ArchiveExportURL: Identifiable {
        let id = UUID()
        let url: URL
    }
    @State private var archiveExportTarget: ArchiveExportURL?
    @State private var shareTarget: ShareTarget?
    @State private var showClearConfirm = false
    @State private var showReceiptInfo = false

    var body: some View {
        ZStack {
            VStack(alignment: .leading, spacing: 14) {
                if let err = model.errorMessage {
                    Text(err)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Heirloom.crimson)
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 12).fill(Heirloom.crimsonSoft))
                }

                switch model.stage {
                case .configure:
                    configureView
                case .sealing:
                    VStack(spacing: 12) {
                        ProgressView()
                        Text("Encrypting vault and verifying \(model.threshold)-of-\(model.totalKeys) keys…")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(Heirloom.ink)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 32)
                case .exportKeys(let session):
                    exportKeysView(session: session)
                }
            }

            if scenePhase != .active && model.inputMode == .privateNote && model.stage == .configure {
                RoundedRectangle(cornerRadius: 18)
                    .fill(Heirloom.parchment)
                    .overlay(
                        VStack(spacing: 8) {
                            Image(systemName: "lock.shield.fill")
                                .font(.system(size: 28))
                                .foregroundStyle(Heirloom.emerald)
                            Text("Private Note hidden")
                                .font(Heirloom.serif(18, weight: .semibold))
                                .foregroundStyle(Heirloom.ink)
                        }
                    )
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background {
                model.wipeDraftOnBackground()
            }
        }
        .fileImporter(isPresented: $showFileImporter, allowedContentTypes: [.item, .folder], allowsMultipleSelection: true) { res in
            if case .success(let urls) = res, !urls.isEmpty {
                model.setSelectedSources(urls)
            }
        }
        .sheet(item: $archiveExportTarget) { target in
            DocumentExportSheet(url: target.url) { saved in
                if saved {
                    model.markArchiveExported()
                }
            }
        }
        .sheet(item: $shareTarget) { target in
            ShareSheet(items: [target.url]) { completed in
                guard completed else { return }
                switch target {
                case .archive:
                    break
                case .key(let keyId, _):
                    model.markExported(keyId)
                case .receipt:
                    break
                }
            }
        }
        .sheet(isPresented: $showReceiptInfo) {
            NavigationStack {
                VStack(alignment: .leading, spacing: 12) {
                    Text("What is the vault receipt?")
                        .font(Heirloom.serif(22, weight: .semibold))
                        .foregroundStyle(Heirloom.ink)
                    Text("An optional, non-secret metadata file (.batonsetup) with no keys or vault contents. Use it to host and monitor this vault on batonkeys.com (redundant storage and automatic integrity checks), or drop it back into Baton Lock later to update your vault’s contents without printing new keys.")
                        .font(.system(size: 15))
                        .foregroundStyle(Heirloom.muted)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Heirloom.parchment.ignoresSafeArea())
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { showReceiptInfo = false }
                    }
                }
            }
            .presentationDetents([.medium])
        }
        .alert("Clear local copies?", isPresented: $showClearConfirm) {
            Button("Keep Working", role: .cancel) {}
            Button("Delete Local Vault & Key Copies", role: .destructive) {
                model.clearAndFinish()
            }
        } message: {
            if case .exportKeys(let s) = model.stage {
                let unsavedKeys = s.keyFiles.filter { !$0.exported }.count
                let archiveSaved = s.archiveExported || s.uploadConfirmed
                if !archiveSaved {
                    Text("WARNING: You have not saved or confirmed uploading the encrypted vault file (\(s.archiveFilename)). Clearing now will permanently delete the ONLY copy of your vault\(unsavedKeys > 0 ? " and \(unsavedKeys) unsaved key(s)" : "").")
                } else if unsavedKeys > 0 {
                    Text("\(unsavedKeys) of \(s.totalKeys) Key PDFs have not been shared or printed yet. Clearing now overwrites and deletes all local copies from Baton Lock.")
                } else {
                    Text("This overwrites and deletes temporary Key PDFs and the local vault copy from Baton Lock.")
                }
            } else {
                Text("This overwrites and deletes temporary copies from Baton Lock.")
            }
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
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Button {
                    model.wipeDraftOnBackground()
                    model.isActive = false
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 12, weight: .semibold))
                        Text("Back")
                            .font(.system(size: 13.5, weight: .medium))
                    }
                    .foregroundStyle(Heirloom.muted)
                }
                .buttonStyle(.plain)
                .padding(.bottom, 2)

                Text("PERSONAL VAULT · STEP 1 OF 2")
                    .font(.system(size: 10.5, weight: .bold))
                    .tracking(1.0)
                    .foregroundStyle(Heirloom.brass)
                Text("Configure your vault & keys")
                    .font(Heirloom.serif(24, weight: .regular))
                    .foregroundStyle(Heirloom.ink)
            }

            Text("Any \(model.threshold) of \(model.totalKeys) keys will unlock this vault. No check-ins or trustees—keep a copy of the encrypted .zip.age file alongside your keys.")
                .font(.system(size: 13))
                .foregroundStyle(Heirloom.muted)

            VStack(alignment: .leading, spacing: 6) {
                Text("VAULT NAME")
                    .font(.system(size: 10, weight: .bold))
                    .tracking(0.8)
                    .foregroundStyle(Heirloom.subtle)
                TextField("e.g., Bitcoin Cold Storage", text: $model.vaultName)
                    .textFieldStyle(.roundedBorder)
            }

            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Unlock rule")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Heirloom.ink)
                    Spacer()
                    Picker("Unlock rule", selection: Binding(
                        get: { model.rulePreset },
                        set: { model.selectRulePreset($0) }
                    )) {
                        ForEach(PersonalIOSRulePreset.allCases) { preset in
                            Text(preset.rawValue).tag(preset)
                        }
                    }
                    .pickerStyle(.menu)
                    .tint(Heirloom.emerald)
                }

                if model.rulePreset == .custom {
                    VStack(spacing: 8) {
                        Stepper("Keys needed (n): \(model.threshold)", value: $model.threshold, in: 2...model.totalKeys)
                        Stepper("Total keys (m): \(model.totalKeys)", value: $model.totalKeys, in: 2...BatonKeyGenerator.maxPersonalKeys)
                            .onChange(of: model.totalKeys) { _, _ in model.syncLabels() }
                    }
                    .padding(12)
                    .background(RoundedRectangle(cornerRadius: 12).fill(Heirloom.vellum))
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(Heirloom.stoneLine, lineWidth: 1))
                }

                if model.threshold == model.totalKeys {
                    Text("All \(model.totalKeys) keys will be required—losing even one key permanently locks this vault.")
                        .font(.system(size: 12.5))
                        .foregroundStyle(Heirloom.brassInk)
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 10).fill(Heirloom.brassSoft))
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("OPTIONAL KEY LABELS (PRINTED ONLY ON EACH KEY’S PDF)")
                    .font(.system(size: 10, weight: .bold))
                    .tracking(0.8)
                    .foregroundStyle(Heirloom.subtle)
                ForEach(0..<model.totalKeys, id: \.self) { i in
                    HStack(spacing: 8) {
                        Text("Key \(i + 1)")
                            .font(.system(size: 12.5, weight: .medium, design: .monospaced))
                            .foregroundStyle(Heirloom.muted)
                            .frame(width: 48, alignment: .leading)
                        TextField("e.g., Home Safe, Bank Box", text: Binding(
                            get: { i < model.keyLabels.count ? model.keyLabels[i] : "" },
                            set: { val in
                                model.syncLabels()
                                if i < model.keyLabels.count { model.keyLabels[i] = val }
                            }
                        ))
                        .textFieldStyle(.roundedBorder)
                    }
                }
            }

            Button {
                model.errorMessage = nil
                model.configureStep = 2
            } label: {
                HStack(spacing: 6) {
                    Text("Next: Add contents")
                    Image(systemName: "arrow.right")
                        .font(.system(size: 12, weight: .semibold))
                }
            }
            .buttonStyle(EmeraldPillButtonStyle(fullWidth: true))
        }
    }

    private var configureStep2View: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Button {
                    model.errorMessage = nil
                    model.configureStep = 1
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 12, weight: .semibold))
                        Text("Back")
                            .font(.system(size: 13.5, weight: .medium))
                    }
                    .foregroundStyle(Heirloom.muted)
                }
                .buttonStyle(.plain)

                Spacer()

                Text("\(model.effectiveVaultName) · \(model.threshold) of \(model.totalKeys)")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Heirloom.muted)
                    .lineLimit(1)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(Heirloom.vellum))
                    .overlay(Capsule().stroke(Heirloom.stoneLine, lineWidth: 1))
            }

            VStack(alignment: .leading, spacing: 3) {
                Text("PERSONAL VAULT · STEP 2 OF 2")
                    .font(.system(size: 10.5, weight: .bold))
                    .tracking(1.0)
                    .foregroundStyle(Heirloom.brass)
                Text("Add vault contents")
                    .font(Heirloom.serif(24, weight: .regular))
                    .foregroundStyle(Heirloom.ink)
            }

            Picker("Contents", selection: $model.inputMode) {
                ForEach(PersonalIOSInputMode.allCases, id: \.self) { m in
                    Text(m.rawValue).tag(m)
                }
            }
            .pickerStyle(.segmented)

            if model.inputMode == .privateNote {
                if !model.selectedSourceURLs.isEmpty {
                    personalCrossTabWarningIOS(
                        title: "Selected files won’t be included.",
                        body: "Vaults hold either a note or files—not both. Sealing here encrypts only your Private Note.",
                        clearLabel: "Clear files"
                    ) {
                        model.clearSelectedSources()
                    }
                }
                Text("For your safety, switching away from Baton Lock clears any unsaved note draft.")
                    .font(.system(size: 12))
                    .foregroundStyle(Heirloom.muted)
                HardenedNoteTextViewIOS(text: $model.noteText)
                    .frame(height: 220)
                    .padding(8)
                    .background(RoundedRectangle(cornerRadius: 12).fill(Heirloom.vellum))
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(Heirloom.stoneLine, lineWidth: 1))
                Text("\(model.noteByteCount) / \(BatonZipLimits.maxPrivateNoteBytes) B")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(model.noteExceedsLimit ? Heirloom.crimson : Heirloom.subtle)
            } else {
                if model.hasNoteDraft {
                    personalCrossTabWarningIOS(
                        title: "Private Note won’t be included.",
                        body: "Vaults hold either files or a note—not both. Sealing here encrypts only your selected files and discards the unsaved note.",
                        clearLabel: "Clear note"
                    ) {
                        model.clearNoteDraft()
                    }
                }
                Button {
                    showFileImporter = true
                } label: {
                    Label(model.selectedSourceLabel.isEmpty ? "Choose files or folder" : model.selectedSourceLabel, systemImage: "folder.badge.plus")
                }
                .buttonStyle(VellumPillButtonStyle(fullWidth: true))
            }

            Button {
                model.sealPersonalVault()
            } label: {
                Label("Encrypt & Make \(model.totalKeys) Keys", systemImage: "lock.shield.fill")
            }
            .buttonStyle(EmeraldPillButtonStyle(fullWidth: true))
            .disabled(!model.canSeal)
        }
    }

    private func personalCrossTabWarningIOS(
        title: String,
        body: String,
        clearLabel: String,
        onClear: @escaping () -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 13))
                    .foregroundStyle(Heirloom.brass)
                    .padding(.top, 1)
                Text("\(Text(title).fontWeight(.semibold)) \(body)")
                    .font(.system(size: 12.5))
                    .foregroundStyle(Heirloom.brassInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button(clearLabel, action: onClear)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Heirloom.brassInk)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Capsule().fill(Heirloom.vellum))
                .overlay(Capsule().stroke(Heirloom.brassLine, lineWidth: 1))
                .buttonStyle(.plain)
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Heirloom.brassSoft))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Heirloom.brassLine, lineWidth: 1))
    }

    private func exportKeysView(session: PersonalIOSSession) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("VAULT ENCRYPTED · SET \(session.setId)")
                    .font(.system(size: 10.5, weight: .bold))
                    .tracking(1.0)
                    .foregroundStyle(Heirloom.emerald)
                Text(session.vaultName)
                    .font(Heirloom.serif(22, weight: .regular))
                    .foregroundStyle(Heirloom.ink)
                Text("Verified \(session.testedGroups) combinations (\(session.threshold) of \(session.totalKeys) unlock).")
                    .font(.system(size: 13))
                    .foregroundStyle(Heirloom.muted)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 14).fill(Heirloom.emeraldSoft))

            if let url = model.archiveURL(for: session) {
                Button {
                    archiveExportTarget = ArchiveExportURL(url: url)
                } label: {
                    Label(
                        session.archiveExported ? "Encrypted Vault Saved to Files (.zip.age) ✓" : "Save Encrypted Vault to Files (.zip.age)",
                        systemImage: session.archiveExported ? "checkmark.circle.fill" : "folder.badge.plus"
                    )
                }
                .buttonStyle(EmeraldPillButtonStyle(fullWidth: true))
            }

            if let herr = session.handoffError {
                Text(herr)
                    .font(.system(size: 12.5))
                    .foregroundStyle(Heirloom.brassInk)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Heirloom.brassSoft))
            }

            if session.hosted, session.handoffStaged, let hid = session.handoffId, let deepLink = HandoffStore.personalUploadDeepLink(setId: session.setId, handoffId: hid) {
                Button {
                    UIApplication.shared.open(deepLink)
                } label: {
                    Label(session.uploadConfirmed ? "Uploaded to Baton Keys ✓" : "Upload to Baton Keys", systemImage: "arrow.up.circle.fill")
                }
                .buttonStyle(VellumPillButtonStyle(fullWidth: true))
            }

            ForEach(session.keyFiles) { rec in
                HStack {
                    Image(systemName: rec.exported ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(rec.exported ? Heirloom.emerald : Heirloom.subtle)
                    Text("Key \(rec.keyIndex) of \(session.totalKeys) · \(rec.label)")
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(Heirloom.ink)
                    Spacer()
                    Button("Share / Print") {
                        if let u = model.pdfURL(for: rec, session: session) {
                            shareTarget = .key(rec.id, u)
                        }
                    }
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Heirloom.emerald)
                }
                .padding(12)
                .background(RoundedRectangle(cornerRadius: 12).fill(Heirloom.vellum))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(Heirloom.stoneLine, lineWidth: 1))
            }

            HStack(spacing: 8) {
                Button {
                    if let r = model.buildReceiptURL(for: session) {
                        shareTarget = .receipt(r)
                    }
                } label: {
                    Label("Save Vault Receipt (.batonsetup)", systemImage: "doc.badge.gearshape")
                }
                .buttonStyle(VellumPillButtonStyle(fullWidth: true))

                Button {
                    showReceiptInfo = true
                } label: {
                    Image(systemName: "info.circle")
                        .font(.system(size: 18, weight: .medium))
                        .foregroundStyle(Heirloom.muted)
                        .frame(width: 40, height: 40)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("What is the vault receipt?")
            }

            let canFinishSafely = session.archiveExported || session.uploadConfirmed
            Button {
                showClearConfirm = true
            } label: {
                Text(canFinishSafely ? "Clear Local Copies & Finish" : "Discard Unsaved Vault & Keys…")
            }
            .buttonStyle(VellumPillButtonStyle(fullWidth: true))
        }
    }
}
