import SwiftUI

enum Heirloom {
    // Baton Keys Heirloom Vault palette (exact match with batonkeys.com & macOS Baton Lock)
    static let parchment = Color(red: 0.961, green: 0.953, blue: 0.925)      // #F5F3EC
    static let vellum = Color(red: 1.000, green: 0.996, blue: 0.984)         // #FFFEFB
    static let stoneLine = Color(red: 0.894, green: 0.875, blue: 0.827)      // #E4DFD3
    static let stoneSoft = Color(red: 0.937, green: 0.925, blue: 0.890)      // #EFECE3
    static let ink = Color(red: 0.090, green: 0.086, blue: 0.078)            // #171614
    static let muted = Color(red: 0.353, green: 0.345, blue: 0.318)          // #5A5851
    static let subtle = Color(red: 0.490, green: 0.478, blue: 0.443)         // #7D7A71

    static let obsidian = Color(red: 0.078, green: 0.075, blue: 0.067)       // #141311
    static let obsidianCard = Color(red: 0.114, green: 0.106, blue: 0.094)   // #1D1B18
    static let obsidianLine = Color(red: 0.200, green: 0.184, blue: 0.165)   // #332F2A

    static let emerald = Color(red: 0.106, green: 0.329, blue: 0.251)        // #1B5440
    static let emeraldPressed = Color(red: 0.078, green: 0.251, blue: 0.188) // #144030
    static let emeraldSoft = Color(red: 0.937, green: 0.969, blue: 0.949)    // #EFF7F2
    static let emeraldLine = Color(red: 0.769, green: 0.859, blue: 0.804)    // #C4DBCD
    static let emeraldGlow = Color(red: 0.557, green: 0.765, blue: 0.682)    // #8EC3AE

    static let brass = Color(red: 0.580, green: 0.459, blue: 0.224)          // #947539
    static let brassLight = Color(red: 0.788, green: 0.663, blue: 0.408)     // #C9A968
    static let brassSoft = Color(red: 0.980, green: 0.957, blue: 0.902)      // #FAF4E6
    static let brassLine = Color(red: 0.898, green: 0.827, blue: 0.659)      // #E5D3A8
    static let brassInk = Color(red: 0.471, green: 0.357, blue: 0.137)       // #785B23

    static let crimson = Color(red: 0.620, green: 0.165, blue: 0.169)        // #9E2A2B
    static let crimsonSoft = Color(red: 0.992, green: 0.949, blue: 0.949)    // #FDF2F2
    static let crimsonLine = Color(red: 0.933, green: 0.784, blue: 0.784)    // #EEC8C8

    static let maxReadableWidth: CGFloat = 640

    /// Iowan Old Style matches batonkeys.com and macOS Baton Lock; ships built-in on iOS.
    static func serif(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        let name: String
        switch weight {
        case .semibold, .bold, .heavy, .black:
            name = "IowanOldStyle-Bold"
        default:
            name = "IowanOldStyle-Roman"
        }
        return .custom(name, size: size)
    }

    static func formatBytes(_ bytes: UInt64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowedUnits = [.useBytes, .useKB, .useMB, .useGB]
        return formatter.string(fromByteCount: Int64(min(bytes, UInt64(Int64.max))))
    }
}

struct BatonMarkView: View {
    var size: CGFloat = 30

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
                .fill(Heirloom.emerald)
                .frame(width: size, height: size)
            Image(systemName: "lock.fill")
                .font(.system(size: size * 0.48, weight: .semibold))
                .foregroundStyle(Heirloom.vellum)
        }
    }
}

struct EmeraldPillButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    var fullWidth: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 15.5, weight: .semibold))
            .foregroundStyle(Color.white)
            .frame(maxWidth: fullWidth ? .infinity : nil)
            .padding(.horizontal, 18)
            .padding(.vertical, 13.5)
            .background(
                Capsule(style: .continuous)
                    .fill(
                        !isEnabled
                            ? Heirloom.emerald.opacity(0.38)
                            : (configuration.isPressed ? Heirloom.emeraldPressed : Heirloom.emerald)
                    )
            )
            .scaleEffect(configuration.isPressed ? 0.985 : 1.0)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

struct VellumPillButtonStyle: ButtonStyle {
    var fullWidth: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 14, weight: .medium))
            .foregroundStyle(Heirloom.ink)
            .frame(maxWidth: fullWidth ? .infinity : nil)
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .background(
                Capsule(style: .continuous)
                    .fill(configuration.isPressed ? Heirloom.stoneSoft : Heirloom.vellum)
            )
            .overlay(
                Capsule(style: .continuous)
                    .stroke(Heirloom.stoneLine, lineWidth: 1)
            )
    }
}

struct CrimsonPillButtonStyle: ButtonStyle {
    var fullWidth: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 14.5, weight: .semibold))
            .foregroundStyle(Heirloom.crimson)
            .frame(maxWidth: fullWidth ? .infinity : nil)
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(
                Capsule(style: .continuous)
                    .fill(configuration.isPressed ? Heirloom.crimsonLine.opacity(0.55) : Heirloom.crimsonSoft)
            )
            .overlay(
                Capsule(style: .continuous)
                    .stroke(Heirloom.crimsonLine, lineWidth: 1)
            )
    }
}

struct SolidCrimsonPillButtonStyle: ButtonStyle {
    var fullWidth: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 14.5, weight: .semibold))
            .foregroundStyle(Color.white)
            .frame(maxWidth: fullWidth ? .infinity : nil)
            .padding(.horizontal, 16)
            .padding(.vertical, 13)
            .background(
                Capsule(style: .continuous)
                    .fill(configuration.isPressed ? Heirloom.crimson.opacity(0.85) : Heirloom.crimson)
            )
    }
}

struct BadgePill: View {
    let icon: String?
    let text: String
    let tint: Color
    let bg: Color
    let border: Color

    init(icon: String? = nil, text: String, tint: Color, bg: Color, border: Color) {
        self.icon = icon
        self.text = text
        self.tint = tint
        self.bg = bg
        self.border = border
    }

    var body: some View {
        HStack(spacing: 4) {
            if let icon {
                Image(systemName: icon)
                    .font(.system(size: 10.5, weight: .semibold))
            }
            Text(text)
                .font(.system(size: 11.5, weight: .semibold))
                .tracking(0.15)
                .lineLimit(1)
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 9)
        .padding(.vertical, 4.5)
        .background(Capsule(style: .continuous).fill(bg))
        .overlay(Capsule(style: .continuous).stroke(border, lineWidth: 1))
    }
}

enum StepPillKind {
    case next
    case ready
    case waiting(String)
}

/// Compact numbered step row matching batonkeys.com & the Baton Lock journey design.
struct StepCardHeaderView: View {
    let step: String
    let label: String
    let active: Bool
    let pill: StepPillKind

    var body: some View {
        HStack(spacing: 8) {
            Text(step)
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(active ? Heirloom.vellum : Heirloom.muted)
                .padding(.horizontal, 7.5)
                .padding(.vertical, 3.5)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(active ? Heirloom.emerald : Heirloom.stoneSoft)
                )

            Text(label.uppercased())
                .font(.system(size: 11, weight: .bold))
                .tracking(1.0)
                .foregroundStyle(active ? Heirloom.brass : Heirloom.subtle)
                .lineLimit(1)

            Spacer(minLength: 6)

            switch pill {
            case .next:
                BadgePill(text: "Next step", tint: Heirloom.brassInk, bg: Heirloom.brassSoft, border: Heirloom.brassLine)
            case .ready:
                BadgePill(icon: "checkmark", text: "Ready", tint: Heirloom.emerald, bg: Heirloom.emeraldSoft, border: Heirloom.emeraldLine)
            case .waiting(let title):
                BadgePill(text: title, tint: Heirloom.muted, bg: Heirloom.stoneSoft, border: Heirloom.stoneLine)
            }
        }
    }
}
