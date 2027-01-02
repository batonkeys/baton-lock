import AppKit
import BatonCardCore
import BatonZipCore
import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @Bindable var model: VaultModel
    @Environment(\.openWindow) private var openWindow
    @State private var showInheritanceInfo = false
    @State private var showPersonalInfo = false
    @State private var noteRevealed = false

    var body: some View {
        ZStack {
            Heirloom.parchment.ignoresSafeArea()

            VStack(spacing: 0) {
                headerBar
                    .padding(.top, 14)
                    .padding(.horizontal, 24)
                    .padding(.bottom, 14)

                if let error = model.errorMessage {
                    errorBanner(error)
                        .padding(.horizontal, 24)
                        .padding(.bottom, 12)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }

                if let newerVersion = model.availableUpdateVersion {
                    updateHintBanner(newerVersion)
                        .padding(.horizontal, 24)
                        .padding(.bottom, 12)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }

                if showTopSwitcher {
                    processSwitcher
                        .padding(.horizontal, 24)
                        .padding(.bottom, 10)
                }

                if let step = activeHandoffStep {
                    handoffRail(activeStep: step)
                        .padding(.horizontal, 24)
                        .padding(.bottom, 12)
                }

                mainCard
                    .padding(.horizontal, 24)
                    .frame(maxHeight: .infinity)

                footerBar
                    .padding(.horizontal, 24)
                    .padding(.vertical, 12)
            }
        }
        .frame(width: 580, height: 650)
        .onDrop(of: [.fileURL], isTargeted: $model.isTargeted) { providers in
            handleDrop(providers: providers)
        }
        .alert("Discard keys & start over?", isPresented: $model.showCancelConfirm) {
            Button("Keep Working", role: .cancel) {}
            Button("Discard Keys & Start Over", role: .destructive) {
                model.resetToStart()
            }
        } message: {
            Text("This permanently deletes any unsent Key PDFs from Baton Lock and returns to Step 1. Your original folder and batonkeys.com account aren’t affected.")
        }
        .alert(
            "Discard unsaved Private Note?",
            isPresented: Binding(
                get: { model.pendingNoteDiscardAction != nil },
                set: { if !$0 { model.cancelPendingNoteDiscard() } }
            )
        ) {
            Button("Keep Editing", role: .cancel) {
                model.cancelPendingNoteDiscard()
            }
            Button("Discard Note", role: .destructive) {
                model.confirmPendingNoteDiscard()
            }
        } message: {
            Text("Your Private Note is held only in memory and has not been sealed yet. Continuing will permanently erase it.")
        }
        .animation(.easeInOut(duration: 0.18), value: model.isTargeted)
        .animation(.easeInOut(duration: 0.18), value: model.errorMessage)
        .animation(.easeInOut(duration: 0.18), value: model.availableUpdateVersion)
    }

    // MARK: - Header & Trust Popover

    private var headerBar: some View {
        HStack(alignment: .center, spacing: 11) {
            BatonMarkView(size: 30)

            VStack(alignment: .leading, spacing: 1) {
                Text("Baton Lock")
                    .font(Heirloom.serif(19, weight: .semibold))
                    .foregroundStyle(Heirloom.ink)
                Text("Offline Split-Key Vault Studio")
                    .font(.system(size: 11.5, weight: .regular))
                    .foregroundStyle(Heirloom.muted)
            }

            Spacer()

            Button {
                model.showTrustPopover.toggle()
            } label: {
                BadgePill(
                    icon: "lock.shield.fill",
                    text: "Offline",
                    tint: Heirloom.emerald,
                    bg: Heirloom.emeraldSoft,
                    border: Heirloom.emeraldLine
                )
            }
            .buttonStyle(.plain)
            .popover(isPresented: $model.showTrustPopover, arrowEdge: .bottom) {
                trustPopoverView
            }
            .help("Click for security & sandbox details")
        }
    }

    private var trustPopoverView: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "lock.shield.fill")
                    .foregroundStyle(Heirloom.emerald)
                Text("Blocked from the network by macOS")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Heirloom.ink)
            }

            Text("Baton Lock runs in the macOS App Sandbox with zero network entitlements and no auto-updater. Even while your Mac stays online for batonkeys.com, macOS prevents this app from opening any network connection.")
                .font(.system(size: 12))
                .foregroundStyle(Heirloom.muted)
                .fixedSize(horizontal: false, vertical: true)

            Text("Passwords exist only in memory, never touch your clipboard, and ephemeral Key PDFs are zeroed & unlinked when you destroy them or quit.")
                .font(.system(size: 12))
                .foregroundStyle(Heirloom.muted)
                .fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: 4) {
                Text("VERIFY IN TERMINAL")
                    .font(.system(size: 9.5, weight: .semibold))
                    .tracking(0.8)
                    .foregroundStyle(Heirloom.brass)
                Text(#"codesign -d --entitlements - --xml "/Applications/Baton Lock.app""#)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(Heirloom.ink)
                    .textSelection(.enabled)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Heirloom.parchment))
            }

            HStack {
                Spacer()
                Button("About Baton Lock…") {
                    model.showTrustPopover = false
                    openWindow(id: "about")
                }
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(Heirloom.emerald)
                .buttonStyle(.plain)
            }
        }
        .padding(16)
        .frame(width: 330)
        .background(Heirloom.vellum)
    }

    private var footerBar: some View {
        HStack {
            Text("100% offline · Zero-knowledge · Public source")
                .font(.system(size: 11, weight: .regular, design: .monospaced))
                .foregroundStyle(Heirloom.subtle)
            Spacer()
            HStack(spacing: 7) {
                Text("v\(model.currentAppVersion)")
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(Heirloom.subtle)
                Text("·")
                    .font(.system(size: 11))
                    .foregroundStyle(Heirloom.subtle)
                Button("About & Verify") {
                    openWindow(id: "about")
                }
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Heirloom.muted)
                .buttonStyle(.plain)
            }
        }
    }

    private func updateHintBanner(_ newerVersion: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "arrow.down.circle.fill")
                .font(.system(size: 13))
                .foregroundStyle(Heirloom.brass)
            Text("Baton Lock v\(newerVersion) is available on batonkeys.com (you have v\(model.currentAppVersion)).")
                .font(.system(size: 12))
                .foregroundStyle(Heirloom.brassInk)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button("Download ↗") {
                if let url = URL(string: "https://github.com/batonkeys/baton-lock/releases/latest") {
                    NSWorkspace.shared.open(url)
                }
            }
            .font(.system(size: 11.5, weight: .semibold))
            .foregroundStyle(Heirloom.brassInk)
            .buttonStyle(.plain)
            Button {
                model.dismissedUpdateVersion = newerVersion
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(Heirloom.brassInk.opacity(0.65))
            }
            .buttonStyle(.plain)
            .help("Dismiss")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Heirloom.brassSoft))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Heirloom.brassLine, lineWidth: 1))
    }

    private func errorBanner(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 13))
                    .foregroundStyle(Heirloom.crimson)
                    .padding(.top, 1)
                Text(message)
                    .font(.system(size: 12.5))
                    .foregroundStyle(Heirloom.crimson)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                Button {
                    model.clearError()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(Heirloom.crimson.opacity(0.7))
                }
                .buttonStyle(.plain)
                .help("Dismiss")
            }

            HStack(spacing: 12) {
                if model.errorAction == .updateApp {
                    Button("Download latest Baton Lock ↗") {
                        if let url = URL(string: "https://github.com/batonkeys/baton-lock/releases/latest") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(Heirloom.emerald))
                    .buttonStyle(.plain)
                } else if model.errorAction == .openBatonKeys {
                    Button("Open batonkeys.com ↗") {
                        if let url = URL(string: "https://batonkeys.com/archive") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(Heirloom.emerald)
                    .buttonStyle(.plain)
                }

                Button("Need help? support@batonkeys.com") {
                    if let url = URL(string: "mailto:support@batonkeys.com") {
                        NSWorkspace.shared.open(url)
                    }
                }
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(Heirloom.crimson.opacity(0.85))
                .underline()
                .buttonStyle(.plain)

                Spacer(minLength: 0)
            }
            .padding(.leading, 21)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Heirloom.crimsonSoft))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Heirloom.crimsonLine, lineWidth: 1))
    }

    // MARK: - Main Card

    private var mainCard: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(Heirloom.vellum)
                .shadow(color: Color.black.opacity(0.045), radius: 14, y: 5)
                .overlay(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .stroke(
                            model.isTargeted ? Heirloom.emerald : Heirloom.stoneLine,
                            lineWidth: model.isTargeted ? 2 : 1
                        )
                )

            Group {
                if model.personal.isActive {
                    PersonalVaultStudioView(model: model.personal) {
                        model.activeProcess = .lock
                        model.inheritanceFlowSelected = false
                    }
                } else {
                    switch model.stage {
                    case .idle:
                        idleView
                    case .lockingReady(let input):
                        lockSetupView(input: input)
                    case .unlockingReady(let summary):
                        unlockSetupView(summary: summary)
                    case .working(let mode, let fraction, let currentFile, let filesDone, let totalFiles):
                        workingView(mode: mode, fraction: fraction, currentFile: currentFile, filesDone: filesDone, totalFiles: totalFiles)
                    case .vaultCreatedDone(let result):
                        vaultCreatedDoneView(result: result)
                    case .vaultUpdatedDone(let result):
                        vaultUpdatedDoneView(result: result)
                    case .keysDistributedDone(let setId):
                        keysDistributedDoneView(setId: setId)
                    case .unlockedDone(let result):
                        unlockedDoneView(result: result)
                    case .unlockedNoteDone(let note, let archiveURL):
                        unlockedNoteDoneView(note: note, archiveURL: archiveURL)
                    }
                }
            }
            .padding(22)
        }
    }

    // MARK: - Stage 1: Two Clear Processes (Create Vault | Open Vault)

    private var showTopSwitcher: Bool {
        if model.personal.isActive {
            if case .configure = model.personal.stage {
                return true
            }
            return false
        }
        if case .idle = model.stage, !(model.activeProcess == .lock && model.setupManifest != nil) {
            return true
        }
        return false
    }

    private var activeHandoffStep: Int? {
        if model.personal.isActive { return nil }
        switch model.stage {
        case .idle:
            guard model.activeProcess == .lock, !model.standaloneCustomMode else { return nil }
            if let manifest = model.setupManifest {
                return manifest.mode == .update ? nil : 2
            }
            return model.inheritanceFlowSelected ? 1 : nil
        case .lockingReady:
            guard let manifest = model.setupManifest, manifest.mode != .update else { return nil }
            return 2
        case .vaultCreatedDone(let result):
            return result.uploadConfirmed ? 4 : 3
        default:
            return nil
        }
    }

    private var idleView: some View {
        VStack(spacing: 14) {
            if model.activeProcess == .lock && model.setupManifest != nil {
                setupLoadedDropView(manifest: model.setupManifest!)
            } else if model.activeProcess == .lock {
                lockIdleContent
            } else {
                openIdleContent
            }
        }
    }

    private func handoffRail(activeStep: Int) -> some View {
        let items: [(Int, String, Bool)] = [
            (1, "Start setup", true),
            (2, "Create vault & keys", false),
            (3, "Upload vault", true),
            (4, "Send keys", false),
        ]
        return HStack(spacing: 6) {
            ForEach(items, id: \.0) { n, label, isWeb in
                let done = n < activeStep
                let cur = n == activeStep
                let pillBg: Color = cur
                    ? (isWeb ? Heirloom.brassSoft : Heirloom.emeraldSoft)
                    : (done ? Heirloom.emeraldSoft : Heirloom.vellum)
                let pillBorder: Color = cur
                    ? (isWeb ? Heirloom.brassSolid : Heirloom.emerald)
                    : (done ? Heirloom.emeraldLine : Heirloom.stoneLine)
                let badgeBg: Color = done
                    ? Heirloom.emerald
                    : (cur ? (isWeb ? Heirloom.brassSolid : Heirloom.emerald) : Heirloom.stoneSoft)
                let badgeFg: Color = (done || cur) ? .white : Heirloom.muted
                let labelFg: Color = cur ? Heirloom.ink : (done ? Heirloom.emerald : Heirloom.muted)

                HStack(spacing: 5) {
                    Text("\(n)")
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundStyle(badgeFg)
                        .frame(width: 16, height: 16)
                        .background(Circle().fill(badgeBg))
                    Text(label)
                        .font(.system(size: 10.5, weight: cur ? .semibold : .medium))
                        .foregroundStyle(labelFg)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
                .padding(.vertical, 5)
                .padding(.horizontal, 9)
                .background(Capsule(style: .continuous).fill(pillBg))
                .overlay(Capsule(style: .continuous).stroke(pillBorder, lineWidth: 1))
            }
            Spacer(minLength: 0)
        }
    }

    private func setupLoadedDropView(manifest: BatonSetupManifest) -> some View {
        let isUpdate = manifest.mode == .update
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(isUpdate ? "UPDATE VAULT · NO NEW KEYS NEEDED" : "STEP 2 OF 4 · HERE IN BATON LOCK")
                        .font(.system(size: 10, weight: .semibold))
                        .tracking(1.0)
                        .foregroundStyle(isUpdate ? Heirloom.brass : Heirloom.emerald)
                    Text(isUpdate ? "Choose updated vault contents" : "Add what you want to protect")
                        .font(Heirloom.serif(19, weight: .semibold))
                        .foregroundStyle(Heirloom.ink)
                    Text(isUpdate
                         ? "Set \(manifest.setId) · Your trustees’ existing keys keep working."
                         : "An encrypted vault will be created along with private keys for your \(manifest.holders.count) trustees.")
                        .font(.system(size: 12.5))
                        .foregroundStyle(Heirloom.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Button("Back") {
                    model.requestClearSetupManifest()
                }
                .buttonStyle(VellumPillButtonStyle())
            }

            if isUpdate, let pk = manifest.publicKey {
                updatePublicKeyBox(setId: manifest.setId, publicKey: pk)
                    .padding(11)
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Heirloom.parchment.opacity(0.85)))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Heirloom.emeraldLine, lineWidth: 1))
            }

            Picker("Contents", selection: $model.inheritanceInputMode) {
                ForEach(InheritanceInputMode.allCases, id: \.self) { m in
                    Text(m.rawValue).tag(m)
                }
            }
            .pickerStyle(.segmented)

            if model.inheritanceInputMode == .files {
                if model.hasInheritanceNoteDraft {
                    crossTabWarningBanner(
                        title: "Private Note won’t be included.",
                        body: "Vaults hold either files or a note—not both. Sealing files here encrypts only your files and discards the unsaved note.",
                        clearLabel: "Clear note"
                    ) {
                        model.clearInheritanceNoteDraft()
                    }
                }

                dropZoneBox(
                    icon: model.isTargeted ? "arrow.down.doc.fill" : "folder.badge.plus",
                    title: model.isTargeted ? "Release to seal folder" : (isUpdate ? "Drop your updated folder here" : "Drop your vault folder here"),
                    subtitle: "Everything inside is encrypted locally on this Mac—even filenames are hidden. Click anywhere here to choose files."
                ) {
                    model.chooseItemsToLock()
                }

                Button {
                    model.chooseItemsToLock()
                } label: {
                    Label("Choose Folder or Files…", systemImage: "folder.badge.plus")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(EmeraldPillButtonStyle())
            } else {
                inheritanceNoteEditorView(
                    primaryLabel: isUpdate ? "Seal Updated Vault (.zip.age)…" : "Review Trustees & Seal →",
                    primaryIcon: isUpdate ? "lock.fill" : "arrow.right",
                    isEnabled: isUpdate ? model.canUpdateWithInheritanceNote : model.canProceedWithInheritanceNote
                ) {
                    if isUpdate {
                        model.startUpdatingVaultWithCurrentNote()
                    } else {
                        model.prepareNoteForLock()
                    }
                }
            }
        }
    }

    private func inheritanceNoteEditorView(
        primaryLabel: String,
        primaryIcon: String,
        isEnabled: Bool,
        onSubmit: @escaping () -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("In-memory Private Note (never written to disk by Baton Lock)")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Heirloom.ink)
                Spacer()
                Text("\(model.inheritanceNoteByteCount) / \(BatonZipLimits.maxPrivateNoteBytes) B")
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(model.inheritanceNoteExceedsLimit ? Heirloom.crimson : Heirloom.subtle)
            }

            HardenedNoteTextView(text: $model.inheritanceNoteText)
                .frame(maxWidth: .infinity, minHeight: 150, maxHeight: .infinity)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Heirloom.parchment))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Heirloom.stoneLine, lineWidth: 1))

            HStack(spacing: 8) {
                Text("Filename inside vault:")
                    .font(.system(size: 11))
                    .foregroundStyle(Heirloom.muted)
                TextField("secret-note.txt", text: $model.inheritanceNoteFilename)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 11.5, design: .monospaced))
                    .frame(width: 190)
                Spacer()
            }

            Button(action: onSubmit) {
                Label(primaryLabel, systemImage: primaryIcon)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(EmeraldPillButtonStyle())
            .disabled(!isEnabled)
            .padding(.top, 2)
        }
        .frame(maxHeight: .infinity)
    }

    private func crossTabWarningBanner(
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

    private func updatePublicKeyBox(setId: String, publicKey: String) -> some View {
        let displayKey: String
        if publicKey.count > 90 {
            displayKey = "\(publicKey.prefix(24))…\(publicKey.suffix(18))  (\(publicKey.count) chars · post-quantum)"
        } else {
            displayKey = publicKey
        }
        return VStack(alignment: .leading, spacing: 4) {
            Text("Encrypts to Set \(setId)’s saved public key—no replacement Key PDFs needed. Confirm this matches your Vault page on batonkeys.com:")
                .font(.system(size: 11))
                .foregroundStyle(Heirloom.muted)
            Text(displayKey)
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundStyle(Heirloom.ink)
                .textSelection(.enabled)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Heirloom.vellum))
                .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).stroke(Heirloom.stoneLine, lineWidth: 1))
        }
    }

    private var processSwitcher: some View {
        HStack(spacing: 4) {
            processTab(.lock, icon: "lock.fill", subtitle: "For vault owners")
            processTab(.open, icon: "lock.open.fill", subtitle: "For key holders")
        }
        .padding(4)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Heirloom.parchment))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Heirloom.stoneLine, lineWidth: 1))
    }

    private func processTab(_ process: AppProcess, icon: String, subtitle: String) -> some View {
        let selected = model.activeProcess == process
        return Button {
            model.switchProcess(process)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(selected ? Heirloom.emerald : Heirloom.muted)
                VStack(alignment: .leading, spacing: 1) {
                    Text(process.rawValue)
                        .font(.system(size: 13, weight: selected ? .semibold : .medium))
                        .foregroundStyle(selected ? Heirloom.ink : Heirloom.muted)
                    Text(subtitle)
                        .font(.system(size: 10.5))
                        .foregroundStyle(selected ? Heirloom.muted : Heirloom.subtle)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .padding(.horizontal, 10)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(selected ? Heirloom.vellum : Color.clear)
                    .shadow(color: Color.black.opacity(selected ? 0.06 : 0), radius: 3, y: 1)
            )
        }
        .buttonStyle(.plain)
    }

    private var lockIdleContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            if model.standaloneCustomMode {
                HStack(spacing: 10) {
                    Image(systemName: "wrench.and.screwdriver.fill")
                        .foregroundStyle(Heirloom.brass)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Standalone Custom Mode (Advanced)")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(Heirloom.ink)
                        Text("Not linked to batonkeys.com — drop a folder to configure custom key holders.")
                            .font(.system(size: 11.5))
                            .foregroundStyle(Heirloom.muted)
                    }
                    Spacer()
                    Button("Exit") {
                        model.requestExitStandaloneCustomMode()
                    }
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(Heirloom.brass)
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Heirloom.brassSoft))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Heirloom.brassLine, lineWidth: 1))

                Picker("Contents", selection: $model.inheritanceInputMode) {
                    ForEach(InheritanceInputMode.allCases, id: \.self) { m in
                        Text(m.rawValue).tag(m)
                    }
                }
                .pickerStyle(.segmented)

                if model.inheritanceInputMode == .files {
                    if model.hasInheritanceNoteDraft {
                        crossTabWarningBanner(
                            title: "Private Note won’t be included.",
                            body: "Vaults hold either files or a note—not both. Sealing files here encrypts only your files and discards the unsaved note.",
                            clearLabel: "Clear note"
                        ) {
                            model.clearInheritanceNoteDraft()
                        }
                    }

                    dropZoneBox(
                        icon: model.isTargeted ? "arrow.down.doc.fill" : "folder.badge.plus",
                        title: model.isTargeted ? "Release to seal" : "Drop a folder to seal\ninto a standalone vault",
                        subtitle: "Creates an encrypted .zip.age vault and custom split recovery Key PDFs. Click anywhere here to choose files."
                    ) {
                        model.chooseItemsToLock()
                    }

                    Button {
                        model.chooseItemsToLock()
                    } label: {
                        Label("Choose Folder or Files…", systemImage: "folder.badge.plus")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(EmeraldPillButtonStyle())
                } else {
                    inheritanceNoteEditorView(
                        primaryLabel: "Next: Configure Trustees →",
                        primaryIcon: "arrow.right",
                        isEnabled: model.canProceedWithInheritanceNote
                    ) {
                        model.prepareNoteForLock()
                    }
                }
            } else if !model.inheritanceFlowSelected {
                vaultTypeChooserView
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    Button {
                        model.inheritanceFlowSelected = false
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
                    .padding(.bottom, 2)

                    Text("STEP 1 OF 4 · LOAD A BATONKEYS.COM SETUP FILE")
                        .font(.system(size: 10, weight: .semibold))
                        .tracking(1.0)
                        .foregroundStyle(Heirloom.brass)
                    Text("Start your vault setup on batonkeys.com")
                        .font(Heirloom.serif(21, weight: .semibold))
                        .foregroundStyle(Heirloom.ink)
                    Text("Create your vault setup on [batonkeys.com ↗](https://batonkeys.com/sets/new/baton-lock) and click Send setup to Baton Lock—your trustees load here automatically, or drop your .batonsetup file below.")
                        .font(.system(size: 13))
                        .foregroundStyle(Heirloom.muted)
                        .tint(Heirloom.emerald)
                        .lineSpacing(3)
                        .fixedSize(horizontal: false, vertical: true)
                }

                ClickableDropArea(isTargeted: model.isTargeted, action: { model.chooseSetupManifest() }) {
                    VStack(spacing: 12) {
                        ZStack {
                            Circle()
                                .fill(model.isTargeted ? Heirloom.emerald : Heirloom.emeraldSoft)
                                .frame(width: 54, height: 54)
                            Image(systemName: model.isTargeted ? "arrow.down.doc.fill" : "doc.badge.arrow.up")
                                .font(.system(size: 22, weight: .medium))
                                .foregroundStyle(model.isTargeted ? Color.white : Heirloom.emerald)
                        }

                        VStack(spacing: 4) {
                            Text(model.isTargeted ? "Release to load .batonsetup" : "Drop a .batonsetup file here")
                                .font(Heirloom.serif(19, weight: .regular))
                                .multilineTextAlignment(.center)
                                .foregroundStyle(Heirloom.ink)

                            if model.isTargeted {
                                Text("Loads your setup directly into Step 2")
                                    .font(.system(size: 12.5))
                                    .foregroundStyle(Heirloom.muted)
                            } else {
                                HStack(spacing: 4) {
                                    Text("or")
                                        .font(.system(size: 12.5))
                                        .foregroundStyle(Heirloom.muted)
                                    Text("choose a file…")
                                        .font(.system(size: 12.5, weight: .medium))
                                        .foregroundStyle(Heirloom.emerald)
                                        .underline()
                                }
                            }
                        }
                    }
                    .padding(20)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private var vaultTypeChooserView: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("CREATE A VAULT · OFFLINE")
                    .font(.system(size: 10, weight: .semibold))
                    .tracking(1.0)
                    .foregroundStyle(Heirloom.brass)
                Text("Choose a vault type")
                    .font(Heirloom.serif(21, weight: .semibold))
                    .foregroundStyle(Heirloom.ink)
            }

            HStack(alignment: .top, spacing: 12) {
                vaultTypeCard(
                    title: "Inheritance Vault",
                    icon: "person.2.fill",
                    iconTint: Heirloom.emerald,
                    iconBg: Heirloom.emeraldSoft,
                    summary: "Create a vault for Baton Keys digital inheritance. Your encrypted vault is stored redundantly by Baton Keys, and your trustees hold the keys and are notified if you stop checking in.",
                    infoTitle: "How Inheritance Vaults work",
                    infoBody: "Sets up an encrypted vault tied to your Baton Keys check-in schedule and trustee roster—inner circle and outer circle—stored redundantly across two independent locations. Starts on batonkeys.com.",
                    showInfo: $showInheritanceInfo,
                    buttonTitle: "Start Inheritance Vault",
                    isPrimary: true
                ) {
                    model.inheritanceFlowSelected = true
                }

                vaultTypeCard(
                    title: "Personal Vault",
                    icon: "key.horizontal.fill",
                    iconTint: Heirloom.brass,
                    iconBg: Heirloom.brassSoft,
                    summary: "Create a standalone vault unlocked with your own n-of-m keys, with optional storage and monitoring through a Baton Keys account.",
                    infoTitle: "How Personal Vaults work",
                    infoBody: "Encrypt files or a private note offline and split the key into any n-of-m rule—no trustees, check-ins, or account required. Keep the encrypted vault file yourself, or host and monitor it on batonkeys.com.",
                    showInfo: $showPersonalInfo,
                    buttonTitle: "Create Personal Vault",
                    isPrimary: false
                ) {
                    model.personal.startStandalone()
                }
            }
            .frame(maxHeight: .infinity)
        }
    }

    private func vaultTypeCard(
        title: String,
        icon: String,
        iconTint: Color,
        iconBg: Color,
        summary: String,
        infoTitle: String,
        infoBody: String,
        showInfo: Binding<Bool>,
        buttonTitle: String,
        isPrimary: Bool,
        action: @escaping () -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 8) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(iconBg)
                        .frame(width: 28, height: 28)
                    Image(systemName: icon)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(iconTint)
                }

                Text(title)
                    .font(Heirloom.serif(16.5, weight: .semibold))
                    .foregroundStyle(Heirloom.ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)

                Spacer(minLength: 2)

                Button {
                    showInfo.wrappedValue.toggle()
                } label: {
                    Image(systemName: "info.circle")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(Heirloom.muted)
                }
                .buttonStyle(.plain)
                .help("More details")
                .popover(isPresented: showInfo, arrowEdge: .bottom) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(infoTitle)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Heirloom.ink)
                        Text(infoBody)
                            .font(.system(size: 12))
                            .foregroundStyle(Heirloom.muted)
                            .lineSpacing(3)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(14)
                    .frame(width: 290)
                    .background(Heirloom.vellum)
                }
            }

            Text(summary)
                .font(.system(size: 12.2))
                .foregroundStyle(Heirloom.muted)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)

            Spacer(minLength: 8)

            Group {
                if isPrimary {
                    Button(action: action) {
                        Text(buttonTitle)
                            .lineLimit(1)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(EmeraldPillButtonStyle())
                } else {
                    Button(action: action) {
                        Text(buttonTitle)
                            .lineLimit(1)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(VellumPillButtonStyle())
                }
            }
        }
        .padding(15)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Heirloom.parchment.opacity(0.65)))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Heirloom.stoneLine, lineWidth: 1))
    }

    private var openIdleContent: some View {
        VStack(spacing: 14) {
            dropZoneBox(
                icon: model.isTargeted ? "arrow.down.doc.fill" : "key.horizontal.fill",
                title: model.isTargeted ? "Release to inspect" : "Drop an encrypted vault\nand recovery Key PDFs",
                subtitle: "Combines recovery keys in memory and unlocks your vault privately on this Mac—no internet, no clipboard. Click anywhere here to choose a vault."
            ) {
                model.chooseArchiveToUnlock()
            }

            HStack(spacing: 10) {
                Button {
                    model.chooseArchiveToUnlock()
                } label: {
                    Label("Choose Encrypted Vault…", systemImage: "archivebox.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(EmeraldPillButtonStyle())

                Button {
                    model.chooseKeyFiles()
                } label: {
                    Label("Add Key PDFs…", systemImage: "key.fill")
                }
                .buttonStyle(VellumPillButtonStyle())
            }

            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "iphone.radiowaves.left.and.right")
                    .font(.system(size: 13))
                    .foregroundStyle(Heirloom.emerald)
                    .padding(.top, 1)
                Text("Have keys on paper or another screen (like a video call)? Scan their QR codes with Baton Lock for iOS or keys.batonkeys.com to reconstruct the decryption key.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Heirloom.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Heirloom.parchment.opacity(0.8)))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Heirloom.stoneLine, lineWidth: 1))
        }
    }

    private func dropZoneBox(icon: String, title: String, subtitle: String, onTap: (() -> Void)? = nil) -> some View {
        ClickableDropArea(isTargeted: model.isTargeted, action: onTap) {
            VStack(spacing: 14) {
                ZStack {
                    Circle()
                        .fill(model.isTargeted ? Heirloom.emerald : Heirloom.emeraldSoft)
                        .frame(width: 58, height: 58)
                    Image(systemName: icon)
                        .font(.system(size: 23, weight: .medium))
                        .foregroundStyle(model.isTargeted ? Color.white : Heirloom.emerald)
                }

                VStack(spacing: 6) {
                    Text(title)
                        .font(Heirloom.serif(20, weight: .regular))
                        .multilineTextAlignment(.center)
                        .foregroundStyle(Heirloom.ink)

                    Text(subtitle)
                        .font(.system(size: 12.5))
                        .foregroundStyle(Heirloom.muted)
                        .multilineTextAlignment(.center)
                        .lineSpacing(2)
                        .frame(maxWidth: 380)
                }
            }
            .padding(22)
        }
        .frame(maxHeight: .infinity)
    }

    // MARK: - Stage 2: Review & Seal (Guided Baton Keys Flow — or Manual Password via File Menu)

    private func lockSetupView(input: VaultLockInput) -> some View {
        let isGuided = model.setupManifest != nil && !model.isUpdateMode
        let isUpdate = model.isUpdateMode

        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(isUpdate ? "UPDATE VAULT · NO NEW KEYS NEEDED" : (isGuided ? "STEP 2 OF 4 · HERE IN BATON LOCK" : "CREATE VAULT"))
                        .font(.system(size: 10, weight: .semibold))
                        .tracking(1.0)
                        .foregroundStyle(isGuided ? Heirloom.emerald : Heirloom.brass)
                    switch input {
                    case .files(let selection):
                        Text(selection.sourceLabel)
                            .font(Heirloom.serif(19, weight: .semibold))
                            .foregroundStyle(Heirloom.ink)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Text("\(selection.items.count.formatted()) \(selection.items.count == 1 ? "file" : "files") · \(Heirloom.formatBytes(selection.totalBytes)) → \(selection.suggestedArchiveName)")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(Heirloom.muted)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    case .privateNote(let text, let filename):
                        Text("Private Note")
                            .font(Heirloom.serif(19, weight: .semibold))
                            .foregroundStyle(Heirloom.ink)
                        Text("\(filename) · \(Heirloom.formatBytes(UInt64(text.utf8.count))) · In memory (never written to disk)")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(Heirloom.muted)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                Spacer()
                Button(input.isPrivateNote ? "Edit Note" : "Change Contents") {
                    model.changeFolder()
                }
                .buttonStyle(VellumPillButtonStyle())
            }

            if case .files = input, model.hasInheritanceNoteDraft {
                crossTabWarningBanner(
                    title: "Your Private Note draft won’t be included.",
                    body: "Vaults hold either files or a note—not both. Sealing here encrypts only the selected files above and discards the unsaved note.",
                    clearLabel: "Clear note"
                ) {
                    model.clearInheritanceNoteDraft()
                }
            }

            makeKeysFormView

            Button {
                model.startCreatingVaultAndKeys()
            } label: {
                Label(
                    isUpdate ? "Seal Updated Vault (.zip.age)…" : "Seal Vault & Make Keys…",
                    systemImage: isUpdate ? "lock.fill" : "key.fill"
                )
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(EmeraldPillButtonStyle())
            .disabled(!model.canCreateVaultAndKeys)
        }
    }

    private var makeKeysFormView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if let manifest = model.setupManifest {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("Baton Keys Setup · Set \(manifest.setId)")
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(Heirloom.emerald)
                            Spacer()
                            Button("Start over") {
                                model.requestClearSetupManifest()
                            }
                            .font(.system(size: 11.5))
                            .buttonStyle(.plain)
                            .foregroundStyle(Heirloom.muted)
                        }
                        Text("Owner: \(manifest.ownerName)" + (manifest.backupContactName.map { " · Backup: \($0)" } ?? ""))
                            .font(.system(size: 12))
                            .foregroundStyle(Heirloom.muted)
                        ForEach(manifest.holders) { h in
                            HStack {
                                Text(h.name)
                                    .font(.system(size: 12.5, weight: .medium))
                                    .foregroundStyle(Heirloom.ink)
                                Spacer()
                                Text(h.circle.label)
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(h.circle == .family ? Heirloom.emerald : Heirloom.brass)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 2)
                                    .background(Capsule().fill(h.circle == .family ? Heirloom.emeraldSoft : Heirloom.brassSoft))
                            }
                        }
                    }
                    .padding(12)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Heirloom.parchment.opacity(0.8)))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Heirloom.emeraldLine, lineWidth: 1))
                } else if model.standaloneCustomMode {
                    HStack {
                        Text("Standalone custom key set (not linked to batonkeys.com)")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(Heirloom.brass)
                        Spacer()
                        Button("Load .batonsetup…") {
                            model.chooseSetupManifest()
                        }
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(Heirloom.emerald)
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Heirloom.brassSoft))
                    .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).stroke(Heirloom.brassLine, lineWidth: 1))

                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Your name")
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(Heirloom.ink)
                            compactTextField("Your name", text: $model.ownerName)
                        }
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Backup contact (optional)")
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(Heirloom.ink)
                            compactTextField("Name", text: $model.backupContactName)
                        }
                    }

                    VStack(alignment: .leading, spacing: 7) {
                        HStack {
                            Text("Key holders (need at least 2 inner circle)")
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(Heirloom.ink)
                            Spacer()
                            Button("+ Inner") { model.addCustomHolder(circle: .family) }
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(Heirloom.emerald)
                                .buttonStyle(.plain)
                            Button("+ Outer") { model.addCustomHolder(circle: .friend) }
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(Heirloom.brass)
                                .buttonStyle(.plain)
                        }

                        ForEach(model.customHolders) { holder in
                            HStack(spacing: 8) {
                                compactTextField(
                                    holder.circle == .family ? "Inner circle name" : "Outer circle name",
                                    text: Binding(
                                        get: { holder.name },
                                        set: { model.updateHolderName(id: holder.id, name: $0) }
                                    )
                                )
                                Picker("", selection: Binding(
                                    get: { holder.circle },
                                    set: { model.updateHolderCircle(id: holder.id, circle: $0) }
                                )) {
                                    Text("Inner").tag(HolderCircle.family)
                                    Text("Outer").tag(HolderCircle.friend)
                                }
                                .labelsHidden()
                                .frame(width: 78)

                                if model.customHolders.count > 2 {
                                    Button {
                                        model.removeCustomHolder(id: holder.id)
                                    } label: {
                                        Image(systemName: "minus.circle")
                                            .foregroundStyle(Heirloom.subtle)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                } else {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Import your key set from batonkeys.com first")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Heirloom.ink)
                        Text("To make sure your Set ID and key holders match Baton Keys exactly, open batonkeys.com and click \"Open in Baton Lock\" (or load a .batonsetup file).")
                            .font(.system(size: 12))
                            .foregroundStyle(Heirloom.muted)
                            .fixedSize(horizontal: false, vertical: true)
                        HStack(spacing: 10) {
                            Button("Open batonkeys.com") {
                                model.openBatonKeysSetupInBrowser()
                            }
                            .buttonStyle(VellumPillButtonStyle())
                            Button("Load .batonsetup…") {
                                model.chooseSetupManifest()
                            }
                            .buttonStyle(VellumPillButtonStyle())
                        }
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Heirloom.parchment.opacity(0.85)))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Heirloom.stoneLine, lineWidth: 1))
                }

                Text(model.isUpdateMode
                    ? "Update mode: seals your updated vault so your trustees’ existing Key PDFs continue to unlock it—no new keys needed."
                    : setSpecificRuleText(holders: model.activeHolders))
                    .font(.system(size: 11.5))
                    .foregroundStyle(Heirloom.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.trailing, 2)
        }
        .frame(maxHeight: .infinity)
    }

    private func setSpecificRuleText(holders: [KeyHolder]) -> String {
        let inner = holders.filter { $0.circle == .family }
        let outer = holders.filter { $0.circle == .friend }
        let first = { (h: KeyHolder) -> String in
            let trimmed = h.name.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? trimmed
        }
        let innerNames = inner.map(first)
        let outerNames = outer.map(first)
        if inner.count == 2 && outer.isEmpty {
            return "Unlocks with \(innerNames[0]) and \(innerNames[1]) together. Both are required."
        }
        if inner.count == 2 && outer.count == 1 {
            return "Unlocks with \(innerNames[0]) and \(innerNames[1]) together (\(outerNames[0]) alone can’t stand in for a missing inner-circle key)."
        }
        if inner.count == 2 && outer.count >= 2 {
            return "Unlocks with \(innerNames[0]) and \(innerNames[1]), or either one plus any 2 outer-circle trustees. Still opens if any 1 can’t be reached."
        }
        if inner.count >= 3 && outer.count < 2 {
            return "Unlocks with any 2 of your \(inner.count) inner-circle trustees. Still opens if any 1 can’t be reached."
        }
        if inner.count >= 3 && outer.count >= 2 {
            return "Unlocks with any 2 inner-circle trustees, or 1 inner + any 2 outer-circle trustees."
        }
        return "Add at least 2 inner-circle trustees to unlock your vault."
    }

    // MARK: - Stage 3: Open Vault (DMS3 Recovery Keys OR age Secret Key)

    private func unlockSetupView(summary: VaultFileSummary?) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("OPEN VAULT")
                        .font(.system(size: 10.5, weight: .semibold))
                        .tracking(1.1)
                        .foregroundStyle(Heirloom.brass)
                    Text(summary?.url.lastPathComponent ?? "Combining recovery keys")
                        .font(Heirloom.serif(19, weight: .semibold))
                        .foregroundStyle(Heirloom.ink)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if let s = summary {
                        Text("\(Heirloom.formatBytes(s.archiveSize)) · Encrypted Baton Keys vault")
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundStyle(Heirloom.muted)
                    } else {
                        Text("Drop your encrypted vault anytime to unlock directly, or reveal the reconstructed decryption key.")
                            .font(.system(size: 11.5))
                            .foregroundStyle(Heirloom.muted)
                    }
                }
                Spacer()
                Button("Reset") {
                    model.reset()
                }
                .buttonStyle(VellumPillButtonStyle())
            }

            if summary != nil {
                segmentedPill(
                    options: UnlockMethod.allCases,
                    selected: model.unlockMethod,
                    title: \.rawValue,
                    onSelect: { model.unlockMethod = $0 }
                )
            }

            if model.unlockMethod == .recoveryKeys || summary == nil {
                unlockWithKeysView(hasArchive: summary != nil)
            } else {
                unlockWithSecretKeyView
            }

            HStack {
                if summary == nil {
                    Button {
                        model.chooseArchiveToUnlock()
                    } label: {
                        Label("Attach .zip.age Vault…", systemImage: "doc.zipper")
                    }
                    .buttonStyle(VellumPillButtonStyle())
                }
                Spacer()
                if summary != nil {
                    Button {
                        model.startUnlocking()
                    } label: {
                        Label("Unlock Vault", systemImage: "lock.open.fill")
                            .frame(minWidth: 150)
                    }
                    .buttonStyle(EmeraldPillButtonStyle())
                    .disabled(!model.canUnlockArchive)
                }
            }
        }
    }

    private func unlockWithKeysView(hasArchive: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if let prog = model.keyCombineProgress {
                HStack {
                    if model.recoveredSecretKey != nil {
                        BadgePill(
                            icon: "checkmark.seal.fill",
                            text: "Set \(prog.setId) · Quorum reached (\(prog.have)/\(prog.needed) shares)",
                            tint: Heirloom.emerald,
                            bg: Heirloom.emeraldSoft,
                            border: Heirloom.emeraldLine
                        )
                    } else {
                        BadgePill(
                            icon: "key.fill",
                            text: "Set \(prog.setId) · \(prog.have) of \(prog.needed) shares",
                            tint: Heirloom.brass,
                            bg: Heirloom.brassSoft,
                            border: Heirloom.brassLine
                        )
                    }
                    Spacer()
                    Button("+ Add Key PDF…") {
                        model.chooseKeyFiles()
                    }
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(Heirloom.emerald)
                    .buttonStyle(.plain)
                }
            } else {
                HStack {
                    Text("Drop recovery key PDFs or QR photos anywhere in this window.")
                        .font(.system(size: 12))
                        .foregroundStyle(Heirloom.muted)
                    Spacer()
                    Button("Add Key PDF…") {
                        model.chooseKeyFiles()
                    }
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(Heirloom.emerald)
                    .buttonStyle(.plain)
                }
            }

            if !model.scannedKeys.isEmpty {
                ScrollView {
                    VStack(spacing: 6) {
                        ForEach(model.scannedKeys) { key in
                            HStack(spacing: 8) {
                                Image(systemName: "key.fill")
                                    .font(.system(size: 11))
                                    .foregroundStyle(Heirloom.emerald)
                                Text(key.label)
                                    .font(.system(size: 12.5, weight: .medium))
                                    .foregroundStyle(Heirloom.ink)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Spacer()
                                Text("\(key.shareCount) \(key.shareCount == 1 ? "share" : "shares")")
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(Heirloom.muted)
                                Button {
                                    model.removeScannedKey(id: key.id)
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .foregroundStyle(Heirloom.subtle)
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Heirloom.parchment.opacity(0.8)))
                            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(Heirloom.stoneLine, lineWidth: 1))
                        }
                    }
                }
                .frame(maxHeight: 120)
            }

            if model.recoveredSecretKey == nil {
                HStack(spacing: 8) {
                    compactTextField("Or type a DMS4/… or DMS3/… key code", text: $model.manualKeyText)
                        .onSubmit { model.addManualKeyText() }
                    Button("Add") {
                        model.addManualKeyText()
                    }
                    .buttonStyle(VellumPillButtonStyle())
                    .disabled(model.manualKeyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }

            if let recovered = model.recoveredSecretKey {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(hasArchive ? "Decryption key reconstructed in memory" : "Recovered decryption key")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Heirloom.emerald)
                        Spacer()
                        Button(model.showRecoveredSecretKey ? "Hide" : "Reveal decryption key") {
                            model.showRecoveredSecretKey.toggle()
                        }
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(Heirloom.emerald)
                        .buttonStyle(.plain)
                    }
                    if model.showRecoveredSecretKey {
                        Text(recovered)
                            .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(Heirloom.ink)
                            .textSelection(.enabled)
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Heirloom.vellum))
                    } else {
                        Text(hasArchive
                             ? "Click “Unlock Vault” to decrypt directly without exposing or copying the decryption key."
                             : "Attach your .zip.age vault below to unlock directly, or click “Reveal decryption key” to copy it.")
                            .font(.system(size: 11.5))
                            .foregroundStyle(Heirloom.muted)
                    }
                }
                .padding(12)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Heirloom.emeraldSoft))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Heirloom.emeraldLine, lineWidth: 1))
            }

            Spacer(minLength: 0)
        }
    }

    private var unlockWithSecretKeyView: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Decryption Key")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(Heirloom.ink)

            passphraseField(
                placeholder: "AGE-SECRET-KEY-PQ-1… or AGE-SECRET-KEY-1…",
                text: $model.manualSecretKey,
                revealed: model.showSecretKey,
                onSubmit: { if model.canUnlockArchive { model.startUnlocking() } }
            )

            Toggle(isOn: $model.showSecretKey) {
                Text("Show decryption key")
                    .font(.system(size: 12))
                    .foregroundStyle(Heirloom.muted)
            }
            .toggleStyle(.checkbox)

            Text("Your vault is verified before anything is extracted. No files are written if the key is wrong or the vault was modified.")
                .font(.system(size: 11.5))
                .foregroundStyle(Heirloom.subtle)
                .fixedSize(horizontal: false, vertical: true)

            Spacer(minLength: 0)
        }
    }

    // MARK: - Stage 4: Working Progress

    private func workingView(mode: WorkMode, fraction: Double, currentFile: String, filesDone: Int, totalFiles: Int) -> some View {
        VStack(spacing: 18) {
            Spacer()

            ZStack {
                Circle()
                    .fill(Heirloom.emeraldSoft)
                    .frame(width: 64, height: 64)
                Image(systemName: mode == .unlocking ? "lock.open.fill" : "lock.fill")
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundStyle(Heirloom.emerald)
            }

            VStack(spacing: 6) {
                Text(mode.verb)
                    .font(Heirloom.serif(21, weight: .regular))
                    .foregroundStyle(Heirloom.ink)
                Text(currentFile)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(Heirloom.muted)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: 400)
            }

            VStack(spacing: 8) {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule(style: .continuous)
                            .fill(Heirloom.stoneSoft)
                        Capsule(style: .continuous)
                            .fill(Heirloom.emerald)
                            .frame(width: max(8, geo.size.width * CGFloat(min(1, max(0, fraction)))))
                    }
                }
                .frame(height: 8)

                HStack {
                    Text("\(filesDone.formatted()) of \(totalFiles.formatted()) \(totalFiles == 1 ? "file" : "files")")
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(Heirloom.muted)
                    Spacer()
                    Text("\(Int((fraction * 100).rounded()))%")
                        .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(Heirloom.emerald)
                }
            }
            .padding(.horizontal, 12)

            Spacer()

            Button("Cancel") {
                model.cancelWork()
            }
            .buttonStyle(VellumPillButtonStyle())
        }
    }

    private func draggableFileCard(
        icon: String,
        title: String,
        subtitle: String,
        isEmerald: Bool,
        url: URL
    ) -> some View {
        let tint = isEmerald ? Heirloom.emerald : Heirloom.brassSolid
        let soft = isEmerald ? Heirloom.emeraldSoft : Heirloom.brassSoft
        let line = isEmerald ? Heirloom.emeraldLine : Heirloom.brassLine
        let tagText = isEmerald ? Heirloom.emerald : Heirloom.brassInk

        return HStack(spacing: 12) {
            VStack(spacing: 3) {
                ForEach(0..<3, id: \.self) { _ in
                    HStack(spacing: 3) {
                        Circle().fill(Heirloom.muted.opacity(0.45)).frame(width: 3.5, height: 3.5)
                        Circle().fill(Heirloom.muted.opacity(0.45)).frame(width: 3.5, height: 3.5)
                    }
                }
            }

            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(soft)
                    .frame(width: 40, height: 40)
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(line, lineWidth: 1))
                Image(systemName: icon)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(tint)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(Heirloom.ink)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(subtitle)
                    .font(.system(size: 11.5))
                    .foregroundStyle(Heirloom.muted)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }

            Spacer()

            Text("Drag")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(tagText)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Capsule().fill(soft))
                .overlay(Capsule().stroke(line, lineWidth: 1))
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 12)
        .background(RoundedRectangle(cornerRadius: 13, style: .continuous).fill(Heirloom.vellum))
        .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).stroke(line, lineWidth: 1.5))
        .shadow(color: Color.black.opacity(0.08), radius: 6, x: 0, y: 2)
        .onDrag {
            NSItemProvider(object: url as NSURL)
        }
    }

    // MARK: - Stage 5A: Enforced Two-Stage Vault Flow (Step 3: Upload on batonkeys.com -> Step 4: 1-by-1 Distribute Keys)

    private func vaultCreatedDoneView(result: VaultCreatedResult) -> some View {
        return VStack(alignment: .leading, spacing: 14) {
            if !result.uploadConfirmed {
                // SCREEN 4: STEP 3 OF 4 — Handoff to batonkeys.com
                VStack(alignment: .leading, spacing: 4) {
                    Text("STEP 3 OF 4 · ON BATONKEYS.COM")
                        .font(.system(size: 10, weight: .semibold))
                        .tracking(1.0)
                        .foregroundStyle(Heirloom.brass)
                    Text("Upload your encrypted vault")
                        .font(Heirloom.serif(20, weight: .semibold))
                        .foregroundStyle(Heirloom.ink)
                    Text("Drag your sealed vault card into Step 3 on batonkeys.com to upload it.")
                        .font(.system(size: 12.5))
                        .foregroundStyle(Heirloom.muted)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 2)
                }

                // Tactile draggable .zip.age vault card
                VStack(alignment: .trailing, spacing: 6) {
                    draggableFileCard(
                        icon: "archivebox.fill",
                        title: result.archiveURL.lastPathComponent,
                        subtitle: "\(result.fileCount.formatted()) files · \(Heirloom.formatBytes(result.archiveSize)) · Set \(result.setId)",
                        isEmerald: false,
                        url: result.archiveURL
                    )

                    Button("Reveal in Finder") {
                        model.revealInFinder(result.archiveURL)
                    }
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Heirloom.emerald)
                    .underline()
                    .buttonStyle(.plain)
                }

                // Primary web handoff button
                Button("Return to batonkeys.com to upload →") {
                    model.openBatonKeysUpload(setId: result.setId, publicKey: result.publicKey)
                }
                .buttonStyle(EmeraldPillButtonStyle())

                // Unboxed keep-open note underneath
                HStack(alignment: .top, spacing: 8) {
                    Circle()
                        .fill(Heirloom.brassSolid)
                        .frame(width: 7, height: 7)
                        .padding(.top, 5)
                    Text("\(Text("Keep Baton Lock open.").fontWeight(.semibold).foregroundStyle(Heirloom.ink)) Once your vault is uploaded, you will return here to distribute your keys.")
                        .font(.system(size: 12))
                        .foregroundStyle(Heirloom.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 0)

                HStack {
                    Button("Discard keys & start over") {
                        model.showCancelConfirm = true
                    }
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Heirloom.crimson)
                    .buttonStyle(.plain)

                    Spacer()

                    Button("Upload done → Continue to Step 4") {
                        model.confirmUpload()
                    }
                    .buttonStyle(EmeraldSoftPillButtonStyle())
                    .help("Use this if batonkeys.com already confirmed your upload and didn’t switch back automatically")
                }
            } else if !model.distributionBriefingAcknowledged {
                // SCREEN 5A: STEP 4 OF 4 — Pre-distribution security interstitial
                VStack(alignment: .leading, spacing: 14) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("STEP 4 OF 4 · BEFORE YOU SEND KEYS")
                            .font(.system(size: 10, weight: .semibold))
                            .tracking(1.0)
                            .foregroundStyle(Heirloom.brass)
                        Text("How to send keys safely")
                            .font(Heirloom.serif(20, weight: .semibold))
                            .foregroundStyle(Heirloom.ink)
                        Text("\(Text("This is the most sensitive step.").fontWeight(.semibold).foregroundStyle(Heirloom.ink)) Your vault stays protected only if your keys are never stored together in one place.")
                            .font(.system(size: 12.5))
                            .foregroundStyle(Heirloom.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    // Card 1: Never email
                    HStack(alignment: .top, spacing: 11) {
                        ZStack {
                            Circle()
                                .fill(Heirloom.crimson.opacity(0.12))
                                .frame(width: 28, height: 28)
                            Image(systemName: "nosign")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(Heirloom.crimson)
                        }
                        .padding(.top, 1)

                        VStack(alignment: .leading, spacing: 3) {
                            Text("Never send keys by email—or in a group chat")
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(Heirloom.crimson)
                            Text("Email keeps every Key PDF together in your \(Text("Sent").fontWeight(.semibold)) folder and on your email provider’s servers. Anyone who accesses your email account would hold all the keys at once.")
                                .font(.system(size: 12))
                                .foregroundStyle(Heirloom.ink.opacity(0.88))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(13)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Heirloom.crimsonSoft))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Heirloom.crimsonLine, lineWidth: 1))

                    // Card 2: Safe ways
                    VStack(alignment: .leading, spacing: 10) {
                        Text("SAFE WAYS TO SEND EACH KEY")
                            .font(.system(size: 10, weight: .bold))
                            .tracking(0.8)
                            .foregroundStyle(Heirloom.emerald)

                        HStack(alignment: .top, spacing: 10) {
                            ZStack {
                                Circle()
                                    .fill(Heirloom.emerald.opacity(0.12))
                                    .frame(width: 26, height: 26)
                                Image(systemName: "bubble.left.and.bubble.right.fill")
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .foregroundStyle(Heirloom.emerald)
                            }
                            .padding(.top, 1)
                            Text("\(Text("End-to-end encrypted chat (Signal, WhatsApp, or blue-bubble iMessage):").fontWeight(.semibold)) Send each key in a private one-to-one chat (never green-bubble threads) and \(Text("immediately delete it from your side").fontWeight(.semibold)) (choose “Delete for me”, not “Unsend”—and in Apple Messages also clear \(Text("Recently Deleted").fontWeight(.semibold))).")
                                .font(.system(size: 12))
                                .foregroundStyle(Heirloom.ink)
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        HStack(alignment: .top, spacing: 10) {
                            ZStack {
                                Circle()
                                    .fill(Heirloom.emerald.opacity(0.12))
                                    .frame(width: 26, height: 26)
                                Image(systemName: "printer.fill")
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .foregroundStyle(Heirloom.emerald)
                            }
                            .padding(.top, 1)
                            Text("\(Text("Print and send by post (or hand over in person):").fontWeight(.semibold)) Print each PDF directly from Baton Lock—no digital copy ever leaves this Mac.")
                                .font(.system(size: 12))
                                .foregroundStyle(Heirloom.ink)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(13)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Heirloom.emeraldSoft))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Heirloom.emeraldLine, lineWidth: 1))

                    Spacer(minLength: 0)

                    HStack {
                        Button("Discard keys & start over") {
                            model.showCancelConfirm = true
                        }
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Heirloom.crimson)
                        .buttonStyle(.plain)

                        Spacer()

                        Button("I understand — start sending keys →") {
                            model.distributionBriefingAcknowledged = true
                        }
                        .buttonStyle(EmeraldPillButtonStyle())
                    }
                }
            } else {
                // SCREEN 5B: STEP 4 OF 4 — One-by-one key distribution walkthrough
                let keys = result.keyFiles
                let remainingCount = keys.filter { !$0.destroyed }.count
                let doneCount = keys.count - remainingCount
                let idx = min(max(0, model.activeKeyIndex), max(0, keys.count - 1))
                let cur = keys[idx]
                let isInner = cur.circle == .family
                let canAdvance = model.sentKeyChecked && model.chatDeletedChecked

                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("STEP 4 OF 4 · HERE IN BATON LOCK")
                            .font(.system(size: 10, weight: .semibold))
                            .tracking(1.0)
                            .foregroundStyle(Heirloom.emerald)
                        Text("Send keys to your trustees")
                            .font(Heirloom.serif(20, weight: .semibold))
                            .foregroundStyle(Heirloom.ink)
                        Text("Send each trustee their key privately—one at a time—then clear the temporary copy from this Mac.")
                            .font(.system(size: 12))
                            .foregroundStyle(Heirloom.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 6) {
                        Text("\(doneCount) of \(keys.count) done")
                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                            .foregroundStyle(Heirloom.muted)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(Capsule().fill(Heirloom.stoneSoft))
                        Button("Review safety guide") {
                            model.distributionBriefingAcknowledged = false
                        }
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(Heirloom.emerald)
                        .buttonStyle(.plain)
                    }
                }

                // Holder progress pill strip
                FlowLayout(spacing: 6) {
                    ForEach(Array(keys.enumerated()), id: \.element.id) { i, item in
                        let isCur = i == idx
                        Button {
                            model.selectKeyHolder(index: i)
                        } label: {
                            Text("\(item.destroyed ? "✓ " : "")\(item.holderName)")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(item.destroyed ? Heirloom.emerald : (isCur ? .white : Heirloom.muted))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
                                .background(
                                    Capsule().fill(
                                        item.destroyed ? Heirloom.emeraldSoft : (isCur ? Heirloom.emerald : Heirloom.parchment)
                                    )
                                )
                                .overlay(
                                    Capsule().stroke(
                                        item.destroyed ? Heirloom.emeraldLine : (isCur ? Heirloom.emerald : Heirloom.stoneLine),
                                        lineWidth: 1
                                    )
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }

                // Single active holder card
                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 10) {
                        ZStack {
                            Circle()
                                .fill(isInner ? Heirloom.emeraldSoft : Heirloom.brassSoft)
                                .frame(width: 36, height: 36)
                                .overlay(Circle().stroke(isInner ? Heirloom.emeraldLine : Heirloom.brassLine, lineWidth: 1))
                            Text(String(cur.holderName.trimmingCharacters(in: .whitespaces).prefix(1)).uppercased())
                                .font(.system(size: 14, weight: .bold))
                                .foregroundStyle(isInner ? Heirloom.emerald : Heirloom.brass)
                        }
                        VStack(alignment: .leading, spacing: 1) {
                            Text(cur.holderName)
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(Heirloom.ink)
                            Text(cur.circle.label)
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(isInner ? Heirloom.emerald : Heirloom.brass)
                        }
                        Spacer()
                        if cur.destroyed {
                            BadgePill(icon: "checkmark.circle.fill", text: "Cleared from Mac", tint: Heirloom.emerald, bg: Heirloom.emeraldSoft, border: Heirloom.emeraldLine)
                        }
                    }

                    if cur.destroyed {
                        HStack(spacing: 8) {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(Heirloom.emerald)
                            Text("\(cur.filename) was securely removed from this Mac.")
                                .font(.system(size: 12))
                                .foregroundStyle(Heirloom.emerald)
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Heirloom.vellum))
                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Heirloom.emeraldLine, lineWidth: 1))
                    } else {
                        // All three delivery options grouped together: Drag card, Share, or Print
                        VStack(alignment: .leading, spacing: 8) {
                            draggableFileCard(
                                icon: "key.fill",
                                title: cur.filename,
                                subtitle: "Drag to Signal, WhatsApp, or blue iMessage",
                                isEmerald: true,
                                url: cur.url
                            )

                            HStack(spacing: 8) {
                                Text("Or:")
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundStyle(Heirloom.muted)

                                ShareLink(item: cur.url) {
                                    Label("Share…", systemImage: "square.and.arrow.up")
                                        .frame(maxWidth: .infinity)
                                }
                                .buttonStyle(VellumPillButtonStyle())

                                Button {
                                    model.printKeyPDF(cur.url)
                                } label: {
                                    Label("Print", systemImage: "printer")
                                        .frame(maxWidth: .infinity)
                                }
                                .buttonStyle(VellumPillButtonStyle())
                            }
                        }

                        // Explicit safety confirmations
                        VStack(alignment: .leading, spacing: 9) {
                            Toggle(isOn: $model.sentKeyChecked) {
                                Text("I sent or printed \(cur.holderName)’s key PDF.")
                                    .font(.system(size: 12))
                                    .foregroundStyle(Heirloom.ink)
                            }
                            .toggleStyle(.checkbox)

                            Toggle(isOn: $model.chatDeletedChecked) {
                                Text("I deleted my copy from the chat (and Messages’ Recently Deleted, if used) or printed it—Baton Lock clears the local PDF next.")
                                    .font(.system(size: 12))
                                    .foregroundStyle(Heirloom.ink)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .toggleStyle(.checkbox)
                        }
                        .padding(.top, 2)
                    }

                    Spacer(minLength: 0)
                }
                .padding(14)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Heirloom.parchment.opacity(0.85)))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Heirloom.stoneLine, lineWidth: 1))

                HStack {
                    Button("Discard keys & start over") {
                        model.showCancelConfirm = true
                    }
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Heirloom.crimson)
                    .buttonStyle(.plain)

                    Spacer()

                    if cur.destroyed {
                        Button(remainingCount > 0 ? "Next trustee →" : "Finish →") {
                            model.advanceToNextUndestroyedKey()
                        }
                        .buttonStyle(EmeraldPillButtonStyle())
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                    } else {
                        Button {
                            model.destroyCurrentKeyAndAdvance()
                        } label: {
                            Text(remainingCount > 1 ? "Clear local copy & next →" : "Clear local copy & finish →")
                                .lineLimit(1)
                        }
                        .buttonStyle(EmeraldPillButtonStyle())
                        .fixedSize(horizontal: true, vertical: false)
                        .disabled(!canAdvance)
                    }
                }
            }
        }
    }

    // MARK: - Stage 5C: All Keys Distributed -> Return to batonkeys.com (Screen 6)

    private func keysDistributedDoneView(setId: String) -> some View {
        VStack(spacing: 16) {
            Spacer(minLength: 8)

            ZStack {
                Circle()
                    .fill(Heirloom.emeraldSoft)
                    .frame(width: 62, height: 62)
                Image(systemName: "checkmark")
                    .font(.system(size: 26, weight: .semibold))
                    .foregroundStyle(Heirloom.emerald)
            }

            VStack(spacing: 5) {
                Text("FINISHED IN BATON LOCK")
                    .font(.system(size: 10.5, weight: .semibold))
                    .tracking(1.1)
                    .foregroundStyle(Heirloom.emerald)
                Text("All keys sent & cleared from this Mac")
                    .font(Heirloom.serif(21, weight: .regular))
                    .foregroundStyle(Heirloom.ink)
                    .multilineTextAlignment(.center)
                Text("Set \(setId) · Local copies removed")
                    .font(.system(size: 12))
                    .foregroundStyle(Heirloom.muted)
            }

            Text("You can safely close Baton Lock and return to batonkeys.com to finish the process.")
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(Heirloom.ink)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, 14)
                .padding(.horizontal, 18)
                .frame(maxWidth: .infinity)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Heirloom.parchment.opacity(0.85)))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Heirloom.stoneLine, lineWidth: 1))

            Spacer(minLength: 0)

            HStack(spacing: 10) {
                Button {
                    model.quitApp()
                } label: {
                    Text("Quit Baton Lock")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(VellumPillButtonStyle())

                Button {
                    model.returnToBatonKeys(setId: setId)
                } label: {
                    Text("Return to batonkeys.com ↗")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(BrassPillButtonStyle())
            }
        }
    }

    // MARK: - Stage 5B: Updated Vault Done (No New Keys Needed!)

    private func vaultUpdatedDoneView(result: VaultUpdatedResult) -> some View {
        VStack(spacing: 16) {
            Spacer(minLength: 4)

            ZStack {
                Circle()
                    .fill(Heirloom.emeraldSoft)
                    .frame(width: 60, height: 60)
                Image(systemName: "checkmark.seal.fill")
                    .font(.system(size: 28))
                    .foregroundStyle(Heirloom.emerald)
            }

            VStack(spacing: 5) {
                Text("STEP 2 OF 2 · ON BATONKEYS.COM")
                    .font(.system(size: 10, weight: .semibold))
                    .tracking(1.0)
                    .foregroundStyle(Heirloom.brass)
                Text("Upload your updated vault")
                    .font(Heirloom.serif(21, weight: .semibold))
                    .foregroundStyle(Heirloom.ink)
                Text("Set \(result.setId) · \(result.fileCount.formatted()) \(result.fileCount == 1 ? "file" : "files") · \(Heirloom.formatBytes(result.archiveSize)) · Your trustees’ existing keys keep working")
                    .font(.system(size: 12))
                    .foregroundStyle(Heirloom.muted)
                    .multilineTextAlignment(.center)
            }

            VStack(alignment: .trailing, spacing: 6) {
                draggableFileCard(
                    icon: "archivebox.fill",
                    title: result.archiveURL.lastPathComponent,
                    subtitle: "Drag this card into batonkeys.com to replace your vault",
                    isEmerald: false,
                    url: result.archiveURL
                )

                Button("Reveal in Finder") {
                    model.revealInFinder(result.archiveURL)
                }
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(Heirloom.emerald)
                .underline()
                .buttonStyle(.plain)
            }

            Spacer(minLength: 0)

            HStack(spacing: 10) {
                Button("Done") {
                    model.resetToStart()
                }
                .buttonStyle(VellumPillButtonStyle())

                Button {
                    model.openBatonKeysUpdate(setId: result.setId)
                } label: {
                    Text("Open batonkeys.com to Upload ↗")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(BrassPillButtonStyle())
            }
        }
    }

    // MARK: - Stage 6: Unlocked Done

    private func unlockedNoteDoneView(note: InMemoryNote, archiveURL: URL) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("UNLOCKED IN MEMORY · ZERO FILES WRITTEN")
                        .font(.system(size: 10, weight: .semibold))
                        .tracking(1.0)
                        .foregroundStyle(Heirloom.emerald)
                    Text(note.filename)
                        .font(Heirloom.serif(19, weight: .semibold))
                        .foregroundStyle(Heirloom.ink)
                }
                Spacer()
                HStack(spacing: 10) {
                    Text("\(note.byteCount) B")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(Heirloom.subtle)
                    if noteRevealed {
                        Button {
                            noteRevealed = false
                        } label: {
                            Label("Hide", systemImage: "eye.slash")
                                .font(.system(size: 11.5, weight: .semibold))
                        }
                        .buttonStyle(VellumPillButtonStyle())
                    }
                }
            }

            Group {
                if noteRevealed {
                    ScrollView {
                        Text(note.text)
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(Heirloom.ink)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(10)
                    }
                } else {
                    VStack(spacing: 12) {
                        ZStack {
                            Circle()
                                .fill(Heirloom.emeraldSoft)
                                .frame(width: 52, height: 52)
                            Image(systemName: "eye.slash.fill")
                                .font(.system(size: 20, weight: .medium))
                                .foregroundStyle(Heirloom.emerald)
                        }
                        VStack(spacing: 4) {
                            Text("Private note hidden")
                                .font(Heirloom.serif(17, weight: .semibold))
                                .foregroundStyle(Heirloom.ink)
                            Text("Make sure nobody can see your screen before revealing.")
                                .font(.system(size: 12))
                                .foregroundStyle(Heirloom.muted)
                                .multilineTextAlignment(.center)
                        }
                        Button {
                            noteRevealed = true
                        } label: {
                            Label("Reveal Note", systemImage: "eye")
                        }
                        .buttonStyle(VellumPillButtonStyle())
                        .padding(.top, 2)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(20)
                }
            }
            .background(RoundedRectangle(cornerRadius: 10).fill(Heirloom.parchment))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Heirloom.emeraldLine, lineWidth: 1))

            HStack(spacing: 10) {
                Button("Save File to Disk…") {
                    model.saveUnlockedNoteToDisk(note)
                }
                .buttonStyle(VellumPillButtonStyle())
                Spacer()
                Button("Close & Wipe from Memory") {
                    noteRevealed = false
                    model.reset()
                }
                .buttonStyle(EmeraldPillButtonStyle())
            }
        }
        .onAppear {
            noteRevealed = false
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            noteRevealed = false
        }
    }

    private func unlockedDoneView(result: ExtractResult) -> some View {
        VStack(spacing: 16) {
            Spacer(minLength: 4)

            ZStack {
                Circle()
                    .fill(Heirloom.emeraldSoft)
                    .frame(width: 60, height: 60)
                Image(systemName: "lock.open.fill")
                    .font(.system(size: 26))
                    .foregroundStyle(Heirloom.emerald)
            }

            VStack(spacing: 5) {
                Text("Archive unlocked")
                    .font(Heirloom.serif(22, weight: .regular))
                    .foregroundStyle(Heirloom.ink)
                Text("\(result.fileCount.formatted()) \(result.fileCount == 1 ? "file" : "files") · \(Heirloom.formatBytes(result.totalBytes))")
                    .font(.system(size: 12.5))
                    .foregroundStyle(Heirloom.muted)
            }

            BadgePill(
                icon: "checkmark.shield.fill",
                text: "age v1 (ChaCha20-Poly1305) authenticated",
                tint: Heirloom.emerald,
                bg: Heirloom.emeraldSoft,
                border: Heirloom.emeraldLine
            )

            Text(result.destinationURL.lastPathComponent)
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(Heirloom.muted)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Heirloom.parchment))

            Spacer(minLength: 0)

            HStack(spacing: 10) {
                Button {
                    model.openInFinder(result.destinationURL)
                } label: {
                    Label("Open Folder in Finder", systemImage: "folder.fill")
                }
                .buttonStyle(EmeraldPillButtonStyle())

                Button("Done") {
                    model.reset()
                }
                .buttonStyle(VellumPillButtonStyle())
            }
        }
    }

    // MARK: - Reusable Controls

    private func segmentedPill<T: Hashable>(
        options: [T],
        selected: T,
        title: KeyPath<T, String>,
        onSelect: @escaping (T) -> Void
    ) -> some View {
        HStack(spacing: 4) {
            ForEach(options, id: \.self) { opt in
                let isSelected = opt == selected
                Button {
                    onSelect(opt)
                } label: {
                    Text(opt[keyPath: title])
                        .font(.system(size: 12, weight: isSelected ? .semibold : .medium))
                        .foregroundStyle(isSelected ? Heirloom.ink : Heirloom.muted)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 7)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(isSelected ? Heirloom.vellum : Color.clear)
                                .shadow(color: Color.black.opacity(isSelected ? 0.06 : 0), radius: 2, y: 1)
                        )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Heirloom.parchment))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Heirloom.stoneLine, lineWidth: 1))
    }

    private func compactTextField(_ placeholder: String, text: Binding<String>) -> some View {
        TextField(placeholder, text: text)
            .textFieldStyle(.plain)
            .font(.system(size: 12.5))
            .foregroundStyle(Heirloom.ink)
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Heirloom.parchment.opacity(0.75)))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(Heirloom.stoneLine, lineWidth: 1))
    }

    private func passphraseField(
        placeholder: String,
        text: Binding<String>,
        revealed: Bool,
        onSubmit: @escaping () -> Void
    ) -> some View {
        Group {
            if revealed {
                TextField(placeholder, text: text)
                    .font(.system(size: 13.5, design: .monospaced))
            } else {
                SecureField(placeholder, text: text)
                    .font(.system(size: 13.5))
            }
        }
        .textFieldStyle(.plain)
        .foregroundStyle(Heirloom.ink)
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Heirloom.parchment.opacity(0.75)))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Heirloom.stoneLine, lineWidth: 1))
        .onSubmit(onSubmit)
    }

    // MARK: - Drop handler

    private func handleDrop(providers: [NSItemProvider]) -> Bool {
        let valid = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
        guard !valid.isEmpty else { return false }

        Task {
            var collected: [URL] = []
            for provider in valid {
                if let url = await loadFileURL(from: provider) {
                    collected.append(url)
                }
            }
            if !collected.isEmpty {
                await MainActor.run {
                    model.handleIncoming(urls: collected)
                }
            }
        }
        return true
    }

    private func loadFileURL(from provider: NSItemProvider) async -> URL? {
        await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                if let data = item as? Data, let url = URL(dataRepresentation: data, relativeTo: nil) {
                    continuation.resume(returning: url)
                } else if let url = item as? URL {
                    continuation.resume(returning: url)
                } else if let str = item as? String, let url = URL(string: str) {
                    continuation.resume(returning: url)
                } else {
                    continuation.resume(returning: nil)
                }
            }
        }
    }
}

private struct ClickableDropArea<Content: View>: View {
    let isTargeted: Bool
    var cornerRadius: CGFloat = 14
    var dash: [CGFloat] = [6, 5]
    let action: (() -> Void)?
    @ViewBuilder let content: () -> Content

    @State private var isHovering = false

    var body: some View {
        let active = isTargeted || (isHovering && action != nil)
        let box = ZStack {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(isTargeted ? Heirloom.emeraldSoft : (active ? Heirloom.emeraldSoft.opacity(0.45) : Heirloom.parchment.opacity(0.65)))
                .overlay(
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .strokeBorder(
                            active ? Heirloom.emerald : Heirloom.stoneLine,
                            style: StrokeStyle(lineWidth: 1.5, dash: dash)
                        )
                )
            content()
        }
        .contentShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .onHover { hovering in
            guard action != nil else { return }
            if hovering != isHovering {
                isHovering = hovering
                if hovering {
                    NSCursor.pointingHand.push()
                } else {
                    NSCursor.pop()
                }
            }
        }
        .onDisappear {
            if isHovering {
                isHovering = false
                NSCursor.pop()
            }
        }

        if let action {
            Button(action: action) {
                box
            }
            .buttonStyle(.plain)
        } else {
            box
        }
    }
}
