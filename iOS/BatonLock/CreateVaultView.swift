import BatonCardCore
import BatonZipCore
import SwiftUI
import UniformTypeIdentifiers

struct CreateVaultView: View {
    @ObservedObject var model: CreateVaultModel
    @Environment(\.scenePhase) private var scenePhase
    var onStartPersonal: (() -> Void)? = nil
    var onLoadPersonalManifest: ((BatonSetupManifest) -> Void)? = nil
    var onSwitchToUnlock: () -> Void

    @State private var showSetupImporter = false
    @State private var showFolderImporter = false
    @State private var showFilesImporter = false
    @State private var showDiscardConfirm = false
    @State private var showReturnPreviousConfirm = false
    @State private var shareItem: ExportURL?
    @State private var exportArchiveItem: ExportURL?
    @State private var openKeysFallbackNote = false
    @State private var showFullRecipientKey = false
    @State private var showUnlockRuleSheet = false
    @State private var inheritanceFlowSelected = false
    @State private var vaultInfoSheet: VaultTypeInfo?

    private enum VaultTypeInfo: String, Identifiable {
        case inheritance
        case personal
        var id: String { rawValue }
    }

    private struct ExportURL: Identifiable {
        let id = UUID()
        let url: URL
    }

    var body: some View {
        ZStack {
        VStack(alignment: .leading, spacing: 16) {
            if let err = model.errorMessage {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Heirloom.crimson)
                        .padding(.top, 1)
                    Text(err)
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(Heirloom.crimson)
                    Spacer()
                    Button {
                        model.errorMessage = nil
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(Heirloom.crimson.opacity(0.7))
                    }
                    .buttonStyle(.plain)
                }
                .padding(13)
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Heirloom.crimsonSoft))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Heirloom.crimsonLine, lineWidth: 1))
            }

            switch model.stage {
            case .needSetup:
                needSetupView
            case .readyToSeal:
                readyToSealView
            case .sealing:
                sealingView
            case .handoffUpload:
                handoffUploadView
            case .sendKeys:
                sendKeysView
            case .allDone:
                allDoneView
            }

            if model.stage == .needSetup || model.stage == .allDone {
                Divider().overlay(Heirloom.stoneLine).padding(.top, 4)
                HStack {
                    Spacer()
                    Button {
                        onSwitchToUnlock()
                    } label: {
                        Text("Opening a vault instead? **Open a vault →**")
                            .font(.system(size: 13))
                            .foregroundStyle(Heirloom.muted)
                    }
                    .buttonStyle(.plain)
                    Spacer()
                }
            }
        }

        if scenePhase != .active && model.inputMode == .privateNote && model.stage == .readyToSeal {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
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
                model.wipeNoteDraftOnBackground()
            }
        }
        .fileImporter(
            isPresented: $showSetupImporter,
            allowedContentTypes: [.data, .json, .item],
            allowsMultipleSelection: false
        ) { result in
            if case .success(let urls) = result, let url = urls.first {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                do {
                    let loaded = try BatonSetupManifest.load(from: url)
                    if loaded.isPersonal {
                        if let handler = onLoadPersonalManifest {
                            handler(loaded)
                        } else {
                            model.errorMessage = "Personal Vault setup files must be opened in Personal Vault mode."
                        }
                    } else {
                        model.requestLoadManifest(loaded)
                    }
                } catch {
                    model.errorMessage = error.localizedDescription
                }
            }
        }
        .fileImporter(
            isPresented: $showFolderImporter,
            allowedContentTypes: [.folder],
            allowsMultipleSelection: false
        ) { result in
            if case .success(let urls) = result, !urls.isEmpty {
                model.setSelectedSources(urls)
            }
        }
        .fileImporter(
            isPresented: $showFilesImporter,
            allowedContentTypes: [.item],
            allowsMultipleSelection: true
        ) { result in
            if case .success(let urls) = result, !urls.isEmpty {
                model.setSelectedSources(urls)
            }
        }
        .sheet(item: $shareItem) { item in
            ShareSheet(items: [item.url])
        }
        .sheet(item: $exportArchiveItem) { item in
            DocumentExportSheet(url: item.url)
        }
        .sheet(isPresented: $showUnlockRuleSheet) {
            unlockRuleSheet
        }
        .sheet(item: $vaultInfoSheet) { kind in
            vaultTypeInfoSheet(kind)
                .presentationDetents([.medium])
        }
        .onChange(of: model.manifest?.setId) { _, _ in
            showUnlockRuleSheet = false
        }
        .confirmationDialog(
            "Return to previous screen?",
            isPresented: $showReturnPreviousConfirm,
            titleVisibility: .visible
        ) {
            Button("Discard & choose contents again", role: .destructive) {
                model.returnToPreviousStep()
            }
            Button("Keep going", role: .cancel) {}
        } message: {
            Text("This clears the encrypted file and local recovery key PDFs generated in this step so you can choose different contents. Any Private Note already sealed cannot be restored here.")
        }
        .confirmationDialog(
            "Discard keys and start over?",
            isPresented: $showDiscardConfirm,
            titleVisibility: .visible
        ) {
            Button("Discard keys & start over", role: .destructive) {
                inheritanceFlowSelected = false
                model.discardAndReset()
            }
            Button("Keep going", role: .cancel) {}
        } message: {
            Text("This clears the encrypted file and local recovery key PDFs from this device. Your trustees and account on Baton Keys are unchanged.")
        }
        .alert(
            "Replace unfinished vault setup?",
            isPresented: Binding(
                get: { model.pendingReplacementManifest != nil },
                set: { if !$0 { model.cancelReplaceWithPendingManifest() } }
            )
        ) {
            Button("Discard unsent keys & load new setup", role: .destructive) {
                model.confirmReplaceWithPendingManifest()
            }
            Button("Keep current keys", role: .cancel) {
                model.cancelReplaceWithPendingManifest()
            }
        } message: {
            Text("You still have unsent recovery key PDFs from your current vault. Loading a new setup will permanently destroy them.")
        }
    }

    // MARK: - Stage 1: Choose Vault Type / Need Setup Manifest

    private var needSetupView: some View {
        VStack(alignment: .leading, spacing: 14) {
            if !inheritanceFlowSelected && onStartPersonal != nil {
                VStack(alignment: .leading, spacing: 6) {
                    Text("CREATE A VAULT · OFFLINE")
                        .font(.system(size: 11, weight: .bold))
                        .tracking(1.0)
                        .foregroundStyle(Heirloom.brass)
                    Text("Choose a vault type")
                        .font(Heirloom.serif(27, weight: .regular))
                        .foregroundStyle(Heirloom.ink)
                }

                vaultTypeCardIOS(
                    title: "Inheritance Vault",
                    icon: "person.2.fill",
                    iconTint: Heirloom.emerald,
                    iconBg: Heirloom.emeraldSoft,
                    summary: "Create a vault for Baton Keys digital inheritance. Your encrypted vault is stored redundantly by Baton Keys, and your trustees hold the keys and are notified if you stop checking in.",
                    infoKind: .inheritance,
                    buttonTitle: "Start Inheritance Vault",
                    isPrimary: true
                ) {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        inheritanceFlowSelected = true
                    }
                }

                if let onStartPersonal {
                    vaultTypeCardIOS(
                        title: "Personal Vault",
                        icon: "key.horizontal.fill",
                        iconTint: Heirloom.brass,
                        iconBg: Heirloom.brassSoft,
                        summary: "Create a standalone vault unlocked with your own n-of-m keys, with optional storage and monitoring through a Baton Keys account.",
                        infoKind: .personal,
                        buttonTitle: "Create Personal Vault",
                        isPrimary: false
                    ) {
                        onStartPersonal()
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    if onStartPersonal != nil {
                        Button {
                            withAnimation(.easeInOut(duration: 0.18)) {
                                inheritanceFlowSelected = false
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "chevron.left")
                                    .font(.system(size: 12, weight: .semibold))
                                Text("Change vault type")
                                    .font(.system(size: 13, weight: .medium))
                            }
                            .foregroundStyle(Heirloom.muted)
                        }
                        .buttonStyle(.plain)
                        .padding(.bottom, 2)
                    }
                    Text("INHERITANCE VAULT · STEP 1")
                        .font(.system(size: 11, weight: .bold))
                        .tracking(1.0)
                        .foregroundStyle(Heirloom.emerald)
                    Text("Start from Baton Keys")
                        .font(Heirloom.serif(27, weight: .regular))
                        .foregroundStyle(Heirloom.ink)
                    Text("Open Baton Keys on this iPhone and tap “Open Baton Lock” in Vault & Keys—your trustee list loads automatically with no file downloads.")
                        .font(.system(size: 14.5))
                        .foregroundStyle(Heirloom.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }

                VStack(alignment: .leading, spacing: 12) {
                    Text("Using batonkeys.com in Safari?")
                        .font(.system(size: 14.5, weight: .semibold))
                        .foregroundStyle(Heirloom.ink)
                    Text("If you downloaded a .batonsetup file from the website, pick it here to load your trustees offline.")
                        .font(.system(size: 13.5))
                        .foregroundStyle(Heirloom.muted)

                    Button {
                        showSetupImporter = true
                    } label: {
                        Label("Choose .batonsetup file", systemImage: "doc.badge.plus")
                    }
                    .buttonStyle(VellumPillButtonStyle(fullWidth: true))
                }
                .padding(16)
                .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Heirloom.vellum))
                .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(Heirloom.stoneLine, lineWidth: 1))
            }
        }
    }

    private func vaultTypeCardIOS(
        title: String,
        icon: String,
        iconTint: Color,
        iconBg: Color,
        summary: String,
        infoKind: VaultTypeInfo,
        buttonTitle: String,
        isPrimary: Bool,
        action: @escaping () -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(alignment: .center, spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(iconBg)
                        .frame(width: 32, height: 32)
                    Image(systemName: icon)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(iconTint)
                }
                Text(title)
                    .font(Heirloom.serif(19, weight: .semibold))
                    .foregroundStyle(Heirloom.ink)
                Spacer()
                Button {
                    vaultInfoSheet = infoKind
                } label: {
                    Image(systemName: "info.circle")
                        .font(.system(size: 17, weight: .medium))
                        .foregroundStyle(Heirloom.muted)
                        .frame(width: 36, height: 36)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("More details about \(title)")
            }

            Text(summary)
                .font(.system(size: 14))
                .foregroundStyle(Heirloom.muted)
                .fixedSize(horizontal: false, vertical: true)

            if isPrimary {
                Button(action: action) {
                    Text(buttonTitle)
                }
                .buttonStyle(EmeraldPillButtonStyle(fullWidth: true))
            } else {
                Button(action: action) {
                    Text(buttonTitle)
                }
                .buttonStyle(VellumPillButtonStyle(fullWidth: true))
            }
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Heirloom.vellum))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(Heirloom.stoneLine, lineWidth: 1))
    }

    private func vaultTypeInfoSheet(_ kind: VaultTypeInfo) -> some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                Text(kind == .inheritance ? "Inheritance Vault" : "Personal Vault")
                    .font(Heirloom.serif(22, weight: .semibold))
                    .foregroundStyle(Heirloom.ink)
                Text(
                    kind == .inheritance
                        ? "Sets up an encrypted vault tied to your Baton Keys check-in schedule and trustee roster—inner circle and outer circle—stored redundantly across two independent locations. Starts on batonkeys.com."
                        : "Encrypt files or a private note offline and split the key into any n-of-m rule—no trustees, check-ins, or account required. Keep the encrypted vault file yourself, or host and monitor it on batonkeys.com."
                )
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
                    Button("Done") { vaultInfoSheet = nil }
                }
            }
        }
    }

    // MARK: - Stage 2: Pick Folder / Files & Encrypt

    private var readyToSealView: some View {
        let isUpdate = model.manifest?.mode == .update
        return VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text(isUpdate ? "STEP 1 OF 2 · VAULT CONTENTS" : "STEP 1 OF 3 · VAULT CONTENTS")
                    .font(.system(size: 11, weight: .bold))
                    .tracking(1.0)
                    .foregroundStyle(Heirloom.emerald)
                Text(isUpdate ? "Choose updated contents" : "Add what you want to protect")
                    .font(Heirloom.serif(27, weight: .regular))
                    .foregroundStyle(Heirloom.ink)
                Text(
                    isUpdate
                        ? "Select your updated files or write an in-memory Private Note. Everything is encrypted offline to your trustees’ existing keys."
                        : "Select a folder or files from Files, or write a Private Note held strictly in memory—everything is encrypted offline before upload."
                )
                    .font(.system(size: 14.5))
                    .foregroundStyle(Heirloom.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }

            // Compact FROM BATON KEYS bar with right-aligned ⓘ (set ID, full roster, and unlock rule inside sheet)
            if let m = model.manifest {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .center, spacing: 10) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("FROM BATON KEYS")
                                .font(.system(size: 10.5, weight: .bold))
                                .tracking(0.9)
                                .foregroundStyle(Heirloom.brass)
                            Text(model.fromBatonKeysSummary)
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(Heirloom.ink)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 6)
                        Button {
                            showUnlockRuleSheet = true
                        } label: {
                            Image(systemName: "info.circle")
                                .font(.system(size: 17, weight: .medium))
                                .foregroundStyle(Heirloom.emerald)
                                .frame(width: 40, height: 40)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Vault setup details and who can unlock")
                    }

                    if m.mode == .update, let pk = m.publicKey {
                        Divider().overlay(Heirloom.stoneLine)
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 6) {
                                Image(systemName: "key.horizontal.fill")
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .foregroundStyle(Heirloom.emerald)
                                Text("Reuses your existing recovery keys—no new Key PDFs to send.")
                                    .font(.system(size: 12.5, weight: .medium))
                                    .foregroundStyle(Heirloom.emerald)
                            }
                            Button {
                                showFullRecipientKey.toggle()
                            } label: {
                                HStack(spacing: 6) {
                                    Text(showFullRecipientKey ? pk : "Recipient key: \(shortPublicKey(pk))")
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundStyle(Heirloom.muted)
                                        .multilineTextAlignment(.leading)
                                        .textSelection(.enabled)
                                    Spacer(minLength: 4)
                                    Text(showFullRecipientKey ? "Hide" : "Verify")
                                        .font(.system(size: 11, weight: .semibold))
                                        .foregroundStyle(Heirloom.emerald)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Heirloom.vellum))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Heirloom.stoneLine, lineWidth: 1))
            }

            // Contents card (Files or Folder | Private Note)
            VStack(alignment: .leading, spacing: 12) {
                Picker("Contents", selection: $model.inputMode) {
                    ForEach(InheritanceIOSInputMode.allCases, id: \.self) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                .pickerStyle(.segmented)

                if model.inputMode == .files {
                    if model.hasNoteDraft {
                        inheritanceCrossTabWarningIOS(
                            title: "Private Note won’t be included.",
                            body: "Vaults hold either files or a note—not both. Encrypting here includes only your selected files and discards the unsaved note.",
                            clearLabel: "Clear note"
                        ) {
                            model.clearNoteDraft()
                        }
                    }

                    if model.isPreparingSources {
                        HStack(spacing: 10) {
                            ProgressView()
                                .tint(Heirloom.emerald)
                            Text("Inspecting selected files…")
                                .font(.system(size: 14, weight: .medium))
                                .foregroundStyle(Heirloom.muted)
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Heirloom.parchment))
                    } else if !model.selectedSourceURLs.isEmpty {
                        HStack(spacing: 12) {
                            Image(systemName: "folder.fill")
                                .font(.system(size: 22))
                                .foregroundStyle(Heirloom.emerald)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(model.sourceLabel)
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundStyle(Heirloom.ink)
                                    .lineLimit(1)
                                Text("\(model.sourceFileCount) \(model.sourceFileCount == 1 ? "file" : "files") · \(Heirloom.formatBytes(model.sourceTotalBytes))")
                                    .font(.system(size: 12.5))
                                    .foregroundStyle(Heirloom.muted)
                            }
                            Spacer()
                            Button("Change") {
                                showFolderImporter = true
                            }
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(Heirloom.emerald)
                        }
                        .padding(12)
                        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Heirloom.parchment))

                        Button {
                            model.startSealing()
                        } label: {
                            Label(isUpdate ? "Encrypt updated vault →" : "Encrypt vault & create keys →", systemImage: "lock.fill")
                        }
                        .buttonStyle(EmeraldPillButtonStyle(fullWidth: true))
                        .disabled(!model.canSeal)
                    } else {
                        Button {
                            showFolderImporter = true
                        } label: {
                            Label("Choose a folder", systemImage: "folder.badge.plus")
                        }
                        .buttonStyle(EmeraldPillButtonStyle(fullWidth: true))

                        Button {
                            showFilesImporter = true
                        } label: {
                            Label("Or pick individual files", systemImage: "doc.on.doc")
                        }
                        .buttonStyle(VellumPillButtonStyle(fullWidth: true))
                    }
                } else {
                    if model.hasSelectedFiles {
                        inheritanceCrossTabWarningIOS(
                            title: "Selected files won’t be included.",
                            body: "Vaults hold either a note or files—not both. Encrypting here includes only your Private Note.",
                            clearLabel: "Clear files"
                        ) {
                            model.clearSelectedSources()
                        }
                    }

                    Text("In-memory Private Note (never written to disk). Switching away from Baton Lock clears any unsaved draft.")
                        .font(.system(size: 12))
                        .foregroundStyle(Heirloom.muted)
                        .fixedSize(horizontal: false, vertical: true)

                    HardenedNoteTextViewIOS(text: $model.noteText)
                        .frame(height: 200)
                        .padding(8)
                        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Heirloom.parchment))
                        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Heirloom.stoneLine, lineWidth: 1))

                    HStack {
                        Text("Saved inside vault as secret-note.txt")
                            .font(.system(size: 11.5))
                            .foregroundStyle(Heirloom.muted)
                        Spacer()
                        Text("\(model.noteByteCount) / \(BatonZipLimits.maxPrivateNoteBytes) B")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(model.noteExceedsLimit ? Heirloom.crimson : Heirloom.subtle)
                    }

                    Button {
                        model.startSealing()
                    } label: {
                        Label(isUpdate ? "Encrypt updated vault →" : "Encrypt vault & create keys →", systemImage: "lock.fill")
                    }
                    .buttonStyle(EmeraldPillButtonStyle(fullWidth: true))
                    .disabled(!model.canSeal)
                }
            }
            .padding(16)
            .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Heirloom.vellum))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(Heirloom.stoneLine, lineWidth: 1))

            Button("Cancel this step & return to Baton Keys") {
                model.cancelAndReturnToBatonKeys()
            }
            .font(.system(size: 13.5, weight: .medium))
            .foregroundStyle(Heirloom.muted)
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.top, 4)
        }
    }

    private func inheritanceCrossTabWarningIOS(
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

    // MARK: - Stage 3: Encrypting Progress

    private var sealingView: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Encrypting your vault offline…")
                .font(Heirloom.serif(25, weight: .regular))
                .foregroundStyle(Heirloom.ink)
            ProgressView(value: model.sealProgress)
                .tint(Heirloom.emerald)
            Text(model.sealDetail)
                .font(.system(size: 13.5))
                .foregroundStyle(Heirloom.muted)
        }
        .padding(18)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Heirloom.vellum))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(Heirloom.stoneLine, lineWidth: 1))
    }

    // MARK: - Stage 4: Handoff Encrypted Vault to Baton Keys

    private var handoffUploadView: some View {
        let isUpdate = model.manifest?.mode == .update
        return VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text(isUpdate ? "STEP 2 OF 2 · UPLOAD" : "STEP 2 OF 3 · UPLOAD")
                    .font(.system(size: 11, weight: .bold))
                    .tracking(1.0)
                    .foregroundStyle(Heirloom.emerald)
                Text("Upload your encrypted vault")
                    .font(Heirloom.serif(27, weight: .regular))
                    .foregroundStyle(Heirloom.ink)
                Text("Send your encrypted vault to the Baton Keys app for upload.")
                    .font(.system(size: 14.5))
                    .foregroundStyle(Heirloom.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    Image(systemName: "lock.doc.fill")
                        .font(.system(size: 22))
                        .foregroundStyle(Heirloom.emerald)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(model.encryptedArchiveName)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(Heirloom.ink)
                            .lineLimit(1)
                        Text("\(Heirloom.formatBytes(model.encryptedArchiveSize)) · Encrypted offline")
                            .font(.system(size: 12.5))
                            .foregroundStyle(Heirloom.muted)
                    }
                    Spacer()
                }
                .padding(12)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Heirloom.parchment))

                Button {
                    if !model.openInBatonKeysForUpload() {
                        if model.stagingError == nil {
                            openKeysFallbackNote = true
                        }
                    }
                } label: {
                    Label("Upload in Baton Keys →", systemImage: "arrow.up.circle.fill")
                }
                .buttonStyle(EmeraldPillButtonStyle(fullWidth: true))
                .disabled(!model.stagedToAppGroup && !HandoffStore.isAppGroupAvailable)

                if let stageErr = model.stagingError {
                    HStack(alignment: .top, spacing: 8) {
                        Text("Could not stage encrypted handoff: \(stageErr)")
                            .font(.system(size: 12.5))
                            .foregroundStyle(Heirloom.crimson)
                        Spacer()
                        Button("Retry") {
                            model.retryStageToAppGroup()
                        }
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(Heirloom.emerald)
                    }
                }

                if openKeysFallbackNote {
                    Text("Baton Keys isn’t installed on this device—save the encrypted file to Files below and upload it at batonkeys.com.")
                        .font(.system(size: 12.5))
                        .foregroundStyle(Heirloom.brassInk)
                }

                if let url = model.encryptedArchiveURL {
                    Button {
                        exportArchiveItem = ExportURL(url: url)
                    } label: {
                        Label("Save a copy to Files (optional)", systemImage: "folder")
                    }
                    .buttonStyle(VellumPillButtonStyle(fullWidth: true))
                }
            }
            .padding(16)
            .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Heirloom.vellum))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(Heirloom.stoneLine, lineWidth: 1))

            VStack(spacing: 12) {
                Button {
                    model.proceedToSendKeysManually()
                } label: {
                    Text(model.cards.isEmpty
                         ? "Already uploaded? Finish update →"
                         : "Already uploaded? Next step: Distribute your keys →")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(Heirloom.emerald)
                        .multilineTextAlignment(.center)
                }
                .buttonStyle(.plain)

                Button("Cancel this step & return to previous screen") {
                    showReturnPreviousConfirm = true
                }
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Heirloom.muted)
            }
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.top, 4)
        }
    }

    // MARK: - Stage 5: Send Keys via iOS Share Sheet / Print

    private var sendKeysView: some View {
        Group {
            if !model.distributionBriefingAcknowledged {
                sendKeysSafetyInterstitialView
            } else {
                sendKeysCardsView
            }
        }
    }

    private var sendKeysSafetyInterstitialView: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text("STEP 3 OF 3 · BEFORE YOU SEND KEYS")
                    .font(.system(size: 11, weight: .bold))
                    .tracking(1.0)
                    .foregroundStyle(Heirloom.brass)
                Text("How to send keys safely")
                    .font(Heirloom.serif(26, weight: .regular))
                    .foregroundStyle(Heirloom.ink)
                Text("\(Text("This is the most sensitive step.").fontWeight(.semibold).foregroundStyle(Heirloom.ink)) Your vault stays protected only if your keys are never stored together.")
                    .font(.system(size: 13.5))
                    .foregroundStyle(Heirloom.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }

            // Never send by email card
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Image(systemName: "nosign")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Heirloom.crimson)
                    Text("Never send keys by email")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Heirloom.crimson)
                }
                Text("Email stores every Key PDF together in your \(Text("Sent").fontWeight(.semibold)) folder and on your provider’s servers—defeating key splitting. Never use a group chat either.")
                    .font(.system(size: 13))
                    .foregroundStyle(Heirloom.ink.opacity(0.88))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Heirloom.crimsonSoft))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Heirloom.crimsonLine, lineWidth: 1))

            // Safe ways card
            VStack(alignment: .leading, spacing: 12) {
                Text("SAFE WAYS TO SEND EACH KEY")
                    .font(.system(size: 11, weight: .bold))
                    .tracking(0.8)
                    .foregroundStyle(Heirloom.emerald)

                HStack(alignment: .top, spacing: 10) {
                    ZStack {
                        Circle()
                            .fill(Heirloom.emeraldSoft)
                            .frame(width: 26, height: 26)
                        Image(systemName: "bubble.left.and.bubble.right.fill")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(Heirloom.emerald)
                    }
                    .padding(.top, 1)
                    Text("\(Text("Signal, WhatsApp, or blue-bubble iMessage:").fontWeight(.semibold)) Send one-to-one (never green-bubble threads) and \(Text("immediately delete it from your side").fontWeight(.semibold)) (choose “Delete for me”, not “Unsend”—and clear Messages’ \(Text("Recently Deleted").fontWeight(.semibold))).")
                        .font(.system(size: 13))
                        .foregroundStyle(Heirloom.ink)
                        .fixedSize(horizontal: false, vertical: true)
                }

                HStack(alignment: .top, spacing: 10) {
                    ZStack {
                        Circle()
                            .fill(Heirloom.emeraldSoft)
                            .frame(width: 26, height: 26)
                        Image(systemName: "printer.fill")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(Heirloom.emerald)
                    }
                    .padding(.top, 1)
                    Text("\(Text("Print & post (or hand over):").fontWeight(.semibold)) Print directly from the Share sheet—no digital copy leaves your iPhone.")
                        .font(.system(size: 13))
                        .foregroundStyle(Heirloom.ink)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Heirloom.vellum))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Heirloom.stoneLine, lineWidth: 1))

            Text("When you tap Share on the next screen, pick Signal, WhatsApp, Messages, or Print—never Mail.")
                .font(.system(size: 12))
                .foregroundStyle(Heirloom.muted)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .fixedSize(horizontal: false, vertical: true)

            Button("I understand — start sending keys →") {
                model.distributionBriefingAcknowledged = true
            }
            .buttonStyle(EmeraldPillButtonStyle(fullWidth: true))

            Button("Discard remaining & start over") {
                showDiscardConfirm = true
            }
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(Heirloom.crimson)
            .frame(maxWidth: .infinity, alignment: .center)
        }
    }

    private var sendKeysCardsView: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("STEP 3 OF 3 · DISTRIBUTE KEYS")
                        .font(.system(size: 11, weight: .bold))
                        .tracking(1.0)
                        .foregroundStyle(Heirloom.emerald)
                    Spacer()
                    BadgePill(
                        text: "\(model.clearedCardCount)/\(model.cards.count) done",
                        tint: Heirloom.muted,
                        bg: Heirloom.stoneSoft,
                        border: Heirloom.stoneLine
                    )
                }
                Text("Send keys to your trustees")
                    .font(Heirloom.serif(26, weight: .regular))
                    .foregroundStyle(Heirloom.ink)
            }

            // Trustee pills
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(Array(model.cards.enumerated()), id: \.element.id) { idx, card in
                        let isActive = idx == model.activeCardIndex
                        Button {
                            if !card.cleared { model.activeCardIndex = idx }
                        } label: {
                            HStack(spacing: 5) {
                                if card.cleared {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 10, weight: .bold))
                                }
                                Text(card.holder.name)
                                    .font(.system(size: 13, weight: isActive ? .semibold : .medium))
                            }
                            .foregroundStyle(
                                isActive ? Color.white : (card.cleared ? Heirloom.emerald : Heirloom.muted)
                            )
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(
                                Capsule().fill(
                                    isActive ? Heirloom.emerald : (card.cleared ? Heirloom.emeraldSoft : Heirloom.stoneSoft)
                                )
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            if let card = model.activeCard {
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(card.holder.name)
                                .font(.system(size: 17, weight: .semibold))
                                .foregroundStyle(Heirloom.ink)
                            Text("Recovery key PDF")
                                .font(.system(size: 13))
                                .foregroundStyle(Heirloom.muted)
                        }
                        Spacer()
                        BadgePill(
                            text: card.holder.circle == .family ? "Inner circle" : "Outer circle",
                            tint: card.holder.circle == .family ? Heirloom.emerald : Heirloom.muted,
                            bg: card.holder.circle == .family ? Heirloom.emeraldSoft : Heirloom.stoneSoft,
                            border: card.holder.circle == .family ? Heirloom.emeraldLine : Heirloom.stoneLine
                        )
                    }

                    HStack(spacing: 10) {
                        Button {
                            if let url = model.pdfURL(for: card) {
                                model.markCardExported(for: card.id)
                                shareItem = ExportURL(url: url)
                            }
                        } label: {
                            Label("Share PDF…", systemImage: "square.and.arrow.up")
                        }
                        .buttonStyle(EmeraldPillButtonStyle(fullWidth: true))

                        Button {
                            if let url = model.pdfURL(for: card) {
                                model.markCardExported(for: card.id)
                                PrintPDFHelper.printPDF(at: url, jobName: card.displayFileName)
                            }
                        } label: {
                            Label("Print", systemImage: "printer")
                        }
                        .buttonStyle(VellumPillButtonStyle())
                    }

                    Text("Send privately via Signal, WhatsApp, blue-bubble iMessage, or print—never Mail or green-bubble threads. Immediately delete from your side (and clear Messages’ Recently Deleted).")
                        .font(.system(size: 12.5))
                        .foregroundStyle(Heirloom.muted)
                        .fixedSize(horizontal: false, vertical: true)

                    VStack(alignment: .leading, spacing: 4) {
                        Button {
                            model.toggleSentChecked(for: card.id)
                        } label: {
                            HStack(alignment: .top, spacing: 10) {
                                Image(systemName: card.sentChecked ? "checkmark.square.fill" : "square")
                                    .font(.system(size: 18))
                                    .foregroundStyle(
                                        !card.didExport
                                            ? Heirloom.subtle.opacity(0.45)
                                            : (card.sentChecked ? Heirloom.emerald : Heirloom.subtle)
                                    )
                                Text("I’ve sent or printed \(card.holder.name)’s key PDF.")
                                    .font(.system(size: 14))
                                    .foregroundStyle(card.didExport ? Heirloom.ink : Heirloom.subtle)
                                    .multilineTextAlignment(.leading)
                            }
                        }
                        .buttonStyle(.plain)
                        .disabled(!card.didExport)

                        if !card.didExport {
                            Text("Share or print this PDF first.")
                                .font(.system(size: 12))
                                .foregroundStyle(Heirloom.subtle)
                                .padding(.leading, 28)
                        }
                    }

                    let remaining = model.cards.filter { !$0.cleared }.count
                    Button {
                        model.clearActiveCardAndAdvance()
                    } label: {
                        Text(remaining == 1 ? "Clear local copy & finish →" : "Clear local copy & next →")
                    }
                    .buttonStyle(EmeraldPillButtonStyle(fullWidth: true))
                    .disabled(!card.sentChecked)

                    Text("Wipes \(card.holder.name)’s local PDF from this device.")
                        .font(.system(size: 12))
                        .foregroundStyle(Heirloom.subtle)
                        .frame(maxWidth: .infinity, alignment: .center)
                }
                .padding(16)
                .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Heirloom.vellum))
                .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(Heirloom.stoneLine, lineWidth: 1))
            }

            HStack {
                Button("Discard remaining & start over") {
                    showDiscardConfirm = true
                }
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Heirloom.crimson)
                Spacer()
                Button("← Review safety guide") {
                    model.distributionBriefingAcknowledged = false
                }
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Heirloom.emerald)
            }
        }
    }

    // MARK: - Stage 6: All Keys Sent & Cleared (or Update Complete)

    private var allDoneView: some View {
        let isUpdate = model.manifest?.mode == .update
        return VStack(spacing: 16) {
            ZStack {
                Circle()
                    .fill(Heirloom.vellum)
                    .frame(width: 56, height: 56)
                    .overlay(Circle().stroke(Heirloom.emeraldLine, lineWidth: 1.5))
                Image(systemName: "checkmark")
                    .font(.system(size: 24, weight: .bold))
                    .foregroundStyle(Heirloom.emerald)
            }
            .padding(.top, 8)

            VStack(spacing: 6) {
                Text(isUpdate ? "VAULT UPDATED" : "FINISHED IN BATON LOCK")
                    .font(.system(size: 11, weight: .bold))
                    .tracking(1.0)
                    .foregroundStyle(Heirloom.emerald)
                Text(isUpdate ? "Updated vault uploaded" : "All keys sent & cleared from this device")
                    .font(Heirloom.serif(24, weight: .regular))
                    .foregroundStyle(Heirloom.ink)
                    .multilineTextAlignment(.center)
                Text(
                    isUpdate
                        ? "Your updated encrypted archive is in place and the temporary local copy has been wiped. Your existing trustees’ recovery keys continue to unlock it."
                        : "You can safely close Baton Lock and return to Baton Keys to confirm your trustees received their keys and turn monitoring on."
                )
                .font(.system(size: 14))
                .foregroundStyle(Heirloom.muted)
                .multilineTextAlignment(.center)
            }

            if !isUpdate {
                Button {
                    model.returnToBatonKeysToConfirm()
                } label: {
                    Label("Return to Baton Keys →", systemImage: "arrow.up.right.square")
                }
                .buttonStyle(EmeraldPillButtonStyle(fullWidth: true))
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity)
        .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Heirloom.emeraldSoft))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(Heirloom.emeraldLine, lineWidth: 1))
    }

    private var unlockRuleSheet: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let m = model.manifest {
                        HStack {
                            Text("SET ID")
                                .font(.system(size: 11, weight: .bold))
                                .tracking(0.8)
                                .foregroundStyle(Heirloom.brass)
                            Spacer()
                            Text(m.setId)
                                .font(.system(size: 13, weight: .semibold, design: .monospaced))
                                .foregroundStyle(Heirloom.ink)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Heirloom.vellum))
                        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Heirloom.stoneLine, lineWidth: 1))

                        Text(
                            m.mode == .update
                                ? "This update encrypts to your existing vault’s public key. Your current trustees’ recovery keys continue to unlock it."
                                : model.openingRuleSummary
                        )
                            .font(.subheadline)
                            .foregroundStyle(Heirloom.ink)
                            .fixedSize(horizontal: false, vertical: true)

                        VStack(spacing: 0) {
                            ForEach(Array(m.holders.enumerated()), id: \.offset) { idx, h in
                                if idx > 0 {
                                    Divider().overlay(Heirloom.stoneLine).padding(.leading, 14)
                                }
                                HStack {
                                    Text(h.name)
                                        .font(.body.weight(.medium))
                                        .foregroundStyle(Heirloom.ink)
                                    Spacer()
                                    Text(h.circle == .family ? "Inner circle" : "Outer circle")
                                        .font(.footnote)
                                        .foregroundStyle(Heirloom.muted)
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 11)
                            }
                            if let backup = m.backupContactName?.trimmingCharacters(in: .whitespacesAndNewlines), !backup.isEmpty {
                                if !m.holders.isEmpty {
                                    Divider().overlay(Heirloom.stoneLine).padding(.leading, 14)
                                }
                                HStack {
                                    Text(backup)
                                        .font(.body.weight(.medium))
                                        .foregroundStyle(Heirloom.ink)
                                    Spacer()
                                    Text("Backup contact")
                                        .font(.footnote)
                                        .foregroundStyle(Heirloom.muted)
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 11)
                            }
                        }
                        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Heirloom.vellum))
                        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Heirloom.stoneLine, lineWidth: 1))
                    }
                }
                .padding(20)
            }
            .background(Heirloom.parchment.ignoresSafeArea())
            .navigationTitle("Who can unlock")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { showUnlockRuleSheet = false }
                        .foregroundStyle(Heirloom.emerald)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func shortPublicKey(_ pk: String) -> String {
        guard pk.count > 20 else { return pk }
        return "\(pk.prefix(12))…\(pk.suffix(8))"
    }
}
