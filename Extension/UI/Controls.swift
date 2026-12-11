import SwiftUI

// MARK: - Knob

/// Bakelite knob lit from above by the screen's light. Its value shows as a 270° ring of dots that grow from
/// pin-pricks to large bright dots as the dial turns clockwise. An LFO-modulated dial shows a small satellite.
/// Drag up/right to increase. Continuous knobs: double-tap resets. Stepped knobs: tap steps to the next value.
struct HardwareKnob: View {
    let model: ParamModel
    var size: CGFloat
    var accent: Color? = nil          // optional override of the screen light
    var label: String? = nil
    @State private var startNorm: Double?
    @Environment(\.screenLight) private var screenLight

    private var isChoice: Bool { model.spec.kind == .choice || model.spec.kind == .integer }
    private var steps: Int { model.spec.isStepped ? Int(model.spec.max - model.spec.min) + 1 : 0 }

    var body: some View {
        let dragging = startNorm != nil
        let light = accent ?? screenLight
        VStack(spacing: size * 0.06) {
            KnobFace(norm: model.normalized, modNorm: model.modValue.map { model.spec.normalized($0) },
                     light: light, size: size, active: dragging, steps: steps)
                .frame(width: size, height: size)
                .contentShape(Circle())
                .gesture(drag)
                .modifier(KnobTaps(model: model, isChoice: isChoice))
            if isChoice {
                LCDReadout(text: model.display, fontSize: max(8, size * 0.15))
                    .frame(width: size * 1.25, height: max(13, size * 0.25))
            }
            Text(dragging && !isChoice ? model.display : (label ?? model.spec.short))
                .font(Theme.label(size * 0.15))
                .tracking(0.6)
                .foregroundStyle(dragging ? light : Theme.engrave)
                .lineLimit(1).minimumScaleFactor(0.6)
                .frame(width: size * 1.35)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(model.spec.name)
        .accessibilityValue(model.display)
        .accessibilityAdjustableAction { dir in
            let d = dir == .increment ? 1 : -1
            if model.spec.isStepped { model.step(d) } else { model.setNormalized(model.normalized + 0.05 * Double(d)) }
        }
    }

    private var drag: some Gesture {
        DragGesture(minimumDistance: 1)
            .onChanged { g in
                if startNorm == nil { startNorm = model.normalized; model.beginGesture() }
                let travel: Double = isChoice ? max(90, Double(steps) * 18) : 220
                let delta = Double(-g.translation.height + g.translation.width * 0.4) / travel
                model.setNormalized((startNorm ?? 0) + delta)
            }
            .onEnded { _ in startNorm = nil; model.endGesture() }
    }
}

private struct KnobTaps: ViewModifier {
    let model: ParamModel
    let isChoice: Bool
    @ViewBuilder
    func body(content: Content) -> some View {
        if isChoice {
            content.onTapGesture { model.beginGesture(); model.step(1); model.endGesture() }
        } else {
            content.onTapGesture(count: 2) { model.reset() }
        }
    }
}

struct KnobFace: View {
    var norm: Double
    var modNorm: Double? = nil
    var light: Color
    var size: CGFloat
    var active: Bool
    var steps: Int

    var body: some View {
        let skirtInset = size * 0.15
        ZStack {
            DotRing(norm: norm, modNorm: modNorm, light: light, active: active, steps: steps, size: size)
            // knurled skirt, top-lit
            Circle()
                .fill(AngularGradient(colors: [Color(white: 0.30), Color(white: 0.11), Color(white: 0.26), Color(white: 0.09), Color(white: 0.30)],
                                      center: .center))
                .overlay(Circle().fill(LinearGradient(colors: [light.opacity(0.38), light.opacity(0.06), .clear],
                                                      startPoint: .top, endPoint: .center)).blendMode(.screen))
                .overlay(Circle().strokeBorder(LinearGradient(colors: [light.opacity(0.75), light.opacity(0.1), .clear],
                                                              startPoint: .top, endPoint: .bottom), lineWidth: max(0.8, size * 0.012)))
                .padding(skirtInset)
                .shadow(color: .black.opacity(0.8), radius: size * 0.07, x: 0, y: size * 0.06)
            // cap with a specular kiss of the screen light
            Circle()
                .fill(RadialGradient(colors: [Color(white: 0.24), Color(white: 0.05)],
                                     center: UnitPoint(x: 0.5, y: 0.18), startRadius: 0, endRadius: size * 0.42))
                .overlay(Ellipse().fill(RadialGradient(colors: [light.opacity(0.45), .clear], center: .center, startRadius: 0, endRadius: size * 0.16))
                    .frame(width: size * 0.34, height: size * 0.14).offset(y: -size * 0.17).blendMode(.screen))
                .padding(skirtInset + size * 0.085)
            // pointer
            Capsule()
                .fill(Color.white.opacity(0.92))
                .frame(width: max(2, size * 0.04), height: size * 0.16)
                .offset(y: -(size * 0.5 - skirtInset - size * 0.12))
                .rotationEffect(.degrees(-135 + 270 * norm))
        }
    }
}

/// Value ring of dots: pin-pricks at the start, growing larger and brighter clockwise, revealed up to the value.
struct DotRing: View {
    var norm: Double
    var modNorm: Double?
    var light: Color
    var active: Bool
    var steps: Int
    var size: CGFloat

    var body: some View {
        Canvas { ctx, sz in
            let n = (steps > 1 && steps <= 16) ? steps : (size < 50 ? 15 : 21)
            let minR = max(0.6, size * 0.011), maxR = max(1.8, size * 0.047)
            let c = CGPoint(x: sz.width / 2, y: sz.height / 2)
            let R = sz.width / 2 - maxR - 0.5
            func point(_ t: Double) -> CGPoint {
                let a = (135 + 270 * t) * .pi / 180
                return CGPoint(x: c.x + R * cos(a), y: c.y + R * sin(a))
            }
            func dot(_ p: CGPoint, _ r: Double) -> Path { Path(ellipseIn: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2)) }
            let pos = norm * Double(n - 1)
            for i in 0..<n {
                let t = n == 1 ? 0 : Double(i) / Double(n - 1)
                let reveal = min(1, max(0, pos - Double(i) + 1))
                let p = point(t)
                // unlit pin-prick
                ctx.fill(dot(p, minR * 0.8), with: .color(.white.opacity(0.13)))
                guard reveal > 0 else { continue }
                let r = minR * 0.8 + (minR + (maxR - minR) * pow(t, 1.15) - minR * 0.8) * reveal
                if active || t > 0.7 {
                    ctx.fill(dot(p, r * 2.1), with: .color(light.opacity(0.10 * reveal * (active ? 1.6 : 1))))
                }
                ctx.fill(dot(p, r), with: .color(light.opacity((0.45 + 0.55 * t) * reveal)))
                ctx.fill(dot(p, r * 0.62), with: .color(.white.opacity(t * 0.75 * reveal)))
            }
            if let m = modNorm {
                let p = point(min(1, max(0, m)))
                ctx.fill(dot(p, maxR * 0.75), with: .color(.white.opacity(0.95)))
                ctx.stroke(dot(p, maxR * 1.25), with: .color(light.opacity(0.9)), lineWidth: 1)
            }
        }
        .allowsHitTesting(false)
    }
}

// MARK: - Fader

/// Vertical fader with a metal cap and an LED level strip. Double-tap resets.
struct HardwareFader: View {
    let model: ParamModel
    var height: CGFloat
    var accent: Color? = nil
    @State private var startNorm: Double?
    @Environment(\.screenLight) private var screenLight

    var body: some View {
        let capH: CGFloat = 16
        let travel = max(1, height - capH)
        let n = model.normalized
        let dragging = startNorm != nil
        let light = accent ?? screenLight
        let modN = model.modValue.map { model.spec.normalized($0) }
        VStack(spacing: 4) {
            ZStack(alignment: .bottom) {
                // slot
                Capsule().fill(Color.black.opacity(0.8)).frame(width: 5)
                    .overlay(Capsule().strokeBorder(Color.white.opacity(0.06), lineWidth: 1))
                // dot column: grows and brightens upward, revealed up to the value
                Canvas { ctx, sz in
                    let count = max(6, Int(sz.height / 14))
                    for i in 0..<count {
                        let t = Double(i) / Double(count - 1)
                        let y = sz.height - capH * 0.5 - t * (sz.height - capH)
                        let lit = t <= n + 0.001
                        let r = lit ? 0.9 + 2.0 * t : 0.7
                        let rect = CGRect(x: sz.width / 2 + 9 - r, y: y - r, width: r * 2, height: r * 2)
                        ctx.fill(Path(ellipseIn: rect), with: .color(lit ? light.opacity(0.45 + 0.55 * t) : .white.opacity(0.12)))
                        if lit { ctx.fill(Path(ellipseIn: rect.insetBy(dx: r * 0.35, dy: r * 0.35)), with: .color(.white.opacity(0.7 * t))) }
                    }
                    if let m = modN {
                        let y = sz.height - capH * 0.5 - m * (sz.height - capH)
                        ctx.stroke(Path(ellipseIn: CGRect(x: sz.width / 2 + 9 - 4, y: y - 4, width: 8, height: 8)), with: .color(.white.opacity(0.9)), lineWidth: 1)
                    }
                }
                .allowsHitTesting(false)
                // cap
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .fill(LinearGradient(colors: [Color(white: 0.62), Color(white: 0.28), Color(white: 0.5)], startPoint: .top, endPoint: .bottom))
                    .overlay(Rectangle().fill(Color.black.opacity(0.7)).frame(height: 1.5))
                    .overlay(RoundedRectangle(cornerRadius: 3, style: .continuous).strokeBorder(LinearGradient(colors: [light.opacity(0.8), .clear], startPoint: .top, endPoint: .bottom), lineWidth: 1))
                    .frame(width: 30, height: capH)
                    .shadow(color: .black.opacity(0.7), radius: 3, y: 2)
                    .offset(y: -CGFloat(n) * travel)
            }
            .frame(width: 36, height: height)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 1)
                    .onChanged { g in
                        if startNorm == nil { startNorm = n; model.beginGesture() }
                        model.setNormalized((startNorm ?? 0) - Double(g.translation.height / travel))
                    }
                    .onEnded { _ in startNorm = nil; model.endGesture() }
            )
            .onTapGesture(count: 2) { model.reset() }
            Text(dragging ? model.display : model.spec.short)
                .font(Theme.label(10)).tracking(0.5)
                .foregroundStyle(dragging ? light : Theme.engrave)
                .lineLimit(1).minimumScaleFactor(0.6)
                .frame(width: 48)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(model.spec.name)
        .accessibilityValue(model.display)
        .accessibilityAdjustableAction { dir in
            model.setNormalized(model.normalized + (dir == .increment ? 0.04 : -0.04))
        }
    }
}

// MARK: - Buttons

/// Rubber push button with an LED. Latching (toggle parameters).
struct LEDButton: View {
    let model: ParamModel
    var size: CGFloat
    var accent: Color? = nil
    var label: String? = nil
    @Environment(\.screenLight) private var screenLight

    var body: some View {
        Button {
            model.beginGesture(); model.toggle(); model.endGesture()
        } label: {
            PadFace(title: label ?? model.spec.short, lit: model.isOn, accent: accent ?? screenLight, size: size)
        }
        .buttonStyle(PressedStyle())
        .accessibilityLabel(model.spec.name)
        .accessibilityValue(model.isOn ? "On" : "Off")
        .accessibilityAddTraits(.isToggle)
    }
}

/// Momentary pad (Capture).
struct MomentaryPad: View {
    var title: String
    var lit: Bool
    var size: CGFloat
    var accent: Color? = nil
    var action: () -> Void
    @Environment(\.screenLight) private var screenLight

    var body: some View {
        Button(action: action) { PadFace(title: title, lit: lit, accent: accent ?? screenLight, size: size) }
            .buttonStyle(PressedStyle())
            .accessibilityLabel(title.capitalized)
    }
}

struct PadFace: View {
    var title: String
    var lit: Bool
    var accent: Color
    var size: CGFloat

    var body: some View {
        VStack(spacing: size * 0.1) {
            Circle()
                .fill(lit ? AnyShapeStyle(RadialGradient(colors: [.white, accent], center: .center, startRadius: 0, endRadius: size * 0.08)) : AnyShapeStyle(Color(white: 0.16)))
                .frame(width: size * 0.14, height: size * 0.14)
                .overlay(Circle().strokeBorder(Color.black.opacity(0.6), lineWidth: 0.8))
            RoundedRectangle(cornerRadius: size * 0.12, style: .continuous)
                .fill(LinearGradient(colors: [Color(white: 0.24), Color(white: 0.11)], startPoint: .top, endPoint: .bottom))
                .overlay(RoundedRectangle(cornerRadius: size * 0.12, style: .continuous)
                    .strokeBorder(LinearGradient(colors: [accent.opacity(lit ? 0.8 : 0.35), Color.white.opacity(0.04)], startPoint: .top, endPoint: .bottom), lineWidth: 1))
                .shadow(color: .black.opacity(0.7), radius: 3, y: 2)
                .frame(width: size * 0.82, height: size * 0.5)
            Text(title)
                .font(Theme.label(size * 0.15)).tracking(0.6)
                .foregroundStyle(lit ? accent : Theme.engrave)
                .lineLimit(1).minimumScaleFactor(0.6)
                .frame(width: size * 1.3)
        }
        .frame(width: size * 1.3)
        .contentShape(Rectangle())
    }
}

struct PressedStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.95 : 1)
            .brightness(configuration.isPressed ? 0.06 : 0)
            .animation(.easeOut(duration: 0.08), value: configuration.isPressed)
    }
}

/// Small header button (preset arrows, save, settings).
struct ChromeButton: View {
    var systemImage: String
    var label: String
    var size: CGFloat = 30
    var tint: Color = Theme.engrave
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: size * 0.42, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: size, height: size)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(LinearGradient(colors: [Color(white: 0.22), Color(white: 0.12)], startPoint: .top, endPoint: .bottom)))
                .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Color.white.opacity(0.08), lineWidth: 1))
        }
        .buttonStyle(PressedStyle())
        .accessibilityLabel(label)
    }
}

// MARK: - LCD

struct LCDReadout: View {
    var text: String
    var fontSize: CGFloat
    var color: Color = Theme.lcdText

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 4, style: .continuous).fill(Theme.lcdBack)
                .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(Color.black, lineWidth: 1))
            Text(text)
                .font(Theme.lcd(fontSize))
                .foregroundStyle(color)
                .shadow(color: color.opacity(0.7), radius: 2.5)
                .lineLimit(1).minimumScaleFactor(0.5)
                .padding(.horizontal, 4)
        }
    }
}
