import SwiftUI
import AudioToolbox

/// The two LFOs that belong to one screen, side by side.
struct LFOBar: View {
    let model: PanelModel
    let section: ISSection

    var body: some View {
        GeometryReader { g in
            HStack(spacing: 10) {
                LFOModule(model: model, section: section, number: 1, height: g.size.height)
                Rectangle().fill(Color.white.opacity(0.07)).frame(width: 1).padding(.vertical, 6)
                LFOModule(model: model, section: section, number: 2, height: g.size.height)
            }
        }
    }
}

/// One cosmic LFO: an orbit scope (a moon riding the LFO's waveform around a planet), rate or length,
/// depth, sync, shape and a destination menu listing this screen's dials.
struct LFOModule: View {
    let model: PanelModel
    let section: ISSection
    let number: Int
    var height: CGFloat
    @Environment(\.screenLight) private var light

    private var index: Int { (ISLfoTable.screens.firstIndex(of: section) ?? 0) * 2 + (number - 1) }
    private func p(_ field: Int) -> ParamModel { model.lfoParam(index, field) }

    var body: some View {
        let rate = p(0), sync = p(1), div = p(2), shape = p(3), depth = p(4), dest = p(5)
        let active = dest.value >= 0.5 && abs(depth.value) > 0.001
        let k = max(30, min(height * 0.42, 50))
        HStack(spacing: 8) {
            LFOOrbitScope(model: model, index: index, shape: Int(shape.value.rounded()), active: active, light: light)
                .frame(width: max(44, height - 10), height: max(44, height - 10))
                .onTapGesture { shape.beginGesture(); shape.step(1); shape.endGesture() }
                .accessibilityLabel("LFO \(number) orbit display. Tap to change shape")
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text("LFO \(number)").font(Theme.label(10)).tracking(1.4)
                        .foregroundStyle(active ? light : Theme.engrave)
                    DestinationMenu(model: dest, light: light)
                }
                HStack(alignment: .top, spacing: 4) {
                    if sync.isOn {
                        HardwareKnob(model: div, size: k * 0.8, label: "LENGTH")
                    } else {
                        HardwareKnob(model: rate, size: k, label: rate.display)
                    }
                    HardwareKnob(model: depth, size: k, label: "DEPTH")
                    VStack(spacing: 4) {
                        Button { sync.beginGesture(); sync.toggle(); sync.endGesture() } label: {
                            Text(sync.isOn ? "SYNC" : "FREE")
                                .font(Theme.lcd(9)).foregroundStyle(sync.isOn ? light : Theme.engrave)
                                .frame(width: 48, height: 18)
                                .background(RoundedRectangle(cornerRadius: 4).fill(Theme.lcdBack))
                                .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(sync.isOn ? light.opacity(0.6) : Color.white.opacity(0.08), lineWidth: 1))
                        }
                        .buttonStyle(PressedStyle())
                        .accessibilityLabel(sync.isOn ? "Synced to host tempo. Tap for free-running" : "Free-running. Tap to sync to host tempo")
                        Button { shape.beginGesture(); shape.step(1); shape.endGesture() } label: {
                            LCDReadout(text: shape.display.uppercased(), fontSize: 9)
                                .frame(width: 48, height: 18)
                        }
                        .buttonStyle(PressedStyle())
                        .accessibilityLabel("Shape \(shape.display). Tap for next shape")
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .opacity(active ? 1 : 0.8)
    }
}

/// Destination drop-down: this screen's dials.
struct DestinationMenu: View {
    let model: ParamModel
    var light: Color

    var body: some View {
        let names = model.spec.valueStrings ?? ["None"]
        Menu {
            Picker("Destination", selection: Binding(
                get: { Int(model.value.rounded()) },
                set: { v in model.beginGesture(); model.set(AUValue(v)); model.endGesture() })) {
                ForEach(Array(names.enumerated()), id: \.offset) { i, name in
                    Text(i == 0 ? "None" : name.capitalized).tag(i)
                }
            }
        } label: {
            HStack(spacing: 3) {
                Image(systemName: "arrow.turn.down.right").font(.system(size: 8, weight: .bold))
                Text(model.display.uppercased()).font(Theme.lcd(10)).lineLimit(1)
                Image(systemName: "chevron.down").font(.system(size: 7, weight: .bold))
            }
            .foregroundStyle(model.value >= 0.5 ? Theme.lcdText : Theme.engraveDim)
            .padding(.horizontal, 6).frame(height: 18)
            .background(RoundedRectangle(cornerRadius: 4).fill(Theme.lcdBack))
            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(model.value >= 0.5 ? light.opacity(0.5) : Color.white.opacity(0.08), lineWidth: 1))
        }
        .accessibilityLabel("Destination \(model.display)")
    }
}

/// A moon riding the LFO's waveform (drawn as a starry orbit) around a small planet.
/// Its distance from the planet is the waveform; it glows brighter at the top of each swing.
struct LFOOrbitScope: View {
    let model: PanelModel
    let index: Int
    let shape: Int
    let active: Bool
    let light: Color

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !model.visuals.enabled || !model.isVisible)) { tl in
            Canvas { ctx, sz in
                let t = tl.date.timeIntervalSinceReferenceDate
                let lfo = model.lfoLive(index)
                draw(ctx: &ctx, size: sz, time: t, phase: Double(lfo.phase), value: Double(lfo.value))
            }
        }
        .accessibilityElement()
    }

    private func wave(_ x: Double) -> Double {
        let ph = x - floor(x)
        switch shape {
        case 0: return sin(2 * .pi * ph)
        case 1: return 1 - 4 * abs(ph - 0.5)
        case 2: return 2 * ph - 1
        case 3: return 1 - 2 * ph
        case 4: return ph < 0.5 ? 1 : -1
        case 5: return [0.6, -0.4, 0.9, -0.8, 0.2, -0.1, 0.7, -0.6][min(7, Int(ph * 8))]       // illustrative steps
        default: let a = [0.2, 0.8, -0.3, -0.9, 0.4, 0.9, -0.5, 0.1, 0.2]; let i = min(7, Int(ph * 8)); let f = ph * 8 - Double(i)
            return a[i] + (a[i + 1] - a[i]) * 0.5 * (1 - cos(.pi * f))
        }
    }

    private func draw(ctx: inout GraphicsContext, size: CGSize, time: Double, phase: Double, value: Double) {
        let c = CGPoint(x: size.width / 2, y: size.height / 2)
        let R = min(size.width, size.height) / 2
        let dim = active ? 1.0 : 0.45
        func circle(_ p: CGPoint, _ r: Double) -> Path { Path(ellipseIn: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2)) }
        // deep space disc
        ctx.fill(circle(c, R), with: .radialGradient(Gradient(colors: [Color(red: 0.05, green: 0.06, blue: 0.14), .black]),
                                                     center: c, startRadius: 0, endRadius: R))
        ctx.stroke(circle(c, R - 0.5), with: .linearGradient(Gradient(colors: [light.opacity(0.55), .clear]),
                                                              startPoint: CGPoint(x: c.x, y: c.y - R), endPoint: CGPoint(x: c.x, y: c.y + R)), lineWidth: 1)
        // twinkling background stars
        for i in 0..<16 {
            let h1 = frac(sin(Double(i) * 12.9898) * 43758.5453), h2 = frac(sin(Double(i) * 78.233) * 12345.678)
            let p = CGPoint(x: c.x + (h1 * 2 - 1) * R * 0.8, y: c.y + (h2 * 2 - 1) * R * 0.8)
            let tw = 0.35 + 0.35 * sin(time * (1 + h1 * 2) + Double(i))
            ctx.fill(circle(p, 0.6 + h2 * 0.6), with: .color(.white.opacity(tw * dim)))
        }
        // orbit = waveform wrapped around the planet, drawn as a ring of dust
        func orbit(_ x: Double) -> CGPoint {
            let a = -Double.pi / 2 + 2 * .pi * x
            let r = R * (0.58 + 0.24 * wave(x))
            return CGPoint(x: c.x + r * cos(a), y: c.y + r * sin(a))
        }
        for i in 0..<72 {
            let x = Double(i) / 72
            ctx.fill(circle(orbit(x), 0.7), with: .color(light.opacity(0.35 * dim)))
        }
        // planet
        ctx.fill(circle(c, R * 0.18), with: .radialGradient(Gradient(colors: [light.opacity(0.9), light.opacity(0.25), .black]),
                                                           center: CGPoint(x: c.x, y: c.y - R * 0.07), startRadius: 0, endRadius: R * 0.2))
        var ring = Path(ellipseIn: CGRect(x: c.x - R * 0.3, y: c.y - R * 0.07, width: R * 0.6, height: R * 0.14))
        ring = ring.applying(CGAffineTransform(translationX: -c.x, y: -c.y).concatenating(CGAffineTransform(rotationAngle: -0.35)).concatenating(CGAffineTransform(translationX: c.x, y: c.y)))
        ctx.stroke(ring, with: .color(light.opacity(0.55 * dim)), lineWidth: 0.8)
        // moon with a fading comet trail
        for k in stride(from: 14, through: 1, by: -1) {
            let p = orbit(phase - Double(k) * 0.011)
            ctx.fill(circle(p, R * 0.05 * (1 - Double(k) / 16)), with: .color(light.opacity(0.5 * (1 - Double(k) / 15) * dim)))
        }
        let m = orbit(phase)
        let glow = 0.5 + 0.5 * (value + 1) / 2
        ctx.fill(circle(m, R * 0.2), with: .radialGradient(Gradient(colors: [light.opacity(0.5 * glow * dim), .clear]),
                                                          center: m, startRadius: 0, endRadius: R * 0.2))
        ctx.fill(circle(m, R * (0.06 + 0.03 * glow)), with: .color(.white.opacity((0.6 + 0.4 * glow) * dim)))
    }

    private func frac(_ x: Double) -> Double { x - floor(x) }
}
