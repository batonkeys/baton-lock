import BatonCardCore
import BatonZipCore
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

enum BatonLockMode {
    case unlock
    case create
}

struct ContentView: View {
    @ObservedObject var unlockModel: UnlockModel
    @ObservedObject var createModel: CreateVaultModel
    @ObservedObject var personalModel: PersonalVaultIOSModel
    @ObservedObject var wallet: SavedKeyWallet
    @Binding var mode: BatonLockMode
    @Environment(\.scenePhase) private var scenePhase

    @State private var showCameraScanner = false
    @State private var showKeyFileImporter = false
    @State private var showVaultFileImporter = false
    @State private var showManualEntry = false
    @State private var showDirectKeyEntry = false
    @State private var showSavedKeysSheet = false
    @State private var saveKeyTarget: ScannedKeyItem?
    @State private var showKeyDetails = false
    @State private var showComputerKeyDrawer = false
    @State private var showTrustSheet = false
    @State private var showAboutSheet = false
    @State private var selectedPhotoItem: PhotosPickerItem?

    @State private var previewURL: URL?
    @State private var shareItem: FileItemPayload?
    @State private var exportItem: FileItemPayload?
    @State private var copiedRecently = false
    @State private var noteRevealed = false
    @State private var isPreparingZip = false
    @State private var copyResetTask: Task<Void, Never>?
    @State private var savedToast: String?

    private struct FileItemPayload: Identifiable {
        let id = UUID()
        let url: URL
    }

    var body: some View {
        ZStack {
            Heirloom.parchment.ignoresSafeArea()

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    headerBar

                    if mode == .create {
                        if personalModel.isActive {
                            PersonalVaultIOSView(model: personalModel)
                        } else {
                            CreateVaultView(
                                model: createModel,
                                onStartPersonal: { personalModel.startStandalone() },
                                onLoadPersonalManifest: { personalModel.loadPersonalManifest($0) }
                            ) {
                                withAnimation(.easeInOut(duration: 0.2)) {
                                    mode = .unlock
                                }
                            }
                        }
                    } else {
                        unlockExperience
                    }
                }
                .frame(maxWidth: Heirloom.maxReadableWidth, alignment: .leading)
                .padding(.horizontal, 18)
                .padding(.top, 10)
                .padding(.bottom, 36)
                .frame(maxWidth: .infinity)
            }
        }
        .fullScreenCover(isPresented: $showCameraScanner) {
            CameraQRScannerSheet(model: unlockModel)
        }
        .sheet(isPresented: $showManualEntry) {
            ManualCodeEntrySheet(model: unlockModel)
                .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $showDirectKeyEntry) {
            ManualCodeEntrySheet(model: unlockModel, directKeyMode: true)
                .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $showSavedKeysSheet) {
            SavedKeysSheet(wallet: wallet, unlockModel: unlockModel)
                .presentationDetents([.medium, .large])
        }
        .sheet(item: $saveKeyTarget) { item in
            SaveKeyLabelSheet(payload: item.payload, setId: item.setId, wallet: wallet) {
                savedToast = "Key saved on this device, protected by Face ID."
            }
            .presentationDetents([.medium])
        }
        .sheet(isPresented: $showTrustSheet) {
            TrustSheet()
                .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $showAboutSheet) {
            AboutSheet()
        }
        .sheet(item: Binding(
            get: { previewURL.map { FileItemPayload(url: $0) } },
            set: { previewURL = $0?.url }
        )) { payload in
            QuickLookPreviewSheet(url: payload.url)
                .ignoresSafeArea()
        }
        .sheet(item: $shareItem) { payload in
            ShareSheet(items: [payload.url])
        }
        .sheet(item: $exportItem) { payload in
            DocumentExportSheet(url: payload.url) { saved in
                if saved {
                    savedToast = "Saved copy to Files."
                }
            }
        }
        .fileImporter(
            isPresented: $showKeyFileImporter,
            allowedContentTypes: [.pdf, .image],
            allowsMultipleSelection: true
        ) { result in
            if case .success(let urls) = result {
                for url in urls {
                    unlockModel.importKeyFile(at: url)
                }
            }
        }
        .fileImporter(
            isPresented: $showVaultFileImporter,
            allowedContentTypes: [.data, .item],
            allowsMultipleSelection: false
        ) { result in
            if case .success(let urls) = result, let url = urls.first {
                unlockModel.selectArchive(at: url)
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background {
                createModel.wipeNoteDraftOnBackground()
                personalModel.wipeDraftOnBackground()
            }
        }
        .onChange(of: selectedPhotoItem) { _, newItem in
            guard let newItem else { return }
            Task {
                if let data = try? await newItem.loadTransferable(type: Data.self),
                   let image = UIImage(data: data) {
                    unlockModel.importKeyImage(image, sourceLabel: "Photo Library")
                } else {
                    unlockModel.statusBanner = (true, "Baton Lock couldn’t open that photo.")
                }
                selectedPhotoItem = nil
            }
        }
    }

    // MARK: - Single-line Brand Header

    private var headerBar: some View {
        HStack(spacing: 9) {
            BatonMarkView(size: 30)
            Text("Baton Lock")
                .font(Heirloom.serif(20, weight: .medium))
                .foregroundStyle(Heirloom.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.85)

            Spacer(minLength: 8)

            Button {
                showTrustSheet = true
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

            Button {
                showAboutSheet = true
            } label: {
                Image(systemName: "info.circle")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(Heirloom.muted)
                    .frame(width: 30, height: 30)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("About Baton Lock")
        }
        .padding(.vertical, 2)
    }

    // MARK: - Default Unlock Experience (Heir Recovery)

    private var unlockExperience: some View {
        VStack(alignment: .leading, spacing: 16) {
            heroIntro

            if let banner = unlockModel.statusBanner {
                statusBannerView(isError: banner.isError, text: banner.text)
            } else if let savedToast {
                statusBannerView(isError: false, text: savedToast)
            }

            if let note = unlockModel.unlockedNote {
                unlockedNoteExperience(note)
            } else if unlockModel.unlockedDirectory != nil {
                unlockedFilesExperience
            } else if unlockModel.isUnlocked {
                // Quorum reached: Step 01 collapses to calm green Ready, Step 02 promotes to top!
                collapsedKeysReadyCard
                openFilesActiveCard
                if !unlockModel.usedDirectSecretKey, let secretKey = unlockModel.recoveredSecretKey {
                    computerKeyDisclosure(secretKey)
                }
            } else {
                // Collecting keys: Step 01 active at top, Step 02 calm below.
                combineKeysActiveCard
                openFilesWaitingCard
            }

            if unlockModel.scannedKeys.isEmpty && unlockModel.unlockedDirectory == nil && unlockModel.unlockedNote == nil {
                Divider().overlay(Heirloom.stoneLine).padding(.top, 4)
                HStack {
                    Spacer()
                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            mode = .create
                        }
                    } label: {
                        Text("Setting up your own vault? **Create a vault →**")
                            .font(.system(size: 13))
                            .foregroundStyle(Heirloom.muted)
                    }
                    .buttonStyle(.plain)
                    Spacer()
                }
            }
        }
    }

    private var heroIntro: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !unlockModel.unlockedFiles.isEmpty {
                Text("Files unlocked")
                    .font(Heirloom.serif(29, weight: .regular))
                    .foregroundStyle(Heirloom.ink)
                Text("\(unlockModel.unlockedFiles.count) \(unlockModel.unlockedFiles.count == 1 ? "file" : "files") unlocked on this device. Save the folder to Files, or tap a file to look at it here.")
                    .font(.system(size: 14.5))
                    .foregroundStyle(Heirloom.muted)
                    .fixedSize(horizontal: false, vertical: true)
            } else if unlockModel.isUnlocked {
                Text("Ready to open the vault")
                    .font(Heirloom.serif(29, weight: .regular))
                    .foregroundStyle(Heirloom.ink)
                Text(
                    unlockModel.usedDirectSecretKey
                        ? "You have the decryption key. Now choose the locked vault file."
                        : "You have enough keys. Now choose the locked vault file."
                )
                .font(.system(size: 14.5))
                .foregroundStyle(Heirloom.muted)
                .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("Open a Baton Keys vault")
                    .font(Heirloom.serif(29, weight: .regular))
                    .foregroundStyle(Heirloom.ink)
                Text("Did someone leave you a key? Together with the other key holders, you can open their vault here. You don’t need an account, and nothing is sent anywhere.")
                    .font(.system(size: 14.5))
                    .foregroundStyle(Heirloom.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: - Step 01 Active (Combine Keys)

    private var combineKeysActiveCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            StepCardHeaderView(step: "01", label: "Add keys", active: true, pill: .next)

            Text(
                unlockModel.scannedKeys.isEmpty
                    ? "Scan each key, on paper or on a screen, until there are enough."
                    : "Keep adding keys from the other key holders."
            )
            .font(.system(size: 14))
            .foregroundStyle(Heirloom.muted)

            if ProcessInfo.processInfo.isiOSAppOnMac {
                Button {
                    showKeyFileImporter = true
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "doc.fill")
                            .font(.system(size: 16, weight: .semibold))
                        Text(unlockModel.scannedKeys.isEmpty ? "Choose Key PDFs" : "Add Another Key PDF")
                    }
                }
                .buttonStyle(EmeraldPillButtonStyle(fullWidth: true))

                HStack(spacing: 8) {
                    Button {
                        showCameraScanner = true
                    } label: {
                        Label("Scan QR", systemImage: "qrcode.viewfinder")
                    }
                    .buttonStyle(VellumPillButtonStyle(fullWidth: true))

                    PhotosPicker(selection: $selectedPhotoItem, matching: .images) {
                        Label("Photos", systemImage: "photo")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(Heirloom.ink)
                            .frame(maxWidth: .infinity)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 11)
                            .background(Capsule(style: .continuous).fill(Heirloom.vellum))
                            .overlay(Capsule(style: .continuous).stroke(Heirloom.stoneLine, lineWidth: 1))
                    }

                    Button {
                        showManualEntry = true
                    } label: {
                        Label("Code", systemImage: "keyboard")
                    }
                    .buttonStyle(VellumPillButtonStyle(fullWidth: true))
                }
            } else {
                Button {
                    showCameraScanner = true
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "qrcode.viewfinder")
                            .font(.system(size: 17, weight: .semibold))
                        Text(unlockModel.scannedKeys.isEmpty ? "Scan a Key" : "Scan Another Key")
                    }
                }
                .buttonStyle(EmeraldPillButtonStyle(fullWidth: true))

                HStack(spacing: 8) {
                    Button {
                        showKeyFileImporter = true
                    } label: {
                        Label("PDF", systemImage: "doc.fill")
                    }
                    .buttonStyle(VellumPillButtonStyle(fullWidth: true))

                    PhotosPicker(selection: $selectedPhotoItem, matching: .images) {
                        Label("Photos", systemImage: "photo")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(Heirloom.ink)
                            .frame(maxWidth: .infinity)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 11)
                            .background(Capsule(style: .continuous).fill(Heirloom.vellum))
                            .overlay(Capsule(style: .continuous).stroke(Heirloom.stoneLine, lineWidth: 1))
                    }

                    Button {
                        showManualEntry = true
                    } label: {
                        Label("Code", systemImage: "keyboard")
                    }
                    .buttonStyle(VellumPillButtonStyle(fullWidth: true))
                }
            }

            if unlockModel.scannedKeys.isEmpty {
                Button {
                    showDirectKeyEntry = true
                } label: {
                    Text("Already have the decryption key? **Paste it →**")
                        .font(.system(size: 13))
                        .foregroundStyle(Heirloom.emerald)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 2)
                }
                .buttonStyle(.plain)
            }

            if !wallet.records.isEmpty {
                Button {
                    showSavedKeysSheet = true
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "faceid")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(Heirloom.emerald)
                        Text("Use a saved key on this device (\(wallet.records.count))")
                            .font(.system(size: 13.5, weight: .medium))
                            .foregroundStyle(Heirloom.emerald)
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Heirloom.emerald.opacity(0.7))
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Heirloom.emeraldSoft))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Heirloom.emeraldLine, lineWidth: 1))
                }
                .buttonStyle(.plain)
            }

            if !unlockModel.scannedKeys.isEmpty {
                Divider().overlay(Heirloom.stoneLine)

                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            if let setId = unlockModel.setId {
                                Text("SET \(setId)")
                                    .font(.system(size: 10.5, weight: .bold))
                                    .tracking(0.8)
                                    .foregroundStyle(Heirloom.subtle)
                            }
                            Text("\(unlockModel.scannedKeys.count) \(unlockModel.scannedKeys.count == 1 ? "key" : "keys") added · more needed")
                                .font(.system(size: 13.5, weight: .semibold))
                                .foregroundStyle(Heirloom.ink)
                        }
                        Spacer()
                        Button("Clear") {
                            unlockModel.clearAll()
                        }
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Heirloom.crimson)
                    }

                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Heirloom.stoneSoft)
                            Capsule()
                                .fill(Heirloom.emerald)
                                .frame(width: max(8, geo.size.width * unlockModel.progressFraction))
                                .animation(.spring(duration: 0.35), value: unlockModel.progressFraction)
                        }
                    }
                    .frame(height: 7)

                    ForEach(Array(unlockModel.scannedKeys.enumerated()), id: \.element.id) { idx, key in
                        scannedKeyRow(index: idx + 1, key: key)
                    }

                    // Trustee pocket: allow holding their own single key for later (Face ID Keychain).
                    if unlockModel.scannedKeys.count == 1, let onlyKey = unlockModel.scannedKeys.first {
                        Button {
                            saveKeyTarget = onlyKey
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "bookmark.fill")
                                    .font(.system(size: 12))
                                Text("Save this key on this device")
                                    .font(.system(size: 13, weight: .semibold))
                            }
                            .foregroundStyle(Heirloom.emerald)
                        }
                        .buttonStyle(.plain)
                        .padding(.top, 2)
                    }
                }
            }
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Heirloom.vellum))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(Heirloom.stoneLine, lineWidth: 1))
    }

    private func scannedKeyRow(index: Int, key: ScannedKeyItem) -> some View {
        HStack(spacing: 11) {
            ZStack {
                Circle()
                    .fill(Heirloom.emeraldSoft)
                    .frame(width: 30, height: 30)
                Text("\(index)")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(Heirloom.emerald)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(key.circleDescription)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Heirloom.ink)
                Text("via \(key.sourceLabel)")
                    .font(.system(size: 12))
                    .foregroundStyle(Heirloom.subtle)
            }
            Spacer()
            Button {
                unlockModel.removeKey(key)
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 18))
                    .foregroundStyle(Heirloom.subtle)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Remove key \(index)")
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Heirloom.parchment))
    }

    // MARK: - Step 01 Collapsed (Green Ready State Once Quorum Reached)

    private var collapsedKeysReadyCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 7) {
                        Text("01")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(Heirloom.vellum)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Heirloom.emerald))
                        Text(unlockModel.usedDirectSecretKey && unlockModel.scannedKeys.isEmpty ? "DECRYPTION KEY" : "ENOUGH KEYS")
                            .font(.system(size: 11, weight: .bold))
                            .tracking(0.9)
                            .foregroundStyle(Heirloom.emerald)
                        BadgePill(icon: "checkmark", text: "Ready", tint: Heirloom.emerald, bg: Heirloom.vellum.opacity(0.85), border: Heirloom.emeraldLine)
                    }
                    Text(unlockModel.keyCountSummary)
                        .font(.system(size: 13))
                        .foregroundStyle(Heirloom.muted)
                }

                Spacer()

                HStack(spacing: 12) {
                    if !unlockModel.scannedKeys.isEmpty {
                        Button(showKeyDetails ? "Hide" : "Details") {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                showKeyDetails.toggle()
                            }
                        }
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Heirloom.emerald)
                    }

                    Button("Clear") {
                        unlockModel.clearAll()
                    }
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Heirloom.crimson)
                }
            }

            if showKeyDetails {
                VStack(spacing: 8) {
                    ForEach(Array(unlockModel.scannedKeys.enumerated()), id: \.element.id) { idx, key in
                        scannedKeyRow(index: idx + 1, key: key)
                    }
                }
                .padding(.top, 4)
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Heirloom.emeraldSoft))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(Heirloom.emeraldLine, lineWidth: 1))
    }

    // MARK: - Step 02 Waiting vs Active (Open Files)

    private var openFilesWaitingCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            StepCardHeaderView(
                step: "02",
                label: "Open the vault",
                active: false,
                pill: .waiting(unlockModel.archiveURL != nil ? "Vault loaded" : "After Step 01")
            )
            if let url = unlockModel.archiveURL, let summary = unlockModel.archiveSummary {
                HStack(spacing: 12) {
                    Image(systemName: "lock.doc.fill")
                        .font(.system(size: 20))
                        .foregroundStyle(Heirloom.emerald)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(url.lastPathComponent)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(Heirloom.ink)
                            .lineLimit(1)
                        Text("\(Heirloom.formatBytes(summary.fileSize)) · Opens when there are enough keys")
                            .font(.system(size: 12))
                            .foregroundStyle(Heirloom.muted)
                    }
                    Spacer()
                    Button("Clear") {
                        unlockModel.clearAll()
                    }
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Heirloom.crimson)
                }
                .padding(11)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Heirloom.parchment))
            } else {
                Text("When there are enough keys, choose the locked vault file.")
                    .font(.system(size: 13.5))
                    .foregroundStyle(Heirloom.muted)
            }
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Heirloom.vellum.opacity(0.85)))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(Heirloom.stoneLine, lineWidth: 1))
    }

    private var openFilesActiveCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            StepCardHeaderView(step: "02", label: "Open the vault", active: true, pill: .next)

            if let url = unlockModel.archiveURL, let summary = unlockModel.archiveSummary {
                HStack(spacing: 12) {
                    Image(systemName: "lock.doc.fill")
                        .font(.system(size: 22))
                        .foregroundStyle(Heirloom.emerald)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(url.lastPathComponent)
                            .font(.system(size: 14.5, weight: .semibold))
                            .foregroundStyle(Heirloom.ink)
                            .lineLimit(1)
                        Text(Heirloom.formatBytes(summary.fileSize))
                            .font(.system(size: 12.5))
                            .foregroundStyle(Heirloom.muted)
                    }
                    Spacer()
                    Button("Change") {
                        showVaultFileImporter = true
                    }
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(Heirloom.emerald)
                }
                .padding(12)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Heirloom.parchment))

                if unlockModel.isExtracting {
                    VStack(alignment: .leading, spacing: 8) {
                        ProgressView(value: unlockModel.extractProgress)
                            .tint(Heirloom.emerald)
                        HStack {
                            Text(unlockModel.extractCurrentFile)
                                .font(.system(size: 12.5))
                                .foregroundStyle(Heirloom.muted)
                                .lineLimit(1)
                            Spacer()
                            Button("Cancel") { unlockModel.cancelExtraction() }
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(Heirloom.crimson)
                        }
                    }
                } else {
                    Button {
                        unlockModel.unlockArchive()
                    } label: {
                        Label("Open the vault", systemImage: "lock.open.fill")
                    }
                    .buttonStyle(EmeraldPillButtonStyle(fullWidth: true))
                }
            } else {
                Text("Choose the locked vault file in Files. It’s usually in Downloads.")
                    .font(.system(size: 14))
                    .foregroundStyle(Heirloom.muted)

                Button {
                    showVaultFileImporter = true
                } label: {
                    Label("Choose locked vault file", systemImage: "folder.badge.plus")
                }
                .buttonStyle(EmeraldPillButtonStyle(fullWidth: true))
            }

            Text("You can save the unlocked files in iCloud Drive or only on this device. Or open the vault on a computer: see below.")
                .font(.system(size: 12.5))
                .foregroundStyle(Heirloom.subtle)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Heirloom.vellum))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(Heirloom.emeraldLine, lineWidth: 1.25))
    }

    // MARK: - Quiet Computer Recovery Key Disclosure (Masked by Default)

    private func computerKeyDisclosure(_ secretKey: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    showComputerKeyDrawer.toggle()
                }
            } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Opening on a computer instead?")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(Heirloom.ink)
                        Text("Copy the decryption key for Baton Lock for Mac or the offline unlocking page")
                            .font(.system(size: 12.5))
                            .foregroundStyle(Heirloom.muted)
                    }
                    Spacer()
                    Text(showComputerKeyDrawer ? "Hide" : "Show")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Heirloom.emerald)
                }
                .padding(14)
            }
            .buttonStyle(.plain)

            if showComputerKeyDrawer {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("DECRYPTION KEY")
                            .font(.system(size: 10.5, weight: .bold))
                            .tracking(1.0)
                            .foregroundStyle(Heirloom.brassLight)
                        Spacer()
                        Button {
                            copySecretKeyTemporarily(secretKey)
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: copiedRecently ? "checkmark" : "doc.on.doc")
                                    .font(.system(size: 11, weight: .semibold))
                                Text(copiedRecently ? "Copied" : "Copy")
                                    .font(.system(size: 12.5, weight: .semibold))
                            }
                            .foregroundStyle(copiedRecently ? Heirloom.obsidian : Heirloom.emeraldGlow)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 5)
                            .background(Capsule().fill(copiedRecently ? Heirloom.emeraldGlow : Color.white.opacity(0.10)))
                            .overlay(Capsule().stroke(copiedRecently ? Heirloom.emeraldGlow : Heirloom.emeraldGlow.opacity(0.45), lineWidth: 1))
                        }
                        .buttonStyle(.plain)

                        Button {
                            unlockModel.showSecretKey.toggle()
                        } label: {
                            Text(unlockModel.showSecretKey ? "Hide" : "Show")
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(Color.white.opacity(0.85))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(Capsule().fill(Color.white.opacity(0.10)))
                        }
                        .buttonStyle(.plain)
                    }

                    Text(unlockModel.showSecretKey ? secretKey : "AGE-SECRET-KEY-••••••••••••••••••••••••••••••••••••")
                        .font(.system(size: 13.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(unlockModel.showSecretKey ? Heirloom.vellum : Color.white.opacity(0.55))
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Heirloom.obsidianCard))
                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Heirloom.obsidianLine, lineWidth: 1))

                    Text(copiedRecently ? "Copied. The clipboard is cleared in 2 minutes." : "The clipboard is cleared 2 minutes after you copy.")
                        .font(.system(size: 12))
                        .foregroundStyle(Color.white.opacity(0.72))
                }
                .padding(14)
                .background(Heirloom.obsidian)
            }
        }
        .background(Heirloom.vellum)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Heirloom.stoneLine, lineWidth: 1))
    }

    // MARK: - In-Memory Unlocked Private Note View (zero files written to disk)

    private func unlockedNoteExperience(_ note: InMemoryNote) -> some View {
        ZStack {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("UNLOCKED · NOT SAVED ON THIS DEVICE")
                            .font(.system(size: 10.5, weight: .bold))
                            .tracking(1.0)
                            .foregroundStyle(Heirloom.emerald)
                        Text(note.filename)
                            .font(Heirloom.serif(22, weight: .regular))
                            .foregroundStyle(Heirloom.ink)
                    }
                    Spacer()
                    if noteRevealed {
                        Button {
                            noteRevealed = false
                        } label: {
                            Label("Hide", systemImage: "eye.slash")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(Heirloom.emerald)
                        }
                        .buttonStyle(.plain)
                    }
                }

                Group {
                    if noteRevealed {
                        ScrollView {
                            Text(note.text)
                                .font(.system(size: 13.5, design: .monospaced))
                                .foregroundStyle(Heirloom.ink)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(12)
                        }
                        .frame(minHeight: 160, maxHeight: 320)
                    } else {
                        VStack(spacing: 12) {
                            Image(systemName: "eye.slash.fill")
                                .font(.system(size: 24))
                                .foregroundStyle(Heirloom.emerald)
                            Text("Private note hidden")
                                .font(Heirloom.serif(18, weight: .semibold))
                                .foregroundStyle(Heirloom.ink)
                            Text("Make sure nobody else can see your screen.")
                                .font(.system(size: 13))
                                .foregroundStyle(Heirloom.muted)
                                .multilineTextAlignment(.center)
                            Button {
                                noteRevealed = true
                            } label: {
                                Label("Show Note", systemImage: "eye")
                            }
                            .buttonStyle(VellumPillButtonStyle())
                        }
                        .frame(maxWidth: .infinity, minHeight: 180)
                        .padding(16)
                    }
                }
                .background(RoundedRectangle(cornerRadius: 12).fill(Heirloom.parchment))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(Heirloom.emeraldLine, lineWidth: 1))

                Button {
                    UIPasteboard.general.setItems(
                        [[UIPasteboard.typeAutomatic: note.text]],
                        options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(120)]
                    )
                    copiedRecently = true
                } label: {
                    Label(copiedRecently ? "Copied (cleared in 2 minutes)" : "Copy Note (cleared after 2 minutes)", systemImage: "doc.on.doc")
                }
                .buttonStyle(VellumPillButtonStyle(fullWidth: true))

                Button {
                    noteRevealed = false
                    unlockModel.clearAll()
                } label: {
                    Text("Close Note")
                }
                .buttonStyle(EmeraldPillButtonStyle(fullWidth: true))
            }
            .padding(16)
            .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Heirloom.vellum))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(Heirloom.emeraldLine, lineWidth: 1))

            if scenePhase != .active {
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
        .onAppear {
            noteRevealed = false
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active {
                noteRevealed = false
            }
            if phase == .background {
                unlockModel.wipeUnlockedFiles()
            }
        }
    }

    // MARK: - Screen 5: Unlocked Files + Save Folder to Files + Quiet Save as .zip

    private var unlockedFilesExperience: some View {
        VStack(alignment: .leading, spacing: 14) {
            // Save folder / Save as .zip card
            VStack(alignment: .leading, spacing: 10) {
                if let dirURL = unlockModel.unlockedDirectory {
                    Button {
                        exportItem = FileItemPayload(url: dirURL)
                    } label: {
                        Label("Save folder to Files", systemImage: "folder.badge.plus")
                    }
                    .buttonStyle(EmeraldPillButtonStyle(fullWidth: true))
                }

                HStack(spacing: 10) {
                    Text("Choose **iCloud Drive** to open these on your Mac, or **On My iPhone** to keep them only here.")
                        .font(.system(size: 12.5))
                        .foregroundStyle(Heirloom.muted)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    Button(isPreparingZip ? "Packing…" : "Save as .zip") {
                        guard !isPreparingZip else { return }
                        isPreparingZip = true
                        Task {
                            defer { isPreparingZip = false }
                            do {
                                let zipURL = try await unlockModel.prepareUnlockedZipForExport()
                                exportItem = FileItemPayload(url: zipURL)
                            } catch is CancellationError {
                                return
                            } catch {
                                unlockModel.statusBanner = (true, error.localizedDescription)
                            }
                        }
                    }
                    .disabled(isPreparingZip)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(Heirloom.emerald)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(Capsule().fill(Heirloom.vellum))
                    .overlay(Capsule().stroke(Heirloom.emeraldLine, lineWidth: 1))
                }
            }
            .padding(15)
            .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Heirloom.emeraldSoft))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(Heirloom.emeraldLine, lineWidth: 1))

            // File list (native hairline-divided grouped rows; tap for QuickLook, Share button per item)
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("UNLOCKED FILES (\(unlockModel.unlockedFiles.count))")
                        .font(.system(size: 11.5, weight: .semibold))
                        .tracking(0.6)
                        .foregroundStyle(Heirloom.muted)
                    Spacer()
                    Text("Tap to preview")
                        .font(.system(size: 12))
                        .foregroundStyle(Heirloom.muted)
                }
                .padding(.horizontal, 4)

                VStack(spacing: 0) {
                    ForEach(Array(unlockModel.unlockedFiles.enumerated()), id: \.element.id) { idx, file in
                        if idx > 0 {
                            Divider()
                                .overlay(Heirloom.stoneLine)
                                .padding(.leading, 54)
                        }
                        HStack(spacing: 12) {
                            Button {
                                previewURL = file.url
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: "doc.text.fill")
                                        .font(.system(size: 15, weight: .medium))
                                        .foregroundStyle(Heirloom.emerald)
                                        .frame(width: 28, height: 28)
                                        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Heirloom.emeraldSoft))
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(file.fileName)
                                            .font(.system(size: 15, weight: .medium))
                                            .foregroundStyle(Heirloom.ink)
                                            .lineLimit(1)
                                        let parentDir = (file.relativePath as NSString).deletingLastPathComponent
                                        Text(
                                            parentDir.isEmpty || parentDir == "."
                                                ? Heirloom.formatBytes(file.size)
                                                : "\(parentDir) · \(Heirloom.formatBytes(file.size))"
                                        )
                                        .font(.system(size: 12.5))
                                        .foregroundStyle(Heirloom.subtle)
                                        .lineLimit(1)
                                    }
                                    Spacer(minLength: 4)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)

                            Button {
                                shareItem = FileItemPayload(url: file.url)
                            } label: {
                                Image(systemName: "square.and.arrow.up")
                                    .font(.system(size: 14, weight: .medium))
                                    .foregroundStyle(Heirloom.emerald)
                                    .frame(width: 34, height: 34)
                                    .background(Circle().fill(Heirloom.emeraldSoft))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Share \(file.fileName)")
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 11)
                    }
                }
                .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Heirloom.vellum))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Heirloom.stoneLine, lineWidth: 1))
            }

            Button {
                unlockModel.clearAll()
            } label: {
                Text("Clear these files from this device")
            }
            .buttonStyle(SolidCrimsonPillButtonStyle(fullWidth: true))
        }
    }

    // MARK: - Status Banner & Clipboard

    private func statusBannerView(isError: Bool, text: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                    .font(.system(size: 14.5, weight: .semibold))
                    .foregroundStyle(isError ? Heirloom.crimson : Heirloom.emerald)
                    .padding(.top, 1)
                Text(text)
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(isError ? Heirloom.crimson : Heirloom.emerald)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                Button {
                    unlockModel.statusBanner = nil
                    savedToast = nil
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle((isError ? Heirloom.crimson : Heirloom.emerald).opacity(0.7))
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
            }

            if isError {
                HStack(spacing: 12) {
                    if let helpURL = URL(string: "mailto:support@batonkeys.com") {
                        Link("Need help? support@batonkeys.com", destination: helpURL)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Heirloom.crimson.opacity(0.88))
                            .underline()
                    }
                    if let webURL = URL(string: "https://batonkeys.com/recovery") {
                        Link("Recovery guide ↗", destination: webURL)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Heirloom.emerald)
                    }
                }
                .padding(.leading, 24)
            }
        }
        .padding(13)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(isError ? Heirloom.crimsonSoft : Heirloom.emeraldSoft)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(isError ? Heirloom.crimsonLine : Heirloom.emeraldLine, lineWidth: 1)
        )
    }

    private func copySecretKeyTemporarily(_ secretKey: String) {
        UIPasteboard.general.setItems(
            [[UTType.plainText.identifier: secretKey]],
            options: [
                .localOnly: true,
                .expirationDate: Date().addingTimeInterval(120),
            ]
        )
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        copiedRecently = true
        copyResetTask?.cancel()
        copyResetTask = Task {
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            copiedRecently = false
        }
    }
}
