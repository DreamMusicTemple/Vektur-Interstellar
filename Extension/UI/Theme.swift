import SwiftUI
import UIKit

/// Hardware look: dark anodised panel, engraved small-caps labels, bakelite knobs with LED value rings.
enum Theme {
    // Panel
    static let panelTop = Color(red: 0.135, green: 0.145, blue: 0.170)
    static let panelBottom = Color(red: 0.085, green: 0.090, blue: 0.105)
    static let panelEdge = Color.white.opacity(0.07)
    static let inset = Color.black.opacity(0.45)
    static let engrave = Color(red: 0.62, green: 0.66, blue: 0.74)
    static let engraveDim = Color(red: 0.42, green: 0.45, blue: 0.52)

    // Accents (LEDs)
    static let cyan = Color(red: 0.36, green: 0.95, blue: 1.00)
    static let magenta = Color(red: 1.00, green: 0.36, blue: 0.85)
    static let amber = Color(red: 1.00, green: 0.71, blue: 0.28)
    static let green = Color(red: 0.42, green: 1.00, blue: 0.69)
    static let violet = Color(red: 0.66, green: 0.52, blue: 1.00)
    static let ledOff = Color.white.opacity(0.08)

    // LCD
    static let lcdBack = Color(red: 0.03, green: 0.05, blue: 0.06)
    static let lcdText = Color(red: 0.55, green: 1.00, blue: 0.86)

    /// Accents follow each screen's top light so the whole panel is lit in one colour.
    static func accent(for section: ISSection) -> Color { light(for: section) }

    static func legacyAccent(for section: ISSection) -> Color {
        switch section {
        case .source: return amber
        case .bands: return green
        case .chop: return cyan
        case .particle: return magenta
        case .harmony: return violet
        case .space: return cyan
        case .master: return amber
        }
    }

    /// Cinematic top light for each screen (the light that falls on the panel and the dial caps).
    static func light(for section: ISSection) -> Color {
        switch section {
        case .source: return Color(red: 1.00, green: 0.62, blue: 0.30)    // warm sunrise amber
        case .bands: return Color(red: 0.30, green: 0.95, blue: 0.72)     // aurora green
        case .chop: return Color(red: 0.38, green: 0.76, blue: 1.00)      // ice blue
        case .particle: return Color(red: 1.00, green: 0.42, blue: 0.76)  // nebula rose
        case .harmony: return Color(red: 0.64, green: 0.50, blue: 1.00)   // violet
        case .space: return Color(red: 0.32, green: 0.56, blue: 1.00)     // deep cobalt
        case .master: return Color(red: 1.00, green: 0.80, blue: 0.55)
        }
    }

    static func label(_ size: CGFloat) -> Font { .system(size: max(7.5, size), weight: .semibold, design: .rounded) }
    static func lcd(_ size: CGFloat) -> Font { .system(size: size, weight: .medium, design: .monospaced) }
}

/// Brushed-metal style panel background with subtle screws in the corners.
struct PanelBackground: View {
    var corner: CGFloat = 10
    var screws = true
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: corner, style: .continuous)
                .fill(LinearGradient(colors: [Theme.panelTop, Theme.panelBottom], startPoint: .top, endPoint: .bottom))
            RoundedRectangle(cornerRadius: corner, style: .continuous)
                .fill(LinearGradient(colors: [Color.white.opacity(0.035), .clear, Color.white.opacity(0.02), .clear],
                                     startPoint: .leading, endPoint: .trailing))
            RoundedRectangle(cornerRadius: corner, style: .continuous)
                .strokeBorder(Theme.panelEdge, lineWidth: 1)
            if screws {
                GeometryReader { g in
                    let i: CGFloat = 7
                    ForEach(0..<4, id: \.self) { n in
                        ScrewHead()
                            .frame(width: 7, height: 7)
                            .position(x: n % 2 == 0 ? i : g.size.width - i, y: n < 2 ? i : g.size.height - i)
                    }
                }
            }
        }
    }
}

struct ScrewHead: View {
    var body: some View {
        ZStack {
            Circle().fill(RadialGradient(colors: [Color(white: 0.55), Color(white: 0.22)], center: .topLeading, startRadius: 0, endRadius: 6))
            Rectangle().fill(Color.black.opacity(0.55)).frame(height: 1).rotationEffect(.degrees(35))
        }
    }
}

/// Recessed area (for the display and LCD windows).
struct InsetWell: View {
    var corner: CGFloat = 8
    var body: some View {
        RoundedRectangle(cornerRadius: corner, style: .continuous)
            .fill(Theme.inset)
            .overlay(RoundedRectangle(cornerRadius: corner, style: .continuous)
                .strokeBorder(LinearGradient(colors: [Color.black.opacity(0.8), Color.white.opacity(0.08)], startPoint: .top, endPoint: .bottom), lineWidth: 1))
    }
}

// MARK: - Screen light environment

private struct ScreenLightKey: EnvironmentKey { static let defaultValue = Theme.light(for: .source) }
extension EnvironmentValues {
    /// Colour of the current screen's top light; dials and dots pick it up.
    var screenLight: Color {
        get { self[ScreenLightKey.self] }
        set { self[ScreenLightKey.self] = newValue }
    }
}

/// Top-down cinematic light cone over the panel, tinted per screen.
struct ScreenLighting: View {
    var color: Color
    var body: some View {
        GeometryReader { g in
            ZStack {
                // key light from above
                RadialGradient(colors: [color.opacity(0.30), color.opacity(0.10), .clear],
                               center: UnitPoint(x: 0.5, y: -0.08), startRadius: 0, endRadius: max(g.size.width, g.size.height) * 0.75)
                // soft fall-off toward the floor of the unit
                LinearGradient(colors: [.clear, Color.black.opacity(0.35)], startPoint: UnitPoint(x: 0.5, y: 0.45), endPoint: .bottom)
            }
        }
        .blendMode(.screen)
        .allowsHitTesting(false)
    }
}

/// The user's cosmic artwork, blended into the empty chassis areas (soft light + a touch of screen).
struct CosmicBackdrop: View {
    static let image: UIImage? = UIImage(named: "CosmicBackdrop.jpg", in: Bundle(for: PanelModelAnchor.self), with: nil)
    var body: some View {
        if let img = Self.image {
            GeometryReader { g in
                ZStack {
                    Image(uiImage: img).resizable().scaledToFill()
                        .frame(width: g.size.width, height: g.size.height).clipped()
                        .blendMode(.softLight).opacity(0.5)
                    Image(uiImage: img).resizable().scaledToFill()
                        .frame(width: g.size.width, height: g.size.height).clipped()
                        .blendMode(.screen).opacity(0.05)
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

/// Translucent plate so the backdrop and light show through around the controls.
struct PlateBackground: View {
    var corner: CGFloat = 10
    var body: some View {
        RoundedRectangle(cornerRadius: corner, style: .continuous)
            .fill(LinearGradient(colors: [Color(red: 0.055, green: 0.06, blue: 0.075).opacity(0.55), Color(red: 0.024, green: 0.027, blue: 0.035).opacity(0.72)], startPoint: .top, endPoint: .bottom))
            .overlay(RoundedRectangle(cornerRadius: corner, style: .continuous).strokeBorder(Color.white.opacity(0.07), lineWidth: 1))
    }
}
