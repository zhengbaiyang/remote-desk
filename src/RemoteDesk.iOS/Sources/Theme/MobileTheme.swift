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

/// System-aligned semantic palette for iOS 26/27 Liquid Glass.
/// Content surfaces use native grouped system backgrounds so Apple's floating
/// Liquid Glass chrome (tab bar, toolbars, search bar, controls) refracts crisp
/// high-contrast content in both Light Mode and Dark Mode.
public struct MobilePalette: Sendable {
    public let isDark: Bool

    // Typography & Hairlines
    public let ink: Color
    public let muted: Color
    public let line: Color

    // Content Layer Surfaces (clean grouped hierarchy, never glass-on-glass)
    public let groupedBackground: Color
    public let cardBackground: Color
    public let elevatedBackground: Color
    public let subtleFill: Color

    // Accent & Semantics
    public let accent: Color
    public let accentSoft: Color
    public let ready: Color
    public let readySoft: Color
    public let warning: Color
    public let warningSoft: Color
    public let danger: Color
    public let dangerSoft: Color
    public let purple: Color
    public let purpleSoft: Color

    public static let light = MobilePalette(
        isDark: false,
        ink: Color(uiColor: .label),
        muted: Color(uiColor: .secondaryLabel),
        line: Color(uiColor: .separator),
        groupedBackground: Color(uiColor: .systemGroupedBackground),
        cardBackground: Color(uiColor: .secondarySystemGroupedBackground),
        elevatedBackground: Color(uiColor: .tertiarySystemGroupedBackground),
        subtleFill: Color(uiColor: .tertiarySystemFill),
        accent: Color(uiColor: .systemBlue),
        accentSoft: Color(uiColor: .systemBlue).opacity(0.12),
        ready: Color(hex: 0x1E8E3E),
        readySoft: Color(uiColor: .systemGreen).opacity(0.14),
        warning: Color(hex: 0xC26D00),
        warningSoft: Color(uiColor: .systemOrange).opacity(0.14),
        danger: Color(uiColor: .systemRed),
        dangerSoft: Color(uiColor: .systemRed).opacity(0.12),
        purple: Color(uiColor: .systemIndigo),
        purpleSoft: Color(uiColor: .systemIndigo).opacity(0.12)
    )

    public static let dark = MobilePalette(
        isDark: true,
        ink: Color(uiColor: .label),
        muted: Color(uiColor: .secondaryLabel),
        line: Color(uiColor: .separator),
        groupedBackground: Color(uiColor: .systemGroupedBackground),
        cardBackground: Color(uiColor: .secondarySystemGroupedBackground),
        elevatedBackground: Color(uiColor: .tertiarySystemGroupedBackground),
        subtleFill: Color(uiColor: .tertiarySystemFill),
        accent: Color(uiColor: .systemBlue),
        accentSoft: Color(uiColor: .systemBlue).opacity(0.18),
        ready: Color(uiColor: .systemGreen),
        readySoft: Color(uiColor: .systemGreen).opacity(0.18),
        warning: Color(uiColor: .systemOrange),
        warningSoft: Color(uiColor: .systemOrange).opacity(0.18),
        danger: Color(uiColor: .systemRed),
        dangerSoft: Color(uiColor: .systemRed).opacity(0.18),
        purple: Color(uiColor: .systemIndigo),
        purpleSoft: Color(uiColor: .systemIndigo).opacity(0.20)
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

    public init(horizontalSizeClass: UserInterfaceSizeClass?) {
        let compact = horizontalSizeClass != .regular
        self.isCompact = compact
        self.horizontalPadding = compact ? 16 : 24
        self.verticalPadding = compact ? 12 : 18
        self.cardSpacing = compact ? 12 : 16
        self.cardPadding = compact ? 16 : 20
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

// MARK: - Native iOS 26/27 Liquid Glass Containers & Modifiers

/// Wraps sibling Liquid Glass elements in Apple's native `GlassEffectContainer`
/// on iOS 26+ so adjacent controls share a unified refraction and morphing pass.
public struct RDGlassContainer<Content: View>: View {
    private let spacing: CGFloat?
    private let content: Content

    public init(spacing: CGFloat? = nil, @ViewBuilder content: () -> Content) {
        self.spacing = spacing
        self.content = content()
    }

    public var body: some View {
        if #available(iOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) {
                content
            }
        } else {
            content
        }
    }
}

public extension View {
    /// Applies Apple's native iOS 26/27 `.glassEffect` with clean pre-iOS 26 fallback.
    @ViewBuilder
    func rdLiquidGlass<S: InsettableShape>(
        in shape: S,
        tint: Color? = nil,
        interactive: Bool = false
    ) -> some View {
        if #available(iOS 26.0, *) {
            let base: Glass = {
                var g = Glass.regular
                if let tint { g = g.tint(tint) }
                if interactive { g = g.interactive() }
                return g
            }()
            self.glassEffect(base, in: shape)
        } else {
            self
                .background {
                    shape.fill(.ultraThinMaterial)
                        .overlay {
                            if let tint {
                                shape.fill(tint.opacity(0.18))
                            }
                        }
                }
                .overlay(shape.strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.6))
        }
    }

    /// Applies Apple's native `.clear` Liquid Glass variant designed for subtle HUD overlays
    /// floating over rich video/media surfaces.
    @ViewBuilder
    func rdLiquidGlassClear<S: InsettableShape>(
        in shape: S,
        interactive: Bool = false
    ) -> some View {
        if #available(iOS 26.0, *) {
            self.glassEffect(interactive ? .clear.interactive() : .clear, in: shape)
        } else {
            self
                .background(shape.fill(.ultraThinMaterial).opacity(0.65))
                .overlay(shape.strokeBorder(Color.white.opacity(0.18), lineWidth: 0.6))
        }
    }

    /// Associates a Liquid Glass view with a morphing namespace identity on iOS 26+.
    @ViewBuilder
    func rdGlassEffectID<ID: Hashable & Sendable>(_ id: ID, in namespace: Namespace.ID) -> some View {
        if #available(iOS 26.0, *) {
            self.glassEffectID(id, in: namespace)
        } else {
            self
        }
    }

    /// Native prominent Liquid Glass CTA button (`.buttonStyle(.glassProminent)` on iOS 26+).
    @ViewBuilder
    func rdGlassProminentButton(tint: Color? = nil) -> some View {
        if #available(iOS 26.0, *) {
            if let tint {
                self.buttonStyle(.glassProminent).tint(tint)
            } else {
                self.buttonStyle(.glassProminent)
            }
        } else {
            if let tint {
                self.buttonStyle(.borderedProminent).buttonBorderShape(.capsule).tint(tint)
            } else {
                self.buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
            }
        }
    }

    /// Native standard Liquid Glass action button (`.buttonStyle(.glass)` on iOS 26+).
    @ViewBuilder
    func rdGlassButton(tint: Color? = nil) -> some View {
        if #available(iOS 26.0, *) {
            if let tint {
                self.buttonStyle(.glass).tint(tint)
            } else {
                self.buttonStyle(.glass)
            }
        } else {
            if let tint {
                self.buttonStyle(.bordered).buttonBorderShape(.capsule).tint(tint)
            } else {
                self.buttonStyle(.bordered).buttonBorderShape(.capsule)
            }
        }
    }

    /// Clean content-layer card for grouped scroll views.
    /// Uses native `.secondarySystemGroupedBackground` (never glass-on-glass)
    /// so floating Liquid Glass chrome has clean contrast and optical depth.
    func rdContentCard(padding: CGFloat = 16, cornerRadius: CGFloat = 22) -> some View {
        modifier(RDContentCardModifier(padding: padding, cornerRadius: cornerRadius))
    }
}

private struct RDContentCardModifier: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    var padding: CGFloat
    var cornerRadius: CGFloat

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content
            .padding(padding)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: shape)
            .overlay(
                shape.strokeBorder(
                    colorScheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.04),
                    lineWidth: 0.5
                )
            )
    }
}

// MARK: - Session Overlay Controls (Inside Liquid Glass Panels — No Glass-on-Glass)

public struct RDSessionControlButtonStyle: ButtonStyle {
    public enum Tone: Sendable {
        case normal
        case active
        case warning
        case danger
    }

    @Environment(\.isEnabled) private var isEnabled
    var tone: Tone
    var horizontalPadding: CGFloat
    var verticalPadding: CGFloat

    public init(tone: Tone = .normal, horizontalPadding: CGFloat = 11, verticalPadding: CGFloat = 7) {
        self.tone = tone
        self.horizontalPadding = horizontalPadding
        self.verticalPadding = verticalPadding
    }

    public func makeBody(configuration: Configuration) -> some View {
        let fg: Color
        let bg: Color
        switch tone {
        case .normal:
            fg = .white
            bg = Color.white.opacity(configuration.isPressed ? 0.28 : 0.14)
        case .active:
            fg = .white
            bg = Color(uiColor: .systemBlue).opacity(configuration.isPressed ? 0.95 : 0.80)
        case .warning:
            fg = .white
            bg = Color(uiColor: .systemOrange).opacity(configuration.isPressed ? 0.92 : 0.76)
        case .danger:
            fg = .white
            bg = Color(uiColor: .systemRed).opacity(configuration.isPressed ? 0.95 : 0.82)
        }

        return configuration.label
            .font(.system(size: 12.5, weight: .semibold))
            .foregroundStyle(fg)
            .padding(.horizontal, horizontalPadding)
            .padding(.vertical, verticalPadding)
            .background(bg, in: Capsule(style: .continuous))
            .opacity(isEnabled ? 1.0 : 0.42)
            .scaleEffect(configuration.isPressed ? 0.96 : 1.0)
            .animation(.spring(response: 0.20, dampingFraction: 0.80), value: configuration.isPressed)
    }
}

// MARK: - Semantic Status Badge & Icon Well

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
    var dotColor: Color?

    public init(_ text: String, tone: Tone = .neutral, dotColor: Color? = nil) {
        self.text = text
        self.tone = tone
        self.dotColor = dotColor
    }

    public var body: some View {
        let (fg, bg): (Color, Color) = {
            switch tone {
            case .neutral: return (palette.muted, palette.subtleFill)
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
                .font(.caption.weight(.semibold))
                .foregroundStyle(fg)
                .lineLimit(1)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(bg, in: Capsule(style: .continuous))
        .fixedSize(horizontal: true, vertical: false)
    }
}

public struct RDIconWell: View {
    let systemName: String
    let tint: Color
    var size: CGFloat = 40

    public init(systemName: String, tint: Color, size: CGFloat = 40) {
        self.systemName = systemName
        self.tint = tint
        self.size = size
    }

    public var body: some View {
        Image(systemName: systemName)
            .font(.system(size: size * 0.44, weight: .semibold))
            .symbolRenderingMode(.hierarchical)
            .foregroundStyle(tint)
            .frame(width: size, height: size)
            .background(tint.opacity(0.14), in: RoundedRectangle(cornerRadius: size * 0.28, style: .continuous))
    }
}
