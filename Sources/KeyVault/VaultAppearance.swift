import AppKit
import SwiftUI
import VaultCore

enum VaultPalette {
    static let sidebar = adaptive(0xF2F6FA, 0x202731)
    static let tray = adaptive(0xF9FAFC, 0x262E39)
    static let surface = adaptive(0xFFFFFF, 0x1B212A)
    static let ink = adaptive(0x192332, 0xEAF0F8)
    static let muted = adaptive(0x505E70, 0xB1BECE)
    static let line = adaptive(0xD9E0E8, 0x465466)
    static let hover = adaptive(0xECF0F5, 0x303A47)
    static let action = adaptive(0x785406, 0x88601A)
    static let actionText = adaptive(0x6D4B06, 0xFFDA8B)
    static let selected = adaptive(0xFFF1D7, 0x4B381F)
    static let selectedLine = adaptive(0xEBD3A0, 0x98795C)
    static let green = adaptive(0x246342, 0xA7E5C0)
    static let greenSoft = adaptive(0xE3F3E9, 0x233B32)
    static let red = adaptive(0xA1362E, 0xF6B1AA)
    static let redSoft = adaptive(0xFBE9E7, 0x4D2C2D)
    static let indigo = adaptive(0x4B3B83, 0xD6C8FC)
    static let indigoSoft = adaptive(0xECE6FD, 0x373153)

    private static func adaptive(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let value = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(
                srgbRed: CGFloat((value >> 16) & 255) / 255,
                green: CGFloat((value >> 8) & 255) / 255,
                blue: CGFloat(value & 255) / 255,
                alpha: 1
            )
        })
    }
}

enum BadgeTone {
    case neutral, selection, positive, negative

    var foreground: Color {
        switch self {
        case .neutral: VaultPalette.muted
        case .selection: VaultPalette.actionText
        case .positive: VaultPalette.green
        case .negative: VaultPalette.red
        }
    }

    var background: Color {
        switch self {
        case .neutral: VaultPalette.hover
        case .selection: VaultPalette.selected
        case .positive: VaultPalette.greenSoft
        case .negative: VaultPalette.redSoft
        }
    }
}

struct VaultBadge: View {
    let title: String
    var tone: BadgeTone = .neutral

    var body: some View {
        Text(title)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(tone.foreground)
            .lineLimit(1)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(tone.background, in: RoundedRectangle(cornerRadius: 5))
            .fixedSize()
    }
}

struct CredentialTile: View {
    let entry: Credential
    var size: CGFloat = 35

    private var tone: (foreground: Color, background: Color) {
        switch entry.category {
        case .daily: (VaultPalette.ink, VaultPalette.hover)
        case .api: (VaultPalette.indigo, VaultPalette.indigoSoft)
        case .agent: (VaultPalette.green, VaultPalette.greenSoft)
        }
    }

    var body: some View {
        Text(String(entry.title.prefix(1)).uppercased())
            .font(.system(size: size * 0.42, weight: .bold))
            .foregroundStyle(tone.foreground)
            .frame(width: size, height: size)
            .background(tone.background, in: RoundedRectangle(cornerRadius: size * 0.25))
            .accessibilityHidden(true)
    }
}

struct VaultSelectionStyle: ButtonStyle {
    let selected: Bool
    var showOutline = true
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 8)
        return configuration.label
            .background(selected ? VaultPalette.selected : hovered ? VaultPalette.hover : .clear, in: shape)
            .overlay {
                if selected && showOutline {
                    shape.strokeBorder(VaultPalette.selectedLine).allowsHitTesting(false)
                }
            }
            .contentShape(shape)
            .opacity(configuration.isPressed || !isEnabled ? 0.7 : 1)
            .onHover { hovered = $0 }
    }
}

struct VaultPrimaryStyle: ButtonStyle {
    var height: CGFloat = 33
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(isEnabled ? .white : VaultPalette.muted)
            .padding(.horizontal, 11)
            .frame(minHeight: height)
            .background(isEnabled ? VaultPalette.action : VaultPalette.hover, in: RoundedRectangle(cornerRadius: 8))
            .opacity(configuration.isPressed ? 0.76 : hovered && isEnabled ? 0.88 : 1)
            .onHover { hovered = $0 }
    }
}

struct VaultField<Content: View>: View {
    let label: String
    @ViewBuilder let content: Content

    var body: some View {
        HStack(spacing: 12) {
            Text(label)
                .font(.system(size: 12))
                .foregroundStyle(VaultPalette.muted)
                .frame(width: 88, alignment: .leading)
            content
                .font(.system(size: 13))
                .foregroundStyle(VaultPalette.ink)
        }
        .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
        .padding(.horizontal, 13)
        .padding(.vertical, 3)
    }
}

extension VaultField where Content == Text {
    init(label: String, value: String) {
        self.init(label: label) { Text(value) }
    }
}

struct VaultPanel<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10)
        VStack(spacing: 0) { content }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(VaultPalette.surface, in: shape)
            .clipShape(shape)
            .overlay { shape.strokeBorder(VaultPalette.line).allowsHitTesting(false) }
    }
}

struct VaultRule: View {
    var body: some View {
        Rectangle().fill(VaultPalette.line).frame(height: 1).accessibilityHidden(true)
    }
}
