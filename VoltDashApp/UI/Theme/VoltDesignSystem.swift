import SwiftUI

/// Design tokens synthesized from Tesla automotive cluster minimalism and the
/// `frontend-craft-motion` playbook (Apple HIG Two-Layer Material Model + Flexoki/Spectral anti-mud semantics).
public struct VoltPalette {
    public let colorScheme: ColorScheme
    public let highContrast: Bool

    public init(colorScheme: ColorScheme, highContrast: Bool = false) {
        self.colorScheme = colorScheme
        self.highContrast = highContrast
    }

    // MARK: - Layer 1: Opaque Content Surfaces (Zero Liquid Glass on Content)

    /// Primary dashboard canvas (`#000000` obsidian in Dark, `#F5F5F7` studio gray in Light).
    public var canvas: Color {
        colorScheme == .dark ? Color(hex: 0x000000) : Color(hex: 0xF5F5F7)
    }

    /// Primary instrument panel surface (`#141416` dark / `#FFFFFF` pure white light).
    public var surfacePrimary: Color {
        colorScheme == .dark ? Color(hex: 0x141416) : Color(hex: 0xFFFFFF)
    }

    /// Elevated card surface (`#1C1C1E` dark / `#FFFFFF` light).
    public var surfaceElevated: Color {
        colorScheme == .dark ? Color(hex: 0x1C1C1E) : Color(hex: 0xFFFFFF)
    }

    /// Subtle nested pill/slot surface (`#262629` dark / `#ECEEF2` light).
    public var surfaceSubtle: Color {
        colorScheme == .dark ? Color(hex: 0x262629) : Color(hex: 0xECEEF2)
    }

    /// Crisp hairline stroke (strengthened under increased contrast).
    public var hairline: Color {
        if colorScheme == .dark {
            return Color.white.opacity(highContrast ? 0.20 : 0.08)
        } else {
            return Color.black.opacity(highContrast ? 0.18 : 0.08)
        }
    }

    /// Subtle top-edge highlight on obsidian cards (`inset 0 1px 0 rgba(255,255,255,0.07)`).
    public var topHighlight: Color {
        colorScheme == .dark ? Color.white.opacity(0.07) : Color.clear
    }

    // MARK: - Typography Inks (WCAG AA >= 4.5:1)

    public var inkPrimary: Color {
        colorScheme == .dark ? Color(hex: 0xF5F5F7) : Color(hex: 0x111214)
    }

    public var inkSecondary: Color {
        if colorScheme == .dark {
            return Color(hex: 0xA1A1AA).opacity(highContrast ? 1.0 : 0.90)
        } else {
            return Color(hex: 0x52555E).opacity(highContrast ? 1.0 : 0.92)
        }
    }

    public var inkMuted: Color {
        if colorScheme == .dark {
            return Color.white.opacity(highContrast ? 0.48 : 0.28)
        } else {
            return Color.black.opacity(highContrast ? 0.45 : 0.26)
        }
    }

    // MARK: - Functional Driving Semantics (Spatially Separated, Zero Muddy Blue→Orange Gradients)

    /// Precision Blue (Autopilot, Active Navigation Route, Selection State, High Beam).
    public var precisionBlue: Color {
        colorScheme == .dark ? Color(hex: 0x3B9EFF) : Color(hex: 0x1D63C6)
    }

    /// Signal Green (Turn Signals, Hazard Chevrons, Regen Braking, Healthy SoC, Read-Only Verified).
    public var signalGreen: Color {
        colorScheme == .dark ? Color(hex: 0x22C55E) : Color(hex: 0x168A45)
    }

    /// Kinetic Amber/Orange (Blind-Spot Caution, Peak Power, Low SoC, Soft TPMS Warning).
    public var kineticAmber: Color {
        colorScheme == .dark ? Color(hex: 0xFF7833) : Color(hex: 0xD94E0F)
    }

    /// Safety Crimson (Critical Blind-Spot, Brake Active, Door Ajar, Over-Speed, Hard Warning).
    public var safetyRed: Color {
        colorScheme == .dark ? Color(hex: 0xEF4444) : Color(hex: 0xDC2626)
    }
}

/// 3-tier Fluid Functionalism motion presets from `frontend-craft-motion`.
/// Zero bounce, GPU-only transforms/opacity, never `ease-in`.
public enum VoltMotion {
    public static func fast(reduceMotion: Bool) -> Animation {
        reduceMotion ? .easeOut(duration: 0.08) : .timingCurve(0.22, 1, 0.36, 1, duration: 0.11)
    }

    public static func moderate(reduceMotion: Bool) -> Animation {
        reduceMotion ? .easeOut(duration: 0.14) : .timingCurve(0.22, 1, 0.36, 1, duration: 0.22)
    }

    public static func slow(reduceMotion: Bool) -> Animation {
        reduceMotion ? .easeOut(duration: 0.18) : .timingCurve(0.32, 0.72, 0, 1, duration: 0.30)
    }
}

// MARK: - Surface View Modifiers

public struct VoltCardModifier: ViewModifier {
    let palette: VoltPalette
    let cornerRadius: CGFloat

    public func body(content: Content) -> some View {
        content
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(palette.surfaceElevated)
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(palette.hairline, lineWidth: 1)
            )
            .overlay(alignment: .top) {
                if palette.colorScheme == .dark {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .strokeBorder(
                            LinearGradient(
                                colors: [palette.topHighlight, .clear],
                                startPoint: .top,
                                endPoint: .center
                            ),
                            lineWidth: 1
                        )
                        .allowsHitTesting(false)
                }
            }
    }
}

/// Layer 2 Floating Chrome ONLY (dock, full-screen map HUD pills) with mandatory Reduce Transparency solid fallback.
public struct VoltFloatingChromeModifier: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    let palette: VoltPalette
    let cornerRadius: CGFloat

    public func body(content: Content) -> some View {
        content
            .background {
                if reduceTransparency {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .fill(palette.surfaceElevated)
                } else {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .fill(.ultraThinMaterial)
                }
            }
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(palette.hairline, lineWidth: 1)
            )
    }
}

public extension View {
    func voltCard(_ palette: VoltPalette, radius: CGFloat = 20) -> some View {
        modifier(VoltCardModifier(palette: palette, cornerRadius: radius))
    }

    func voltFloatingChrome(_ palette: VoltPalette, radius: CGFloat = 22) -> some View {
        modifier(VoltFloatingChromeModifier(palette: palette, cornerRadius: radius))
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
