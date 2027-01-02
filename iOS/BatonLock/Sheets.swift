import BatonCardCore
import QuickLook
import SwiftUI
import UIKit

// MARK: - Manual Recovery Key Sheet

struct ManualCodeEntrySheet: View {
    @ObservedObject var model: UnlockModel
    var directKeyMode: Bool = false
    @Environment(\.dismiss) private var dismiss

    @State private var codeText: String = ""
    @State private var validationMessage: String?
    @FocusState private var focused: Bool

    private var liveDecoded: DecodedCard? {
        let trimmed = codeText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, UnlockModel.extractDirectSecretKey(from: trimmed) == nil else { return nil }
        return try? BatonCardPayload.decodeCard(trimmed)
    }

    private var liveSecretKeyValid: Bool {
        guard let candidate = UnlockModel.extractDirectSecretKey(from: codeText) else { return false }
        return AgeCrypto.isValidSecretKey(candidate)
    }

    private var isValidInput: Bool {
        liveDecoded != nil || liveSecretKeyValid
    }

    var body: some View {
        NavigationStack {
            ZStack {
                Heirloom.parchment.ignoresSafeArea()

                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        Text(
                            directKeyMode
                                ? "Paste the decryption key you copied on another device. It starts with AGE-SECRET-KEY."
                                : "Type or paste the text printed on a key. It starts with DMS4 or DMS3. Spaces and line breaks don’t matter."
                        )
                        .font(.system(size: 14.5))
                        .foregroundStyle(Heirloom.muted)
                        .fixedSize(horizontal: false, vertical: true)

                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text(directKeyMode ? "DECRYPTION KEY" : "KEY")
                                    .font(.system(size: 11, weight: .semibold))
                                    .tracking(0.8)
                                    .foregroundStyle(Heirloom.subtle)
                                Spacer()
                                Button {
                                    if let pasted = UIPasteboard.general.string {
                                        codeText = pasted
                                        validationMessage = nil
                                    }
                                } label: {
                                    Label("Paste", systemImage: "doc.on.clipboard")
                                        .font(.system(size: 12.5, weight: .semibold))
                                        .foregroundStyle(Heirloom.emerald)
                                }
                                .buttonStyle(.plain)
                            }

                            ZStack(alignment: .topLeading) {
                                if codeText.isEmpty {
                                    Text(directKeyMode ? "AGE-SECRET-KEY-PQ-1…" : "DMS4/… or AGE-SECRET-KEY-PQ-1…")
                                        .font(.system(size: 14, weight: .medium, design: .monospaced))
                                        .foregroundStyle(Heirloom.subtle.opacity(0.75))
                                        .padding(.horizontal, 17)
                                        .padding(.vertical, 20)
                                        .allowsHitTesting(false)
                                }
                                TextEditor(text: $codeText)
                                    .font(.system(size: 14, weight: .medium, design: .monospaced))
                                    .textInputAutocapitalization(.characters)
                                    .autocorrectionDisabled()
                                    .scrollContentBackground(.hidden)
                                    .frame(minHeight: 132)
                                    .padding(12)
                                    .focused($focused)
                            }
                            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Heirloom.vellum))
                            .overlay(
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .stroke(isValidInput ? Heirloom.emerald : Heirloom.stoneLine, lineWidth: 1.5)
                            )
                        }

                        if liveSecretKeyValid {
                            HStack(spacing: 8) {
                                Image(systemName: "checkmark.seal.fill")
                                    .foregroundStyle(Heirloom.emerald)
                                Text("This decryption key is complete.")
                                    .font(.system(size: 13.5, weight: .medium))
                                    .foregroundStyle(Heirloom.emerald)
                            }
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Heirloom.emeraldSoft))
                        } else if let decoded = liveDecoded {
                            HStack(spacing: 8) {
                                Image(systemName: "checkmark.seal.fill")
                                    .foregroundStyle(Heirloom.emerald)
                                Text("This key is complete. It belongs to Set \(decoded.setId).")
                                    .font(.system(size: 13.5, weight: .medium))
                                    .foregroundStyle(Heirloom.emerald)
                            }
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Heirloom.emeraldSoft))
                        } else if let validationMessage {
                            HStack(spacing: 8) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .foregroundStyle(Heirloom.crimson)
                                Text(validationMessage)
                                    .font(.system(size: 13.5))
                                    .foregroundStyle(Heirloom.crimson)
                            }
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Heirloom.crimsonSoft))
                        }

                        Button {
                            let outcome: KeyIngestionOutcome = (directKeyMode || UnlockModel.extractDirectSecretKey(from: codeText) != nil)
                                ? model.ingestSecretKey(codeText)
                                : model.ingestPayload(codeText, sourceLabel: "Entered code")
                            switch outcome {
                            case .added:
                                dismiss()
                            case .duplicate:
                                validationMessage = "You already added this key."
                            case .error(let msg):
                                validationMessage = msg
                            }
                        } label: {
                            Label(
                                (directKeyMode || liveSecretKeyValid) ? "Use Decryption Key" : "Add Key",
                                systemImage: (directKeyMode || liveSecretKeyValid) ? "key.fill" : "plus.circle.fill"
                            )
                        }
                        .buttonStyle(EmeraldPillButtonStyle(fullWidth: true))
                        .disabled(codeText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                    .padding(20)
                }
            }
            .navigationTitle(directKeyMode ? "Paste Decryption Key" : "Type a Key")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
            .onAppear { focused = true }
        }
    }
}

// MARK: - Saved Trustee Keys Sheet (Face ID–Protected Keychain Pocket)

struct SavedKeysSheet: View {
    @ObservedObject var wallet: SavedKeyWallet
    @ObservedObject var unlockModel: UnlockModel
    @Environment(\.dismiss) private var dismiss

    @State private var errorText: String?

    var body: some View {
        NavigationStack {
            ZStack {
                Heirloom.parchment.ignoresSafeArea()
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        Text("Keys saved here are protected by Face ID or your passcode and stay on this device. Keep the PDF or the paper key too, in case you lose this device.")
                            .font(.system(size: 14))
                            .foregroundStyle(Heirloom.muted)

                        if let errorText = errorText ?? wallet.loadError {
                            Text(errorText)
                                .font(.system(size: 13.5, weight: .medium))
                                .foregroundStyle(Heirloom.crimson)
                                .padding(12)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Heirloom.crimsonSoft))
                        }

                        if wallet.records.isEmpty {
                            VStack(spacing: 8) {
                                Image(systemName: "key.fill")
                                    .font(.system(size: 26))
                                    .foregroundStyle(Heirloom.subtle)
                                Text("No saved keys yet")
                                    .font(Heirloom.serif(19, weight: .medium))
                                    .foregroundStyle(Heirloom.ink)
                                Text("Add a key on the main screen, then tap “Save this key on this device”.")
                                    .font(.system(size: 13.5))
                                    .foregroundStyle(Heirloom.muted)
                                    .multilineTextAlignment(.center)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(24)
                            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Heirloom.vellum))
                            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Heirloom.stoneLine, lineWidth: 1))
                        } else {
                            VStack(spacing: 10) {
                                ForEach(wallet.records) { rec in
                                    HStack(spacing: 12) {
                                        VStack(alignment: .leading, spacing: 3) {
                                            Text(rec.label)
                                                .font(.system(size: 15, weight: .semibold))
                                                .foregroundStyle(Heirloom.ink)
                                            Text("\(rec.circleDescription) · Set \(rec.setId)")
                                                .font(.system(size: 12.5))
                                                .foregroundStyle(Heirloom.muted)
                                        }
                                        Spacer()
                                        Button("Use") {
                                            Task {
                                                do {
                                                    let payload = try await wallet.authenticateAndLoad(record: rec)
                                                    unlockModel.ingestPayload(payload, sourceLabel: rec.label)
                                                    dismiss()
                                                } catch {
                                                    errorText = error.localizedDescription
                                                }
                                            }
                                        }
                                        .font(.system(size: 13.5, weight: .semibold))
                                        .foregroundStyle(Color.white)
                                        .padding(.horizontal, 14)
                                        .padding(.vertical, 7)
                                        .background(Capsule().fill(Heirloom.emerald))

                                        Button {
                                            do {
                                                try wallet.deleteRecord(rec)
                                            } catch {
                                                errorText = error.localizedDescription
                                            }
                                        } label: {
                                            Image(systemName: "trash")
                                                .font(.system(size: 14))
                                                .foregroundStyle(Heirloom.crimson)
                                                .frame(width: 32, height: 32)
                                        }
                                        .buttonStyle(.plain)
                                        .accessibilityLabel("Delete \(rec.label)")
                                    }
                                    .padding(14)
                                    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Heirloom.vellum))
                                    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Heirloom.stoneLine, lineWidth: 1))
                                }
                            }
                        }
                    }
                    .padding(20)
                }
            }
            .navigationTitle("Saved Keys")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}

// MARK: - Save Key Prompt Sheet

struct SaveKeyLabelSheet: View {
    let payload: String
    let setId: String
    @ObservedObject var wallet: SavedKeyWallet
    var onSaved: () -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var label: String = ""
    @State private var errorText: String?
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            ZStack {
                Heirloom.parchment.ignoresSafeArea()
                VStack(alignment: .leading, spacing: 16) {
                    Text("Give this key a name you’ll recognize, such as “Key from Elena”. It’s saved on this device, protected by Face ID, Touch ID or your passcode. Keep the PDF or the paper key too.")
                        .font(.system(size: 14))
                        .foregroundStyle(Heirloom.muted)

                    TextField("Key from…", text: $label)
                        .font(.system(size: 16))
                        .padding(13)
                        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Heirloom.vellum))
                        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Heirloom.stoneLine, lineWidth: 1))
                        .focused($focused)

                    if let errorText {
                        Text(errorText)
                            .font(.system(size: 13))
                            .foregroundStyle(Heirloom.crimson)
                    }

                    Button("Save key on this device") {
                        do {
                            _ = try wallet.saveKey(payload: payload, label: label)
                            onSaved()
                            dismiss()
                        } catch {
                            errorText = error.localizedDescription
                        }
                    }
                    .buttonStyle(EmeraldPillButtonStyle(fullWidth: true))

                    Spacer()
                }
                .padding(20)
            }
            .navigationTitle("Save Key for Later")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
            .onAppear {
                if label.isEmpty { label = "Key · Set \(setId)" }
                focused = true
            }
        }
    }
}

// MARK: - Zero-Network Trust Sheet

struct TrustSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ZStack {
                Heirloom.parchment.ignoresSafeArea()
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        HStack(spacing: 12) {
                            BatonMarkView(size: 40)
                            VStack(alignment: .leading, spacing: 3) {
                                Text("Always offline")
                                    .font(Heirloom.serif(22, weight: .medium))
                                    .foregroundStyle(Heirloom.ink)
                                Text("Your keys and files stay here unless you share them")
                                    .font(.system(size: 13.5))
                                    .foregroundStyle(Heirloom.emerald)
                            }
                        }

                        trustRow(
                            icon: "lock.shield.fill",
                            title: "It doesn’t use the internet",
                            body: "Baton Lock has no code for going online and doesn’t track you. You can turn on Airplane Mode and everything still works."
                        )
                        trustRow(
                            icon: "arrow.left.arrow.right",
                            title: "Baton Keys only gets the locked vault",
                            body: "If you use the Baton Keys app, Baton Lock passes it the locked vault to upload. It never passes on keys or unlocked files."
                        )
                        trustRow(
                            icon: "doc.on.clipboard",
                            title: "The clipboard is cleared",
                            body: "Baton Lock copies the decryption key only when you tap Copy. It can only be pasted on this device, and it’s cleared after 2 minutes. Never send that key in a message."
                        )
                        trustRow(
                            icon: "trash.slash.fill",
                            title: "Temporary files are deleted",
                            body: "Unlocked files stay in Baton Lock until you clear them or restart the app. Then they’re overwritten and deleted. Keys you haven’t sent stay until you clear them. Neither goes into your iCloud Backup."
                        )
                    }
                    .padding(20)
                }
            }
            .navigationTitle("How it stays private")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    private func trustRow(icon: String, title: String, body: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: icon)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Heirloom.emerald)
                .frame(width: 34, height: 34)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Heirloom.emeraldSoft))

            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Heirloom.ink)
                Text(body)
                    .font(.system(size: 13.5))
                    .foregroundStyle(Heirloom.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Heirloom.vellum))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Heirloom.stoneLine, lineWidth: 1))
    }
}

// MARK: - About Sheet

struct AboutSheet: View {
    @Environment(\.dismiss) private var dismiss

    private var versionString: String {
        let v = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.9.0"
        let b = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "5"
        return "Version \(v) (\(b))"
    }

    var body: some View {
        NavigationStack {
            ZStack {
                Heirloom.parchment.ignoresSafeArea()
                ScrollView {
                    VStack(spacing: 18) {
                        BatonMarkView(size: 64)
                            .padding(.top, 10)

                        VStack(spacing: 4) {
                            Text("Baton Lock")
                                .font(Heirloom.serif(28, weight: .medium))
                                .foregroundStyle(Heirloom.ink)
                            Text(versionString)
                                .font(.system(size: 13.5, weight: .medium))
                                .foregroundStyle(Heirloom.muted)
                        }

                        Text("Lock files in a vault, make the keys, and open the vault again. Free, and always offline.")
                            .font(.system(size: 15))
                            .foregroundStyle(Heirloom.muted)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 12)

                        VStack(spacing: 0) {
                            specRow("Key format", "DMS4 · GF(2⁸) Shamir + Crockford Base32 (DMS3 compatible)")
                            Divider().overlay(Heirloom.stoneLine)
                            specRow("Vault encryption", "age v1.3 · ML-KEM-768 + X25519 + ChaCha20-Poly1305")
                            Divider().overlay(Heirloom.stoneLine)
                            specRow("Network access", "None")
                            Divider().overlay(Heirloom.stoneLine)
                            specRow("License", "PolyForm Shield · Lakpa, SLU")
                        }
                        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Heirloom.vellum))
                        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Heirloom.stoneLine, lineWidth: 1))

                        VStack(spacing: 10) {
                            if let repoURL = URL(string: "https://github.com/batonkeys/baton-lock") {
                                Link(destination: repoURL) {
                                    HStack {
                                        Label("See the source code on GitHub", systemImage: "chevron.left.forwardslash.chevron.right")
                                        Spacer()
                                        Image(systemName: "arrow.up.right")
                                            .font(.system(size: 12, weight: .semibold))
                                    }
                                    .font(.system(size: 14.5, weight: .medium))
                                    .foregroundStyle(Heirloom.emerald)
                                    .padding(14)
                                    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Heirloom.vellum))
                                    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Heirloom.stoneLine, lineWidth: 1))
                                }
                            }

                            if let siteURL = URL(string: "https://batonkeys.com/recovery") {
                                Link(destination: siteURL) {
                                    HStack {
                                        Label("batonkeys.com/recovery", systemImage: "globe")
                                        Spacer()
                                        Image(systemName: "arrow.up.right")
                                            .font(.system(size: 12, weight: .semibold))
                                    }
                                    .font(.system(size: 14.5, weight: .medium))
                                    .foregroundStyle(Heirloom.ink)
                                    .padding(14)
                                    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Heirloom.vellum))
                                    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Heirloom.stoneLine, lineWidth: 1))
                                }
                            }
                        }
                    }
                    .padding(20)
                }
            }
            .navigationTitle("About Baton Lock")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    private func specRow(_ key: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(key)
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(Heirloom.muted)
            Spacer(minLength: 12)
            Text(value)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Heirloom.ink)
                .multilineTextAlignment(.trailing)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
    }
}

// MARK: - QuickLook, Share, Print & Native Files Folder Exporter

struct QuickLookPreviewSheet: UIViewControllerRepresentable {
    let url: URL

    func makeCoordinator() -> Coordinator { Coordinator(url: url) }

    func makeUIViewController(context: Context) -> UINavigationController {
        let ql = QLPreviewController()
        ql.dataSource = context.coordinator
        return UINavigationController(rootViewController: ql)
    }

    func updateUIViewController(_ uiViewController: UINavigationController, context: Context) {}

    final class Coordinator: NSObject, QLPreviewControllerDataSource {
        let url: URL
        init(url: URL) { self.url = url }

        func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }
        func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> any QLPreviewItem {
            url as NSURL
        }
    }
}

struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    var onComplete: ((Bool) -> Void)? = nil

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let vc = UIActivityViewController(activityItems: items, applicationActivities: nil)
        vc.completionWithItemsHandler = { _, completed, _, _ in
            onComplete?(completed)
        }
        return vc
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

/// Native iOS Files "Save to..." sheet (copies an entire unlocked folder OR a
/// single `.zip` / `.zip.age` file straight to iCloud Drive or On My iPhone
/// with zero iCloud entitlements required).
struct DocumentExportSheet: UIViewControllerRepresentable {
    let url: URL
    var onComplete: ((Bool) -> Void)? = nil

    func makeCoordinator() -> Coordinator { Coordinator(onComplete: onComplete) }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forExporting: [url], asCopy: true)
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onComplete: ((Bool) -> Void)?
        init(onComplete: ((Bool) -> Void)?) { self.onComplete = onComplete }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            onComplete?(!urls.isEmpty)
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            onComplete?(false)
        }
    }
}

enum PrintPDFHelper {
    @MainActor
    static func printPDF(at url: URL, jobName: String) {
        guard UIPrintInteractionController.canPrint(url) else { return }
        let controller = UIPrintInteractionController.shared
        let info = UIPrintInfo(dictionary: nil)
        info.jobName = jobName
        info.outputType = .general
        controller.printInfo = info
        controller.printingItem = url
        controller.present(animated: true)
    }
}
