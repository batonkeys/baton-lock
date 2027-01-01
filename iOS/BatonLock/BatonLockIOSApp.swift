import BatonCardCore
import SwiftUI
import UIKit

@main
struct BatonLockIOSApp: App {
    @StateObject private var unlockModel = UnlockModel()
    @StateObject private var createModel = CreateVaultModel()
    @StateObject private var personalModel = PersonalVaultIOSModel()
    @StateObject private var wallet = SavedKeyWallet()
    @State private var mode: BatonLockMode = .unlock

    init() {
        // Ensure no leftover unlocked or decryptor temp files remain from any prior session.
        // Pending trustee PDF delivery sessions live in Application Support (not temp) so
        // iOS jetsam during handoff never destroys unsent trustee PDFs.
        UnlockModel.purgeAllStaleTempFolders()
    }

    var body: some Scene {
        WindowGroup {
            ContentView(
                unlockModel: unlockModel,
                createModel: createModel,
                personalModel: personalModel,
                wallet: wallet,
                mode: $mode
            )
            .preferredColorScheme(.light)
            .onAppear {
                configureMacWindowIfNeeded()
                #if DEBUG
                if applyDebugPreviewIfRequested() {
                    return
                }
                #endif
                if createModel.hasPendingDeliverySession || personalModel.hasPendingKeys {
                    mode = .create
                }
            }
            .onOpenURL { url in
                handleIncomingURL(url)
            }
        }
    }

    @MainActor
    private func configureMacWindowIfNeeded() {
        guard ProcessInfo.processInfo.isiOSAppOnMac else { return }
        for scene in UIApplication.shared.connectedScenes {
            guard let windowScene = scene as? UIWindowScene else { continue }
            windowScene.sizeRestrictions?.minimumSize = CGSize(width: 480, height: 640)
            windowScene.sizeRestrictions?.maximumSize = CGSize(width: 620, height: 960)
        }
    }

    @MainActor
    private func handleIncomingURL(_ url: URL) {
        // 1. Custom deep link from Baton Keys (batonlock://setup, update, send-keys, uploaded)
        if url.scheme?.lowercased() == "batonlock" {
            let host = url.host?.lowercased() ?? ""
            if host == "setup" || host == "update" {
                do {
                    let manifest = try BatonSetupManifest.load(fromSetupURL: url)
                    if manifest.isPersonal {
                        personalModel.loadPersonalManifest(manifest)
                    } else {
                        createModel.requestLoadManifest(manifest)
                    }
                    mode = .create
                } catch {
                    createModel.errorMessage = error.localizedDescription
                    mode = .create
                }
                return
            }
            if host == "personal-uploaded" {
                if let cb = BatonSetupManifest.parsePersonalUploadedCallback(from: url),
                   personalModel.confirmHostedUpload(setId: cb.setId, handoffId: cb.handoffId) {
                    mode = .create
                }
                return
            }
            if host == "send-keys" || host == "uploaded" {
                let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
                let setId = comps?.queryItems?.first(where: { $0.name == "setId" || $0.name == "set" })?.value
                let handoffId = comps?.queryItems?.first(where: { $0.name == "handoffId" })?.value
                if let setId, createModel.enterSendKeysIfMatching(setId: setId, handoffId: handoffId) {
                    mode = .create
                }
                return
            }
            if host == "unlock" {
                mode = .unlock
                let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
                let setId = comps?.queryItems?.first(where: { $0.name == "setId" || $0.name == "set" })?.value
                let handoffId = comps?.queryItems?.first(where: { $0.name == "handoffId" })?.value
                if let setId, let handoffId {
                    unlockModel.loadHandoffArchive(setId: setId, handoffId: handoffId)
                }
                return
            }
            return
        }

        // 2. Local files opened via Files / AirDrop / Share Sheet (strictly offline file URLs only)
        guard url.isFileURL else { return }

        let ext = url.pathExtension.lowercased()
        if ext == "batonsetup" {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do {
                let loaded = try BatonSetupManifest.load(from: url)
                if loaded.isPersonal {
                    personalModel.loadPersonalManifest(loaded)
                } else {
                    createModel.requestLoadManifest(loaded)
                }
            } catch {
                createModel.errorMessage = error.localizedDescription
            }
            mode = .create
        } else if ext == "age" {
            mode = .unlock
            unlockModel.selectArchive(at: url)
        } else {
            mode = .unlock
            unlockModel.importKeyFile(at: url)
        }
    }
}

#if DEBUG
extension BatonLockIOSApp {
    @MainActor
    func applyDebugPreviewIfRequested() -> Bool {
        let args = ProcessInfo.processInfo.arguments
        guard let idx = args.firstIndex(of: "-BatonLockPreviewState"), idx + 1 < args.count else {
            return false
        }
        let scenario = args[idx + 1]

        let sampleHolders = [
            KeyHolder(id: 1, name: "Claire Vance", circle: .family),
            KeyHolder(id: 2, name: "David Vance", circle: .family),
            KeyHolder(id: 3, name: "Priya Nair", circle: .friend),
            KeyHolder(id: 4, name: "Marcus Chen", circle: .friend),
        ]
        let createManifest = BatonSetupManifest(
            version: 2,
            mode: .create,
            setId: "GWJ3F6NA",
            createdDate: "2026-12-30",
            ownerName: "Elena Vance",
            backupContactName: nil,
            publicKey: nil,
            holders: sampleHolders,
            latestAppVersion: "0.9.0"
        )
        let updateManifest = BatonSetupManifest(
            version: 2,
            mode: .update,
            setId: "GWJ3F6NA",
            createdDate: "2026-12-30",
            ownerName: "Elena Vance",
            backupContactName: nil,
            publicKey: "age1qpreviewpublickey0000000000000000000000000000000000000000",
            holders: sampleHolders,
            latestAppVersion: "0.9.0"
        )

        switch scenario {
        case "unlock_empty":
            mode = .unlock
        case "unlock_collecting":
            mode = .unlock
            unlockModel.setId = "GWJ3F6NA"
            unlockModel.sharesHave = 2
            unlockModel.sharesNeeded = 4
            unlockModel.scannedKeys = [
                ScannedKeyItem(payload: "DMS3/PREVIEW1", setId: "GWJ3F6NA", threshold: 4, shareCount: 2, shareIndices: [1, 2], sourceLabel: "Camera QR"),
            ]
        case "unlock_ready":
            mode = .unlock
            unlockModel.setId = "GWJ3F6NA"
            unlockModel.sharesHave = 4
            unlockModel.sharesNeeded = 4
            unlockModel.scannedKeys = [
                ScannedKeyItem(payload: "DMS3/PREVIEW1", setId: "GWJ3F6NA", threshold: 4, shareCount: 2, shareIndices: [1, 2], sourceLabel: "Camera QR"),
                ScannedKeyItem(payload: "DMS3/PREVIEW2", setId: "GWJ3F6NA", threshold: 4, shareCount: 2, shareIndices: [3, 4], sourceLabel: "PDF Key"),
            ]
            unlockModel.recoveredSecretBytes = Array(repeating: 1, count: 32)
            unlockModel.recoveredSecretKey = "AGE-SECRET-KEY-1PREVIEWKEY000000000000000000000000000000000000"
        case "unlock_files":
            mode = .unlock
            unlockModel.setId = "GWJ3F6NA"
            unlockModel.sharesHave = 4
            unlockModel.sharesNeeded = 4
            unlockModel.recoveredSecretKey = "AGE-SECRET-KEY-1PREVIEWKEY000000000000000000000000000000000000"
            let isolatedPreviewDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("baton-preview-\(UUID().uuidString)", isDirectory: true)
                .appendingPathComponent("files", isDirectory: true)
            try? FileManager.default.createDirectory(at: isolatedPreviewDir, withIntermediateDirectories: true)
            unlockModel.unlockedDirectory = isolatedPreviewDir
            unlockModel.unlockedFiles = [
                UnlockedFileItem(url: isolatedPreviewDir.appendingPathComponent("Start Here — Instructions.pdf"), relativePath: "Start Here — Instructions.pdf", size: 248_000),
                UnlockedFileItem(url: isolatedPreviewDir.appendingPathComponent("Password Manager Export.1pux"), relativePath: "Accounts/Password Manager Export.1pux", size: 1_420_000),
                UnlockedFileItem(url: isolatedPreviewDir.appendingPathComponent("Family Will & Attorney.pdf"), relativePath: "Legal/Family Will & Attorney.pdf", size: 615_000),
            ]
        case "create_need_setup":
            mode = .create
            createModel.stage = .needSetup
        case "create_ready":
            mode = .create
            createModel.manifest = createManifest
            createModel.stage = .readyToSeal
            createModel.selectedSourceURLs = [FileManager.default.temporaryDirectory.appendingPathComponent("Family Vault")]
            createModel.sourceLabel = "Family Vault"
            createModel.sourceFileCount = 14
            createModel.sourceTotalBytes = 18_420_000
        case "create_update":
            mode = .create
            createModel.manifest = updateManifest
            createModel.stage = .readyToSeal
            createModel.selectedSourceURLs = [FileManager.default.temporaryDirectory.appendingPathComponent("Family Vault")]
            createModel.sourceLabel = "Family Vault"
            createModel.sourceFileCount = 16
            createModel.sourceTotalBytes = 21_100_000
        case "create_handoff":
            mode = .create
            createModel.manifest = createManifest
            createModel.stage = .handoffUpload
            createModel.encryptedArchiveName = "2026-12-30-batonkeys-vault-GWJ3F6NA.zip.age"
            createModel.encryptedArchiveSize = 18_432_512
            createModel.stagedToAppGroup = true
            createModel.cards = sampleHolders.map { GeneratedTrusteeCard(id: $0.id, holder: $0, pdfFileName: "card-\($0.id).pdf", displayFileName: "2026-12-30-batonkeys-\($0.name).pdf") }
        case "create_send_keys":
            mode = .create
            createModel.manifest = createManifest
            createModel.stage = .sendKeys
            createModel.cards = [
                GeneratedTrusteeCard(id: 1, holder: sampleHolders[0], pdfFileName: "card-1.pdf", displayFileName: "2026-12-30-batonkeys-claire.pdf", sentChecked: true, cleared: true),
                GeneratedTrusteeCard(id: 2, holder: sampleHolders[1], pdfFileName: "card-2.pdf", displayFileName: "2026-12-30-batonkeys-david.pdf", sentChecked: false, cleared: false),
                GeneratedTrusteeCard(id: 3, holder: sampleHolders[2], pdfFileName: "card-3.pdf", displayFileName: "2026-12-30-batonkeys-priya.pdf", sentChecked: false, cleared: false),
                GeneratedTrusteeCard(id: 4, holder: sampleHolders[3], pdfFileName: "card-4.pdf", displayFileName: "2026-12-30-batonkeys-marcus.pdf", sentChecked: false, cleared: false),
            ]
            createModel.activeCardIndex = 1
        case "create_done":
            mode = .create
            createModel.manifest = createManifest
            createModel.stage = .allDone
        default:
            return false
        }
        return true
    }
}
#endif
