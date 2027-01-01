import SwiftUI

enum Heirloom {
    // Baton Keys Heirloom Vault palette
    static let parchment = Color(red: 0.961, green: 0.953, blue: 0.925)      // #F5F3EC
    static let vellum = Color(red: 1.000, green: 0.996, blue: 0.984)         // #FFFEFB
    static let stoneLine = Color(red: 0.894, green: 0.875, blue: 0.827)      // #E4DFD3
    static let stoneSoft = Color(red: 0.937, green: 0.925, blue: 0.890)      // #EFECE3
    static let ink = Color(red: 0.090, green: 0.086, blue: 0.078)            // #171614
    static let muted = Color(red: 0.353, green: 0.345, blue: 0.318)          // #5A5851
    static let subtle = Color(red: 0.490, green: 0.478, blue: 0.443)         // #7D7A71

    static let emerald = Color(red: 0.106, green: 0.329, blue: 0.251)        // #1B5440
    static let emeraldHover = Color(red: 0.078, green: 0.251, blue: 0.188)   // #144030
    static let emeraldSoft = Color(red: 0.922, green: 0.953, blue: 0.933)    // #EBF3EE
    static let emeraldLine = Color(red: 0.769, green: 0.859, blue: 0.804)    // #C4DBCD

    static let brass = Color(red: 0.580, green: 0.459, blue: 0.224)          // #947539
    static let brassSolid = Color(red: 0.529, green: 0.408, blue: 0.180)     // #87682E
    static let brassHover = Color(red: 0.443, green: 0.341, blue: 0.145)     // #715725
    static let brassInk = Color(red: 0.471, green: 0.357, blue: 0.137)       // #785B23
    static let brassSoft = Color(red: 0.980, green: 0.957, blue: 0.902)      // #FAF4E6
    static let brassLine = Color(red: 0.898, green: 0.827, blue: 0.659)      // #E5D3A8

    static let crimson = Color(red: 0.620, green: 0.165, blue: 0.169)        // #9E2A2B
    static let crimsonSoft = Color(red: 0.992, green: 0.949, blue: 0.949)    // #FDF2F2
    static let crimsonLine = Color(red: 0.933, green: 0.784, blue: 0.784)    // #EEC8C8

    static func serif(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        switch weight {
        case .bold, .heavy, .black:
            return .custom("IowanOldStyle-Bold", size: size)
        default:
            return .custom("IowanOldStyle-Roman", size: size)
        }
    }

    static func formatBytes(_ bytes: UInt64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowedUnits = [.useBytes, .useKB, .useMB, .useGB]
        return formatter.string(fromByteCount: Int64(min(bytes, UInt64(Int64.max))))
    }
}

/// Crisp vector rendering of the Baton Keys stacked-cards-with-key mark.
struct BatonMarkView: View {
    var size: CGFloat = 28

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
                .fill(Heirloom.emerald)
                .frame(width: size, height: size)
            Image(systemName: "key.horizontal.fill")
                .font(.system(size: size * 0.46, weight: .semibold))
                .foregroundStyle(Heirloom.vellum)
        }
    }
}

struct EmeraldPillButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13.5, weight: .semibold))
            .foregroundStyle(Color.white)
            .padding(.horizontal, 20)
            .padding(.vertical, 10)
            .background(
                Capsule(style: .continuous)
                    .fill(
                        !isEnabled
                            ? Heirloom.emerald.opacity(0.38)
                            : (configuration.isPressed || hovered ? Heirloom.emeraldHover : Heirloom.emerald)
                    )
            )
            .shadow(color: Heirloom.emerald.opacity(isEnabled ? 0.18 : 0), radius: 6, y: 2)
            .scaleEffect(configuration.isPressed ? 0.985 : 1.0)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
            .onHover { hovered = $0 }
    }
}

struct VellumPillButtonStyle: ButtonStyle {
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(Heirloom.ink)
            .padding(.horizontal, 16)
            .padding(.vertical, 9)
            .background(
                Capsule(style: .continuous)
                    .fill(hovered || configuration.isPressed ? Heirloom.stoneSoft : Heirloom.vellum)
            )
            .overlay(
                Capsule(style: .continuous)
                    .stroke(Heirloom.stoneLine, lineWidth: 1)
            )
            .onHover { hovered = $0 }
    }
}

struct CrimsonPillButtonStyle: ButtonStyle {
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(Heirloom.crimson)
            .padding(.horizontal, 16)
            .padding(.vertical, 9)
            .background(
                Capsule(style: .continuous)
                    .fill(hovered || configuration.isPressed ? Heirloom.crimsonLine.opacity(0.5) : Heirloom.crimsonSoft)
            )
            .overlay(
                Capsule(style: .continuous)
                    .stroke(Heirloom.crimsonLine, lineWidth: 1)
            )
            .onHover { hovered = $0 }
    }
}

struct BrassPillButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(Color.white)
            .padding(.horizontal, 18)
            .padding(.vertical, 10)
            .background(
                Capsule(style: .continuous)
                    .fill(
                        !isEnabled
                            ? Heirloom.brassSolid.opacity(0.4)
                            : (configuration.isPressed || hovered ? Heirloom.brassHover : Heirloom.brassSolid)
                    )
            )
            .scaleEffect(configuration.isPressed ? 0.985 : 1.0)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
            .onHover { hovered = $0 }
    }
}

struct EmeraldSoftPillButtonStyle: ButtonStyle {
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(Heirloom.emerald)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(
                Capsule(style: .continuous)
                    .fill(hovered || configuration.isPressed ? Heirloom.emeraldLine.opacity(0.55) : Heirloom.emeraldSoft)
            )
            .overlay(
                Capsule(style: .continuous)
                    .stroke(Heirloom.emeraldLine, lineWidth: 1)
            )
            .onHover { hovered = $0 }
    }
}

struct BadgePill: View {
    let icon: String
    let text: String
    let tint: Color
    let bg: Color
    let border: Color

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: icon)
                .font(.system(size: 10, weight: .semibold))
            Text(text)
                .font(.system(size: 11, weight: .semibold))
                .tracking(0.2)
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(Capsule(style: .continuous).fill(bg))
        .overlay(Capsule(style: .continuous).stroke(border, lineWidth: 1))
    }
}

/// Clean wrapping horizontal layout for holder pills (macOS 14+).
struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var usedWidth: CGFloat = 0

        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > maxWidth {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            usedWidth = max(usedWidth, x + size.width)
            rowHeight = max(rowHeight, size.height)
            x += size.width + spacing
        }
        return CGSize(width: min(maxWidth, usedWidth), height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0

        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > bounds.minX && x + size.width > bounds.maxX {
                x = bounds.minX
                y += rowHeight + spacing
                rowHeight = 0
            }
            view.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            rowHeight = max(rowHeight, size.height)
            x += size.width + spacing
        }
    }
}
