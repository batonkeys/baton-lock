import AppKit
import SwiftUI

struct AboutView: View {
    private var versionString: String {
        let short = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.9.2"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "20"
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
                        Text("\(versionString) · Apple silicon and Intel")
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundStyle(Heirloom.muted)
                    }
                    Spacer()
                }

                Text("Baton Lock locks your files in a vault, makes the keys that open it, and opens it again when it’s needed. It’s free, and it never connects to the internet. Use it for your own Personal Vaults, or with Baton Keys to pass things on to the people you trust.")
                    .font(.system(size: 12.5))
                    .foregroundStyle(Heirloom.ink)
                    .lineSpacing(2)

                Text("TECHNICAL DETAILS")
                    .font(.system(size: 10, weight: .semibold))
                    .tracking(0.8)
                    .foregroundStyle(Heirloom.brass)
                    .padding(.bottom, -8)

                VStack(alignment: .leading, spacing: 10) {
                    specRow(
                        icon: "lock.shield.fill",
                        title: "Always offline",
                        detail: "Runs in the macOS App Sandbox without any network entitlement, so macOS blocks it from going online. It has no tracking and doesn’t update itself."
                    )
                    Divider().overlay(Heirloom.stoneLine)
                    specRow(
                        icon: "doc.zipper",
                        title: "An open vault format (.zip.age)",
                        detail: "A normal .zip, encrypted with post-quantum age v1.3 (ML-KEM-768 + X25519, ChaCha20-Poly1305). File names are hidden too. The age command-line tool can also open it."
                    )
                    Divider().overlay(Heirloom.stoneLine)
                    specRow(
                        icon: "key.fill",
                        title: "Keys that only work together (DMS4)",
                        detail: "The vault’s 256-bit key is split with Shamir’s secret sharing over GF(2⁸). Too few keys reveal nothing. Keys also work at batonkeys.com/recovery, and older DMS3 keys still work here."
                    )
                    Divider().overlay(Heirloom.stoneLine)
                    specRow(
                        icon: "flame.fill",
                        title: "Nothing secret left behind",
                        detail: "Decryption keys stay in memory, and Baton Lock never copies them by itself. Key PDFs stay in the app’s own folder until you clear them. Then they’re overwritten and deleted. Copies you saved elsewhere stay there."
                    )
                }
                .padding(14)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Heirloom.vellum))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Heirloom.stoneLine, lineWidth: 1))

                VStack(alignment: .leading, spacing: 5) {
                    Text("CHECK IT YOURSELF IN TERMINAL")
                        .font(.system(size: 10, weight: .semibold))
                        .tracking(0.8)
                        .foregroundStyle(Heirloom.brass)
                    Text(verifyCommand)
                        .fixedSize(horizontal: false, vertical: true)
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
                    linkButton("Releases", url: "https://github.com/batonkeys/baton-lock/releases")
                    Spacer()
                    Text("License: PolyForm Shield")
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
