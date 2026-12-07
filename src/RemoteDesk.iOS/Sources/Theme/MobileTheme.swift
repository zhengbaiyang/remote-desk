import SwiftUI
import UIKit

/// Visual appearance preference synced with AppSettings.
public enum AppThemeMode: String, CaseIterable, Identifiable, Sendable {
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

/// RemoteDesk 2.1 Soft Light & Graphite Dark palette matching macOS `AppTheme.swift`.
public struct MobilePalette: Sendable {
    public let isDark: Bool

    // Typography & Hairlines
    public let ink: Color
    public let muted: Color
    public let line: Color
    public let rim: Color
    public let cardBorder: Color
    public let focus: Color

    // Surfaces & Elevation (iOS 26/27 Liquid Glass palette)
    public let windowSurface: Color
    public let rail: Color
    public let card: Color
    public let surfaceElevated: Color
    public let surfaceSubtle: Color
    public let ambientPrimary: Color
    public let ambientSecondary: Color
    public let ambientTertiary: Color
    public let glassVeil: Color
    public let glassRimTop: Color
    public let glassRimBottom: Color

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

    public static let light = MobilePalette(
        isDark: false,
        ink: Color(hex: 0x1D1D1F),
        muted: Color(hex: 0x6E6E73),
        line: Color.black.opacity(0.08),
        rim: Color.black.opacity(0.11),
        cardBorder: Color.black.opacity(0.08),
        focus: Color(hex: 0x007AFF),
        windowSurface: Color(hex: 0xEEF3FA),
        rail: Color(hex: 0xE7EEF8),
        card: Color.white.opacity(0.64),
        surfaceElevated: Color.white.opacity(0.46),
        surfaceSubtle: Color(hex: 0xDCE6F5).opacity(0.65),
        ambientPrimary: Color(hex: 0x4EA3FF).opacity(0.24),
        ambientSecondary: Color(hex: 0x7A77FF).opacity(0.18),
        ambientTertiary: Color(hex: 0x38D4B8).opacity(0.14),
        glassVeil: Color.white.opacity(0.36),
        glassRimTop: Color.white.opacity(0.88),
        glassRimBottom: Color.white.opacity(0.24),
        quiet: Color.white.opacity(0.54),
        hover: Color.white.opacity(0.72),
        pressed: Color(hex: 0xDDE6F4).opacity(0.75),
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

    public static let dark = MobilePalette(
        isDark: true,
        ink: Color(hex: 0xF5F5F7),
        muted: Color(hex: 0x98989D),
        line: Color.white.opacity(0.08),
        rim: Color.white.opacity(0.12),
        cardBorder: Color.white.opacity(0.08),
        focus: Color(hex: 0x0A84FF),
        windowSurface: Color(hex: 0x0B0F17),
        rail: Color(hex: 0x101622),
        card: Color.white.opacity(0.08),
        surfaceElevated: Color.white.opacity(0.06),
        surfaceSubtle: Color.white.opacity(0.11),
        ambientPrimary: Color(hex: 0x0A84FF).opacity(0.26),
        ambientSecondary: Color(hex: 0x5E5CE6).opacity(0.22),
        ambientTertiary: Color(hex: 0x1E9E8E).opacity(0.14),
        glassVeil: Color(hex: 0x161B26).opacity(0.42),
        glassRimTop: Color.white.opacity(0.32),
        glassRimBottom: Color.white.opacity(0.07),
        quiet: Color.white.opacity(0.11),
        hover: Color.white.opacity(0.16),
        pressed: Color.white.opacity(0.22),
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

    public static func forScheme(_ colorScheme: ColorScheme) -> MobilePalette {
        colorScheme == .dark ? .dark : .light
    }
}

/// Adaptive layout spacing & typography metrics for iPhone (compact) vs iPad (regular).
public struct MobileLayoutMetrics: Sendable {
    public let isCompact: Bool
    public let horizontalPadding: CGFloat
    public let verticalPadding: CGFloat
    public let cardSpacing: CGFloat
    public let cardPadding: CGFloat
    public let titleSize: CGFloat
    public let sectionTitleSize: CGFloat
    public let bodySize: CGFloat
    public let captionSize: CGFloat

    public init(horizontalSizeClass: UserInterfaceSizeClass?) {
        let compact = horizontalSizeClass != .regular
        self.isCompact = compact
        self.horizontalPadding = compact ? 16 : 24
        self.verticalPadding = compact ? 12 : 18
        self.cardSpacing = compact ? 12 : 16
        self.cardPadding = compact ? 14 : 18
        self.titleSize = compact ? 20 : 22
        self.sectionTitleSize = compact ? 15.5 : 16.5
        self.bodySize = compact ? 14 : 13.5
        self.captionSize = compact ? 12 : 12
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

// MARK: - Environment Keys

private struct MobilePaletteKey: EnvironmentKey {
    static let defaultValue: MobilePalette = .light
}

private struct MobileLayoutMetricsKey: EnvironmentKey {
    static let defaultValue = MobileLayoutMetrics(horizontalSizeClass: .compact)
}

public extension EnvironmentValues {
    var palette: MobilePalette {
        get { self[MobilePaletteKey.self] }
        set { self[MobilePaletteKey.self] = newValue }
    }

    var layoutMetrics: MobileLayoutMetrics {
        get { self[MobileLayoutMetricsKey.self] }
        set { self[MobileLayoutMetricsKey.self] = newValue }
    }
}

// MARK: - Window Appearance Sync

@MainActor
public enum MobileThemeApplier {
    public static func apply(_ mode: AppThemeMode) {
        let style: UIUserInterfaceStyle
        switch mode {
        case .light: style = .light
        case .dark: style = .dark
        case .system: style = .unspecified
        }
        for scene in UIApplication.shared.connectedScenes {
            guard let windowScene = scene as? UIWindowScene else { continue }
            for window in windowScene.windows {
                window.overrideUserInterfaceStyle = style
            }
        }
    }
}

// MARK: - iOS 26/27 Liquid Glass Backdrop & Surface Primitives

public struct LiquidGlassBackdrop: View {
    @Environment(\.palette) private var palette

    public init() {}

    public var body: some View {
        ZStack {
            palette.windowSurface

            GeometryReader { geo in
                let w = max(geo.size.width, 320)
                let h = max(geo.size.height, 320)

                Circle()
                    .fill(
                        RadialGradient(
                            colors: [palette.ambientPrimary, palette.ambientPrimary.opacity(0.0)],
                            center: .center,
                            startRadius: 10,
                            endRadius: w * 0.62
                        )
                    )
                    .frame(width: w * 1.15, height: w * 1.15)
                    .position(x: w * 0.16, y: h * 0.10)

                Circle()
                    .fill(
                        RadialGradient(
                            colors: [palette.ambientSecondary, palette.ambientSecondary.opacity(0.0)],
                            center: .center,
                            startRadius: 10,
                            endRadius: w * 0.58
                        )
                    )
                    .frame(width: w * 1.05, height: w * 1.05)
                    .position(x: w * 0.88, y: h * 0.34)

                Circle()
                    .fill(
                        RadialGradient(
                            colors: [palette.ambientTertiary, palette.ambientTertiary.opacity(0.0)],
                            center: .center,
                            startRadius: 10,
                            endRadius: w * 0.55
                        )
                    )
                    .frame(width: w * 0.95, height: w * 0.95)
                    .position(x: w * 0.35, y: h * 0.86)
            }
            .allowsHitTesting(false)
        }
        .ignoresSafeArea()
    }
}

public struct LiquidGlassCardModifier: ViewModifier {
    @Environment(\.palette) private var palette
    var padding: CGFloat = 16
    var cornerRadius: CGFloat = 24
    var tint: Color? = nil

    public func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content
            .padding(padding)
            .background {
                ZStack {
                    shape.fill(.ultraThinMaterial)
                    shape.fill(tint ?? palette.glassVeil)
                    shape.fill(
                        LinearGradient(
                            colors: [
                                Color.white.opacity(palette.isDark ? 0.09 : 0.36),
                                Color.white.opacity(0.0)
                            ],
                            startPoint: .topLeading,
                            endPoint: .center
                        )
                    )
                }
                .shadow(
                    color: palette.isDark ? Color.black.opacity(0.28) : Color.black.opacity(0.06),
                    radius: 14,
                    x: 0,
                    y: 6
                )
            }
            .overlay(
                shape.strokeBorder(
                    LinearGradient(
                        colors: [palette.glassRimTop, palette.glassRimBottom, palette.glassRimTop.opacity(0.30)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 0.9
                )
            )
    }
}

public struct RDCardModifier: ViewModifier {
    var padding: CGFloat = 16
    var cornerRadius: CGFloat = 24

    public func body(content: Content) -> some View {
        content.modifier(LiquidGlassCardModifier(padding: padding, cornerRadius: cornerRadius))
    }
}

public struct RDSubtleCardModifier: ViewModifier {
    @Environment(\.palette) private var palette
    var padding: CGFloat = 12
    var cornerRadius: CGFloat = 16

    public func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content
            .padding(padding)
            .background {
                ZStack {
                    shape.fill(.ultraThinMaterial)
                    shape.fill(palette.isDark ? Color.white.opacity(0.05) : Color.white.opacity(0.30))
                    shape.fill(
                        LinearGradient(
                            colors: [Color.white.opacity(palette.isDark ? 0.06 : 0.28), Color.clear],
                            startPoint: .topLeading,
                            endPoint: .center
                        )
                    )
                }
            }
            .overlay(
                shape.strokeBorder(
                    LinearGradient(
                        colors: [palette.glassRimTop.opacity(0.65), palette.line],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 0.85
                )
            )
    }
}

public struct LiquidGlassCapsuleModifier: ViewModifier {
    @Environment(\.palette) private var palette
    var tint: Color? = nil

    public func body(content: Content) -> some View {
        let shape = Capsule(style: .continuous)
        content
            .background {
                ZStack {
                    shape.fill(.ultraThinMaterial)
                    shape.fill(tint ?? palette.glassVeil)
                    shape.fill(
                        LinearGradient(
                            colors: [
                                Color.white.opacity(palette.isDark ? 0.10 : 0.40),
                                Color.clear
                            ],
                            startPoint: .top,
                            endPoint: .center
                        )
                    )
                }
                .shadow(
                    color: palette.isDark ? Color.black.opacity(0.28) : Color.black.opacity(0.06),
                    radius: 14,
                    x: 0,
                    y: 6
                )
            }
            .overlay(
                shape.strokeBorder(
                    LinearGradient(
                        colors: [palette.glassRimTop, palette.glassRimBottom],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 0.9
                )
            )
    }
}

public struct LiquidGlassDarkOverlayModifier: ViewModifier {
    var cornerRadius: CGFloat = 22

    public func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content
            .background {
                ZStack {
                    shape.fill(.ultraThinMaterial)
                    shape.fill(Color(hex: 0x0D1119).opacity(0.48))
                    shape.fill(
                        LinearGradient(
                            colors: [Color.white.opacity(0.12), Color.clear],
                            startPoint: .topLeading,
                            endPoint: .center
                        )
                    )
                }
                .shadow(color: Color.black.opacity(0.34), radius: 16, x: 0, y: 6)
            }
            .overlay(
                shape.strokeBorder(
                    LinearGradient(
                        colors: [Color.white.opacity(0.40), Color.white.opacity(0.10), Color.white.opacity(0.22)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 0.9
                )
            )
    }
}

public struct LiquidGlassHudModifier: ViewModifier {
    var cornerRadius: CGFloat = 14

    public init(cornerRadius: CGFloat = 14) {
        self.cornerRadius = cornerRadius
    }

    public func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content
            .background {
                ZStack {
                    shape.fill(.ultraThinMaterial).opacity(0.38)
                    shape.fill(Color(hex: 0x080B12).opacity(0.26))
                    shape.fill(
                        LinearGradient(
                            colors: [Color.white.opacity(0.10), Color.clear],
                            startPoint: .topLeading,
                            endPoint: .center
                        )
                    )
                }
                .shadow(color: Color.black.opacity(0.16), radius: 6, x: 0, y: 2)
            }
            .overlay(
                shape.strokeBorder(
                    LinearGradient(
                        colors: [Color.white.opacity(0.28), Color.white.opacity(0.08)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 0.65
                )
            )
    }
}

public extension View {
    func rdCard(padding: CGFloat = 16, cornerRadius: CGFloat = 24) -> some View {
        modifier(RDCardModifier(padding: padding, cornerRadius: cornerRadius))
    }

    func rdSubtleCard(padding: CGFloat = 12, cornerRadius: CGFloat = 16) -> some View {
        modifier(RDSubtleCardModifier(padding: padding, cornerRadius: cornerRadius))
    }

    func liquidGlassCapsule(tint: Color? = nil) -> some View {
        modifier(LiquidGlassCapsuleModifier(tint: tint))
    }

    func liquidGlassDarkPanel(cornerRadius: CGFloat = 22) -> some View {
        modifier(LiquidGlassDarkOverlayModifier(cornerRadius: cornerRadius))
    }

    func liquidGlassHudPanel(cornerRadius: CGFloat = 14) -> some View {
        modifier(LiquidGlassHudModifier(cornerRadius: cornerRadius))
    }
}

// MARK: - Button Styles (Liquid Glass Capsules)

public struct RDPrimaryButtonStyle: ButtonStyle {
    @Environment(\.palette) private var palette
    @Environment(\.isEnabled) private var isEnabled
    var horizontalPadding: CGFloat = 16
    var verticalPadding: CGFloat = 10

    public init(horizontalPadding: CGFloat = 16, verticalPadding: CGFloat = 10) {
        self.horizontalPadding = horizontalPadding
        self.verticalPadding = verticalPadding
    }

    public func makeBody(configuration: Configuration) -> some View {
        let shape = Capsule(style: .continuous)
        let tintOpacity = configuration.isPressed
            ? (palette.isDark ? 0.34 : 0.20)
            : (palette.isDark ? 0.24 : 0.13)
        let foreground = palette.isDark ? Color(hex: 0x5AC8FA) : palette.accent

        configuration.label
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(foreground)
            .padding(.horizontal, horizontalPadding)
            .padding(.vertical, verticalPadding)
            .background {
                ZStack {
                    shape.fill(.ultraThinMaterial)
                    shape.fill(palette.accent.opacity(tintOpacity))
                    shape.fill(
                        LinearGradient(
                            colors: [Color.white.opacity(palette.isDark ? 0.16 : 0.55), Color.clear],
                            startPoint: .top,
                            endPoint: .center
                        )
                    )
                }
            }
            .overlay(
                shape.strokeBorder(
                    LinearGradient(
                        colors: [
                            palette.isDark ? Color.white.opacity(0.42) : Color.white.opacity(0.88),
                            palette.accent.opacity(palette.isDark ? 0.28 : 0.20),
                            palette.isDark ? Color.white.opacity(0.16) : Color.white.opacity(0.45)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 0.9
                )
            )
            .shadow(
                color: Color.black.opacity(palette.isDark ? 0.26 : 0.06),
                radius: 6,
                x: 0,
                y: 2
            )
            .opacity(isEnabled ? 1.0 : 0.45)
            .scaleEffect(configuration.isPressed ? 0.97 : 1.0)
            .animation(.spring(response: 0.24, dampingFraction: 0.78), value: configuration.isPressed)
    }
}

public struct RDQuietButtonStyle: ButtonStyle {
    @Environment(\.palette) private var palette
    @Environment(\.isEnabled) private var isEnabled
    var horizontalPadding: CGFloat = 14
    var verticalPadding: CGFloat = 9
    var isSelected: Bool = false

    public init(horizontalPadding: CGFloat = 14, verticalPadding: CGFloat = 9, isSelected: Bool = false) {
        self.horizontalPadding = horizontalPadding
        self.verticalPadding = verticalPadding
        self.isSelected = isSelected
    }

    public func makeBody(configuration: Configuration) -> some View {
        let shape = Capsule(style: .continuous)
        let fillColor: Color = {
            if isSelected {
                return palette.accent.opacity(
                    configuration.isPressed
                        ? (palette.isDark ? 0.28 : 0.17)
                        : (palette.isDark ? 0.20 : 0.11)
                )
            } else {
                return Color.white.opacity(
                    configuration.isPressed
                        ? (palette.isDark ? 0.14 : 0.52)
                        : (palette.isDark ? 0.07 : 0.38)
                )
            }
        }()
        let foreground = isSelected
            ? (palette.isDark ? Color(hex: 0x5AC8FA) : palette.accent)
            : palette.ink

        configuration.label
            .font(.system(size: 13.5, weight: isSelected ? .semibold : .medium))
            .foregroundStyle(foreground)
            .padding(.horizontal, horizontalPadding)
            .padding(.vertical, verticalPadding)
            .background {
                ZStack {
                    shape.fill(.ultraThinMaterial)
                    shape.fill(fillColor)
                    shape.fill(
                        LinearGradient(
                            colors: [Color.white.opacity(palette.isDark ? 0.10 : 0.42), Color.clear],
                            startPoint: .top,
                            endPoint: .center
                        )
                    )
                }
            }
            .overlay(
                shape.strokeBorder(
                    LinearGradient(
                        colors: [
                            isSelected
                                ? (palette.isDark ? Color.white.opacity(0.38) : Color.white.opacity(0.85))
                                : palette.glassRimTop,
                            isSelected
                                ? palette.accent.opacity(palette.isDark ? 0.28 : 0.22)
                                : palette.glassRimBottom
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 0.9
                )
            )
            .shadow(
                color: Color.black.opacity(palette.isDark ? 0.16 : 0.04),
                radius: 5,
                x: 0,
                y: 2
            )
            .opacity(isEnabled ? 1.0 : 0.48)
            .scaleEffect(configuration.isPressed ? 0.97 : 1.0)
            .animation(.spring(response: 0.24, dampingFraction: 0.78), value: configuration.isPressed)
    }
}

public struct RDDangerButtonStyle: ButtonStyle {
    @Environment(\.palette) private var palette
    @Environment(\.isEnabled) private var isEnabled
    var filled: Bool = false
    var horizontalPadding: CGFloat = 14
    var verticalPadding: CGFloat = 9

    public init(filled: Bool = false, horizontalPadding: CGFloat = 14, verticalPadding: CGFloat = 9) {
        self.filled = filled
        self.horizontalPadding = horizontalPadding
        self.verticalPadding = verticalPadding
    }

    public func makeBody(configuration: Configuration) -> some View {
        let shape = Capsule(style: .continuous)
        let tintOpacity = configuration.isPressed
            ? (filled ? 0.34 : 0.18)
            : (filled ? 0.24 : 0.10)

        configuration.label
            .font(.system(size: 13.5, weight: .semibold))
            .foregroundStyle(palette.danger)
            .padding(.horizontal, horizontalPadding)
            .padding(.vertical, verticalPadding)
            .background {
                ZStack {
                    shape.fill(.ultraThinMaterial)
                    shape.fill(palette.danger.opacity(tintOpacity))
                    shape.fill(
                        LinearGradient(
                            colors: [Color.white.opacity(palette.isDark ? 0.12 : 0.42), Color.clear],
                            startPoint: .top,
                            endPoint: .center
                        )
                    )
                }
            }
            .overlay(
                shape.strokeBorder(
                    LinearGradient(
                        colors: [
                            palette.isDark ? Color.white.opacity(0.34) : Color.white.opacity(0.80),
                            palette.danger.opacity(filled ? 0.42 : 0.28)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 0.9
                )
            )
            .shadow(
                color: Color.black.opacity(palette.isDark ? 0.18 : 0.04),
                radius: 5,
                x: 0,
                y: 2
            )
            .opacity(isEnabled ? 1.0 : 0.45)
            .scaleEffect(configuration.isPressed ? 0.97 : 1.0)
            .animation(.spring(response: 0.24, dampingFraction: 0.78), value: configuration.isPressed)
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
    var horizontalPadding: CGFloat = 11
    var verticalPadding: CGFloat = 7

    public init(tone: Tone = .normal, horizontalPadding: CGFloat = 11, verticalPadding: CGFloat = 7) {
        self.tone = tone
        self.horizontalPadding = horizontalPadding
        self.verticalPadding = verticalPadding
    }

    public func makeBody(configuration: Configuration) -> some View {
        let fg: Color
        let bg: Color
        let sheenTop: Double
        let borderTop: Color
        let borderBottom: Color
        switch tone {
        case .normal:
            fg = Color(hex: 0xF5F5F7)
            bg = Color.white.opacity(configuration.isPressed ? 0.22 : 0.10)
            sheenTop = 0.08
            borderTop = Color.white.opacity(0.34)
            borderBottom = Color.white.opacity(0.10)
        case .active:
            fg = Color.white
            bg = Color(hex: 0x0A84FF).opacity(configuration.isPressed ? 0.38 : 0.28)
            sheenTop = 0.18
            borderTop = Color.white.opacity(0.55)
            borderBottom = Color(hex: 0x5AC8FA).opacity(0.28)
        case .warning:
            fg = Color(hex: 0xFFB340)
            bg = Color(hex: 0xFF9F0A).opacity(configuration.isPressed ? 0.30 : 0.20)
            sheenTop = 0.12
            borderTop = Color(hex: 0xFFD080).opacity(0.50)
            borderBottom = Color(hex: 0xFF9F0A).opacity(0.25)
        case .danger:
            fg = Color.white
            bg = Color(hex: 0xFF453A).opacity(configuration.isPressed ? 0.65 : 0.55)
            sheenTop = 0.16
            borderTop = Color.white.opacity(0.50)
            borderBottom = Color(hex: 0xFF6961).opacity(0.30)
        }

        let shape = Capsule(style: .continuous)
        return configuration.label
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(fg)
            .padding(.horizontal, horizontalPadding)
            .padding(.vertical, verticalPadding)
            .background {
                ZStack {
                    shape.fill(.ultraThinMaterial)
                    shape.fill(bg)
                    shape.fill(
                        LinearGradient(
                            colors: [Color.white.opacity(sheenTop), Color.clear],
                            startPoint: .top,
                            endPoint: .center
                        )
                    )
                }
            }
            .overlay(
                shape.strokeBorder(
                    LinearGradient(
                        colors: [borderTop, borderBottom],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 0.9
                )
            )
            .scaleEffect(configuration.isPressed ? 0.96 : 1.0)
            .animation(.spring(response: 0.20, dampingFraction: 0.80), value: configuration.isPressed)
    }
}

// MARK: - Badge & Input Helpers

public struct RDStatusBadge: View {
    public enum Tone: Sendable {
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
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(fg)
                .lineLimit(1)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(
            Capsule(style: .continuous)
                .fill(.ultraThinMaterial)
                .overlay(Capsule(style: .continuous).fill(bg))
        )
        .overlay(
            Capsule(style: .continuous)
                .strokeBorder(palette.glassRimTop.opacity(0.45), lineWidth: 0.7)
        )
    }
}

public struct RDTextFieldStyle: TextFieldStyle {
    @Environment(\.palette) private var palette

    public init() {}

    public func _body(configuration: TextField<Self._Label>) -> some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        configuration
            .textFieldStyle(.plain)
            .font(.system(size: 14))
            .foregroundStyle(palette.ink)
            .padding(.horizontal, 13)
            .padding(.vertical, 10.5)
            .background {
                ZStack {
                    shape.fill(.thinMaterial)
                    shape.fill(palette.inputBg.opacity(palette.isDark ? 0.55 : 0.72))
                }
            }
            .overlay(
                shape.strokeBorder(
                    LinearGradient(
                        colors: [palette.glassRimTop.opacity(0.7), palette.fieldBorder],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 0.9
                )
            )
    }
}
