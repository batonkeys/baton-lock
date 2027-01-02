import AppKit
import SwiftUI

struct AboutView: View {
    private var versionString: String {
        let short = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.9.0"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "11"
        return "Version \(short) (\(build))"
    }

    private let verifyCommand = #"codesign -d --entitlements - --xml "/Applications/Baton Lock.app""#

    var body: some View {
        ZStack {
            Heirloom.parchment.ignoresSafeArea()

            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 14) {
                    BatonMarkView(size: 46)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Baton Lock")
                            .font(Heirloom.serif(22, weight: .semibold))
                            .foregroundStyle(Heirloom.ink)
                        Text("\(versionString) · Universal (Apple Silicon & Intel)")
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundStyle(Heirloom.muted)
                    }
                    Spacer()
                }

                Text("Free, zero-network split-key vault studio for Personal Vaults and Baton Keys digital inheritance. Seal folders or private notes into post-quantum hybrid age v1.3 (.zip.age) vaults with encrypted filenames, create self-tested Shamir recovery Key PDFs, update vaults without replacing keys, and unlock vaults completely offline.")
                    .font(.system(size: 12.5))
                    .foregroundStyle(Heirloom.ink)
                    .lineSpacing(2)

                VStack(alignment: .leading, spacing: 10) {
                    specRow(
                        icon: "lock.shield.fill",
                        title: "Kernel-Enforced Offline",
                        detail: "macOS App Sandbox is enabled with zero network entitlements, zero telemetry, and no auto-updater."
                    )
                    Divider().overlay(Heirloom.stoneLine)
                    specRow(
                        icon: "doc.zipper",
                        title: "Post-Quantum Hybrid age (.zip.age)",
                        detail: "ML-KEM-768 + X25519 (X-Wing / age v1.3) + ChaCha20-Poly1305 STREAM over a standard .zip. Encrypts all filenames, updates without new keys, and also decrypts with the age CLI."
                    )
                    Divider().overlay(Heirloom.stoneLine)
                    specRow(
                        icon: "key.fill",
                        title: "Open DMS4 Shamir Keys",
                        detail: "GF(2⁸) weighted threshold shares (2 inner, or 1 inner + 2 outer) splitting the 256-bit post-quantum seed. Backward-compatible with earlier DMS3 vaults, batonkeys.com/recovery, and Baton Lock for iOS."
                    )
                    Divider().overlay(Heirloom.stoneLine)
                    specRow(
                        icon: "flame.fill",
                        title: "Ephemeral Secrets & Zero Clipboard",
                        detail: "Private keys live only in memory and are wiped immediately. Key PDFs stay off Desktop/iCloud and are zeroed & unlinked on destroy or quit."
                    )
                }
                .padding(14)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Heirloom.vellum))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Heirloom.stoneLine, lineWidth: 1))

                VStack(alignment: .leading, spacing: 5) {
                    Text("VERIFY ENTITLEMENTS YOURSELF IN TERMINAL")
                        .font(.system(size: 10, weight: .semibold))
                        .tracking(0.8)
                        .foregroundStyle(Heirloom.brass)
                    Text(verifyCommand)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(Heirloom.ink)
                        .textSelection(.enabled)
                        .padding(9)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Heirloom.vellum))
                        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(Heirloom.stoneLine, lineWidth: 1))
                }

                HStack(spacing: 16) {
                    linkButton("batonkeys.com", url: "https://batonkeys.com")
                    linkButton("Source on GitHub", url: "https://github.com/batonkeys/baton-lock")
                    linkButton("Releases & Checksums", url: "https://github.com/batonkeys/baton-lock/releases")
                    Spacer()
                    Text("PolyForm Shield License")
                        .font(.system(size: 11.5))
                        .foregroundStyle(Heirloom.subtle)
                }
                .padding(.top, 2)
            }
            .padding(24)
        }
        .frame(width: 480)
    }

    private func specRow(icon: String, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 13))
                .foregroundStyle(Heirloom.emerald)
                .frame(width: 18)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Heirloom.ink)
                Text(detail)
                    .font(.system(size: 11.5))
                    .foregroundStyle(Heirloom.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func linkButton(_ label: String, url: String) -> some View {
        Button(label) {
            if let u = URL(string: url) {
                NSWorkspace.shared.open(u)
            }
        }
        .font(.system(size: 11.5, weight: .medium))
        .foregroundStyle(Heirloom.emerald)
        .buttonStyle(.plain)
    }
}
