import SwiftUI
import AppKit

/// Visual appearance preference synced with AppSettings and NSApp.appearance.
public enum AppThemeMode: String, CaseIterable, Identifiable {
    case light = "light"
    case dark = "dark"
    case system = "system"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .light: return "浅色"
        case .dark: return "深色"
        case .system: return "跟随系统"
        }
    }
}

/// Oink × macOS Soft Light & macOS Graphite Dark color tokens matching `LightTheme.xaml` & `DarkTheme.xaml`.
public struct AppPalette {
    public let isDark: Bool

    // Typography & Hairlines
    public let ink: Color
    public let muted: Color
    public let line: Color
    public let rim: Color
    public let cardBorder: Color
    public let focus: Color

    // Surfaces & Elevation
    public let windowSurface: Color
    public let rail: Color
    public let card: Color
    public let surfaceElevated: Color
    public let surfaceSubtle: Color

    // Interactive Controls
    public let quiet: Color
    public let hover: Color
    public let pressed: Color
    public let primary: Color
    public let primaryInk: Color
    public let deviceSelected: Color
    public let inputBg: Color
    public let fieldBorder: Color

    // Accent & Gradients
    public let accent: Color
    public let accentSoft: Color
    public let accentBorder: Color
    public let accentGradientTop: Color
    public let accentGradientBottom: Color

    // Navigation & Segments
    public let navActivePill: Color
    public let navActivePillBorder: Color
    public let segmentThumb: Color
    public let segmentThumbBorder: Color

    // Semantics
    public let ready: Color
    public let readySoft: Color
    public let warning: Color
    public let warningSoft: Color
    public let danger: Color
    public let dangerSoft: Color
    public let dangerInk: Color
    public let purple: Color
    public let purpleSoft: Color

    public static let light = AppPalette(
        isDark: false,
        ink: Color(hex: 0x1D1D1F),
        muted: Color(hex: 0x6E6E73),
        line: Color.black.opacity(0.08),
        rim: Color.black.opacity(0.11),
        cardBorder: Color.black.opacity(0.08),
        focus: Color(hex: 0x007AFF),
        windowSurface: Color(hex: 0xF5F5F7),
        rail: Color(hex: 0xEBECEF),
        card: Color(hex: 0xFFFFFF),
        surfaceElevated: Color(hex: 0xF8F8FA),
        surfaceSubtle: Color(hex: 0xEFEFF2),
        quiet: Color(hex: 0xF2F2F5),
        hover: Color(hex: 0xE8E8ED),
        pressed: Color(hex: 0xDDDDE3),
        primary: Color(hex: 0x007AFF),
        primaryInk: Color.white,
        deviceSelected: Color(hex: 0x007AFF).opacity(0.08),
        inputBg: Color.white,
        fieldBorder: Color.black.opacity(0.12),
        accent: Color(hex: 0x007AFF),
        accentSoft: Color(hex: 0x007AFF).opacity(0.08),
        accentBorder: Color(hex: 0x007AFF).opacity(0.25),
        accentGradientTop: Color(hex: 0x1A8CFF),
        accentGradientBottom: Color(hex: 0x007AFF),
        navActivePill: Color.white,
        navActivePillBorder: Color.black.opacity(0.08),
        segmentThumb: Color.white,
        segmentThumbBorder: Color.black.opacity(0.07),
        ready: Color(hex: 0x248A3D),
        readySoft: Color(hex: 0x34C759).opacity(0.09),
        warning: Color(hex: 0xB85D00),
        warningSoft: Color(hex: 0xFF9F0A).opacity(0.10),
        danger: Color(hex: 0xFF3B30),
        dangerSoft: Color(hex: 0xFF3B30).opacity(0.10),
        dangerInk: Color.white,
        purple: Color(hex: 0x5856D6),
        purpleSoft: Color(hex: 0x5856D6).opacity(0.08)
    )

    public static let dark = AppPalette(
        isDark: true,
        ink: Color(hex: 0xF5F5F7),
        muted: Color(hex: 0x98989D),
        line: Color.white.opacity(0.08),
        rim: Color.white.opacity(0.12),
        cardBorder: Color.white.opacity(0.08),
        focus: Color(hex: 0x0A84FF),
        windowSurface: Color(hex: 0x1C1C1E),
        rail: Color(hex: 0x161618),
        card: Color(hex: 0x242426),
        surfaceElevated: Color(hex: 0x2C2C2E),
        surfaceSubtle: Color(hex: 0x323235),
        quiet: Color(hex: 0x2C2C2E),
        hover: Color(hex: 0x353538),
        pressed: Color(hex: 0x3E3E42),
        primary: Color(hex: 0x0A84FF),
        primaryInk: Color.white,
        deviceSelected: Color(hex: 0x0A84FF).opacity(0.13),
        inputBg: Color(hex: 0x1A1A1C),
        fieldBorder: Color.white.opacity(0.12),
        accent: Color(hex: 0x0A84FF),
        accentSoft: Color(hex: 0x0A84FF).opacity(0.12),
        accentBorder: Color(hex: 0x0A84FF).opacity(0.33),
        accentGradientTop: Color(hex: 0x1F8FFF),
        accentGradientBottom: Color(hex: 0x0A84FF),
        navActivePill: Color(hex: 0x2C2C2E),
        navActivePillBorder: Color.white.opacity(0.10),
        segmentThumb: Color(hex: 0x3A3A3D),
        segmentThumbBorder: Color.white.opacity(0.10),
        ready: Color(hex: 0x30D158),
        readySoft: Color(hex: 0x30D158).opacity(0.11),
        warning: Color(hex: 0xFF9F0A),
        warningSoft: Color(hex: 0xFF9F0A).opacity(0.11),
        danger: Color(hex: 0xFF453A),
        dangerSoft: Color(hex: 0xFF453A).opacity(0.12),
        dangerInk: Color.white,
        purple: Color(hex: 0x7D7AFF),
        purpleSoft: Color(hex: 0x7D7AFF).opacity(0.11)
    )

    public static func forScheme(_ colorScheme: ColorScheme) -> AppPalette {
        colorScheme == .dark ? .dark : .light
    }
}

public extension Color {
    init(hex: UInt32, alpha: Double = 1.0) {
        let r = Double((hex >> 16) & 0xFF) / 255.0
        let g = Double((hex >> 8) & 0xFF) / 255.0
        let b = Double(hex & 0xFF) / 255.0
        self.init(.sRGB, red: r, green: g, blue: b, opacity: alpha)
    }
}

// MARK: - Environment Key

private struct AppPaletteKey: EnvironmentKey {
    static let defaultValue: AppPalette = .light
}

public extension EnvironmentValues {
    var palette: AppPalette {
        get { self[AppPaletteKey.self] }
        set { self[AppPaletteKey.self] = newValue }
    }
}

// MARK: - Appearance Sync Helper

@MainActor
public enum ThemeAppearanceApplier {
    public static func apply(_ mode: AppThemeMode) {
        switch mode {
        case .light:
            NSApp.appearance = NSAppearance(named: .aqua)
        case .dark:
            NSApp.appearance = NSAppearance(named: .darkAqua)
        case .system:
            NSApp.appearance = nil
        }
    }
}

// MARK: - Card & Field Modifiers

public struct RDCardModifier: ViewModifier {
    @Environment(\.palette) private var palette
    var padding: CGFloat = 16
    var cornerRadius: CGFloat = 14

    public func body(content: Content) -> some View {
        content
            .padding(padding)
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(palette.card)
                    .shadow(color: palette.isDark ? Color.black.opacity(0.22) : Color.black.opacity(0.04), radius: 8, x: 0, y: 2)
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(palette.cardBorder, lineWidth: 1)
            )
    }
}

public struct RDSubtleCardModifier: ViewModifier {
    @Environment(\.palette) private var palette
    var padding: CGFloat = 12
    var cornerRadius: CGFloat = 10

    public func body(content: Content) -> some View {
        content
            .padding(padding)
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(palette.surfaceElevated)
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(palette.line, lineWidth: 1)
            )
    }
}

public extension View {
    func rdCard(padding: CGFloat = 16, cornerRadius: CGFloat = 14) -> some View {
        modifier(RDCardModifier(padding: padding, cornerRadius: cornerRadius))
    }

    func rdSubtleCard(padding: CGFloat = 12, cornerRadius: CGFloat = 10) -> some View {
        modifier(RDSubtleCardModifier(padding: padding, cornerRadius: cornerRadius))
    }
}

// MARK: - Native Styled Buttons

public struct RDPrimaryButtonStyle: ButtonStyle {
    @Environment(\.palette) private var palette
    @Environment(\.isEnabled) private var isEnabled
    var horizontalPadding: CGFloat = 16
    var verticalPadding: CGFloat = 8

    public init(horizontalPadding: CGFloat = 16, verticalPadding: CGFloat = 8) {
        self.horizontalPadding = horizontalPadding
        self.verticalPadding = verticalPadding
    }

    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12.5, weight: .semibold))
            .foregroundStyle(palette.primaryInk)
            .padding(.horizontal, horizontalPadding)
            .padding(.vertical, verticalPadding)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [palette.accentGradientTop, palette.accentGradientBottom],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .opacity(isEnabled ? (configuration.isPressed ? 0.82 : 1.0) : 0.45)
            )
            .shadow(color: palette.accent.opacity(isEnabled ? 0.20 : 0.0), radius: 4, x: 0, y: 1)
            .scaleEffect(configuration.isPressed ? 0.985 : 1.0)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

public struct RDQuietButtonStyle: ButtonStyle {
    @Environment(\.palette) private var palette
    @Environment(\.isEnabled) private var isEnabled
    var horizontalPadding: CGFloat = 12
    var verticalPadding: CGFloat = 7
    var isSelected: Bool = false

    public init(horizontalPadding: CGFloat = 12, verticalPadding: CGFloat = 7, isSelected: Bool = false) {
        self.horizontalPadding = horizontalPadding
        self.verticalPadding = verticalPadding
        self.isSelected = isSelected
    }

    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: isSelected ? .semibold : .medium))
            .foregroundStyle(isSelected ? palette.accent : palette.ink)
            .padding(.horizontal, horizontalPadding)
            .padding(.vertical, verticalPadding)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(
                        isSelected
                            ? palette.accentSoft
                            : (configuration.isPressed ? palette.pressed : palette.quiet)
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(isSelected ? palette.accentBorder : palette.line, lineWidth: 1)
            )
            .opacity(isEnabled ? 1.0 : 0.48)
            .scaleEffect(configuration.isPressed ? 0.985 : 1.0)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

public struct RDDangerButtonStyle: ButtonStyle {
    @Environment(\.palette) private var palette
    @Environment(\.isEnabled) private var isEnabled
    var filled: Bool = false
    var horizontalPadding: CGFloat = 12
    var verticalPadding: CGFloat = 7

    public init(filled: Bool = false, horizontalPadding: CGFloat = 12, verticalPadding: CGFloat = 7) {
        self.filled = filled
        self.horizontalPadding = horizontalPadding
        self.verticalPadding = verticalPadding
    }

    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(filled ? palette.dangerInk : palette.danger)
            .padding(.horizontal, horizontalPadding)
            .padding(.vertical, verticalPadding)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(filled ? palette.danger : palette.dangerSoft)
                    .opacity(configuration.isPressed ? 0.8 : 1.0)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(palette.danger.opacity(filled ? 0 : 0.28), lineWidth: 1)
            )
            .opacity(isEnabled ? 1.0 : 0.45)
    }
}

public struct RDCapsuleGlassButtonStyle: ButtonStyle {
    public enum Tone {
        case normal
        case active
        case warning
        case danger
    }

    var tone: Tone = .normal
    var horizontalPadding: CGFloat = 10
    var verticalPadding: CGFloat = 5

    public init(tone: Tone = .normal, horizontalPadding: CGFloat = 10, verticalPadding: CGFloat = 5) {
        self.tone = tone
        self.horizontalPadding = horizontalPadding
        self.verticalPadding = verticalPadding
    }

    public func makeBody(configuration: Configuration) -> some View {
        let fg: Color
        let bg: Color
        let border: Color
        switch tone {
        case .normal:
            fg = Color(hex: 0xF5F5F7)
            bg = Color.white.opacity(configuration.isPressed ? 0.22 : 0.10)
            border = Color.white.opacity(0.14)
        case .active:
            fg = Color.white
            bg = Color(hex: 0x0A84FF).opacity(configuration.isPressed ? 0.78 : 0.92)
            border = Color(hex: 0x4DA3FF).opacity(0.55)
        case .warning:
            fg = Color(hex: 0xFF9F0A)
            bg = Color(hex: 0xFF9F0A).opacity(configuration.isPressed ? 0.28 : 0.18)
            border = Color(hex: 0xFF9F0A).opacity(0.35)
        case .danger:
            fg = Color.white
            bg = Color(hex: 0xFF453A).opacity(configuration.isPressed ? 0.78 : 0.90)
            border = Color(hex: 0xFF6961).opacity(0.45)
        }

        return configuration.label
            .font(.system(size: 11.5, weight: .semibold))
            .foregroundStyle(fg)
            .padding(.horizontal, horizontalPadding)
            .padding(.vertical, verticalPadding)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(bg)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(border, lineWidth: 1)
            )
    }
}

// MARK: - Badge & Input Helpers

public struct RDStatusBadge: View {
    public enum Tone {
        case neutral
        case ready
        case accent
        case warning
        case danger
        case purple
    }

    @Environment(\.palette) private var palette
    let text: String
    let tone: Tone
    var dotColor: Color? = nil

    public init(_ text: String, tone: Tone = .neutral, dotColor: Color? = nil) {
        self.text = text
        self.tone = tone
        self.dotColor = dotColor
    }

    public var body: some View {
        let (fg, bg): (Color, Color) = {
            switch tone {
            case .neutral: return (palette.muted, palette.surfaceSubtle)
            case .ready: return (palette.ready, palette.readySoft)
            case .accent: return (palette.accent, palette.accentSoft)
            case .warning: return (palette.warning, palette.warningSoft)
            case .danger: return (palette.danger, palette.dangerSoft)
            case .purple: return (palette.purple, palette.purpleSoft)
            }
        }()

        HStack(spacing: 5) {
            if let dotColor {
                Circle()
                    .fill(dotColor)
                    .frame(width: 6, height: 6)
            }
            Text(text)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(fg)
                .lineLimit(1)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(
            Capsule(style: .continuous)
                .fill(bg)
        )
    }
}

public struct RDTextFieldStyle: TextFieldStyle {
    @Environment(\.palette) private var palette

    public init() {}

    public func _body(configuration: TextField<Self._Label>) -> some View {
        configuration
            .textFieldStyle(.plain)
            .font(.system(size: 12.5))
            .foregroundStyle(palette.ink)
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(palette.inputBg)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(palette.fieldBorder, lineWidth: 1)
            )
    }
}
