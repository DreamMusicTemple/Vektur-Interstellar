import SwiftUI

/// Root view of the plug-in.
/// Compact hardware layout that adapts from a small AUM window to a full-screen iPad.
struct InterstellarPanel: View {
    @Bindable var model: PanelModel

    var body: some View {
        GeometryReader { geo in
            let s = geo.size
            let wide = s.width > s.height * 1.25
            let pad: CGFloat = s.width < 420 ? 6 : 10
            ZStack {
                Color.black.ignoresSafeArea()
                PanelBackground(corner: 0, screws: true).ignoresSafeArea()
                CosmicBackdrop().ignoresSafeArea()
                ScreenLighting(color: Theme.light(for: model.tab)).ignoresSafeArea()
                    .animation(.easeInOut(duration: 0.6), value: model.tab)
                VStack(spacing: pad * 0.7) {
                    HeaderBar(model: model, compact: s.width < 520)
                        .frame(height: s.width < 520 ? 66 : (s.height < 380 ? 30 : 38))
                    if wide {
                        HStack(spacing: pad) {
                            DisplayWindow(model: model)
                                .frame(width: model.visualsExpanded ? nil : s.width * 0.42)
                            if !model.visualsExpanded { ControlsColumn(model: model, spacing: pad) }
                        }
                    } else {
                        DisplayWindow(model: model)
                            .frame(height: model.visualsExpanded ? nil : max(110, s.height * 0.3))
                        if !model.visualsExpanded { ControlsColumn(model: model, spacing: pad) }
                    }
                }
                .padding(pad)
                .padding(.horizontal, pad * 0.5)
                OverlayHost(model: model)
            }
            .environment(\.screenLight, Theme.light(for: model.tab))
        }
        .preferredColorScheme(.dark)
        .animation(.spring(response: 0.35, dampingFraction: 0.85), value: model.visualsExpanded)
    }
}

// MARK: - Header

private struct HeaderBar: View {
    @Bindable var model: PanelModel
    var compact: Bool

    var body: some View {
        if compact {
            // phone width: wordmark + settings on top, preset bar underneath
            VStack(spacing: 6) {
                HStack { wordmark; Spacer(); settingsButtons }
                HStack(spacing: 6) { presetBar }
            }
        } else {
            HStack(spacing: 8) { wordmark; Spacer(minLength: 4); presetBar; settingsButtons }
        }
    }

    private var wordmark: some View {
            VStack(alignment: .leading, spacing: 0) {
                Text("VEKTUR").font(.system(size: compact ? 8 : 9, weight: .heavy, design: .rounded)).tracking(4)
                    .foregroundStyle(Theme.cyan)
                Text("INTERSTELLAR").font(.system(size: compact ? 12 : 15, weight: .light, design: .rounded)).tracking(compact ? 2 : 3.5)
                    .foregroundStyle(Theme.engrave)
            }
            .fixedSize()
            .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var presetBar: some View {
            ChromeButton(systemImage: "chevron.left", label: "Previous preset", size: compact ? 26 : 30) { model.stepPreset(-1) }
            Button { model.overlay = .presets } label: {
                LCDReadout(text: "\(model.presetCategory.uppercased()) · \(model.presetName.uppercased())", fontSize: compact ? 10 : 12)
                    .frame(maxWidth: compact ? .infinity : 260)
                    .frame(height: compact ? 26 : 30)
            }
            .buttonStyle(PressedStyle())
            .accessibilityLabel("Preset \(model.presetName). Opens the preset browser")
            ChromeButton(systemImage: "chevron.right", label: "Next preset", size: compact ? 26 : 30) { model.stepPreset(1) }
    }

    @ViewBuilder private var settingsButtons: some View {
            ChromeButton(systemImage: "square.and.arrow.down", label: "Save preset", size: compact ? 26 : 30) { model.overlay = .savePreset }
            ChromeButton(systemImage: "gearshape.fill", label: "Settings and user guide", size: compact ? 26 : 30, tint: Theme.cyan) { model.overlay = .settings }
    }
}

// MARK: - Display

private struct DisplayWindow: View {
    @Bindable var model: PanelModel

    var body: some View {
        ZStack {
            InsetWell(corner: 10)
            CosmosView(model: model, active: model.visuals.enabled && model.isVisible)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .padding(3)
            if !model.visuals.enabled {
                Text("ANIMATIONS OFF").font(Theme.lcd(11)).tracking(2).foregroundStyle(Theme.engraveDim)
            }
            if model.visuals.showHUD { DisplayHUD(model: model).padding(10) }
        }
        .contentShape(Rectangle())
        .onTapGesture { model.visualsExpanded.toggle() }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Space display")
        .accessibilityHint("Double-tap to expand or shrink the visuals")
    }
}

private struct DisplayHUD: View {
    let model: PanelModel

    var body: some View {
        VStack {
            HStack(alignment: .top) {
                Text("KEY  \(model.keyText)")
                    .font(Theme.lcd(10)).foregroundStyle(Theme.lcdText.opacity(0.85))
                    .shadow(color: Theme.lcdText.opacity(0.6), radius: 3)
                Spacer()
                SegmentLEDs(count: model.segments, active: model.segIndex)
            }
            Spacer()
            HStack(alignment: .bottom) {
                ChromaBars(values: model.chroma, root: model.keyRoot)
                    .frame(width: 96, height: 22)
                Spacer()
                Text("\(Int(model.bpm.rounded())) BPM")
                    .font(Theme.lcd(9)).foregroundStyle(Theme.engrave.opacity(0.8))
            }
        }
        .allowsHitTesting(false)
    }
}

private struct SegmentLEDs: View {
    var count: Int
    var active: Int
    var body: some View {
        HStack(spacing: 3) {
            ForEach(0..<max(1, min(16, count)), id: \.self) { i in
                Capsule().fill(i == active ? Theme.green : Color.white.opacity(0.18))
                    .frame(width: 7, height: 4)
                    .shadow(color: i == active ? Theme.green : .clear, radius: 3)
            }
        }
    }
}

private struct ChromaBars: View {
    var values: [Float]
    var root: Int
    var body: some View {
        let mx = max(1e-6, values.max() ?? 1)
        HStack(alignment: .bottom, spacing: 2) {
            ForEach(0..<12, id: \.self) { i in
                let v = CGFloat(values.indices.contains(i) ? values[i] / mx : 0)
                Rectangle().fill(i == root ? Theme.amber : Theme.cyan.opacity(0.55))
                    .frame(height: max(1, v * 22))
            }
        }
    }
}

// MARK: - Controls column (tabs + section + master strip)

private struct ControlsColumn: View {
    @Bindable var model: PanelModel
    var spacing: CGFloat

    var body: some View {
        GeometryReader { g in
            let masterH = min(130, max(78, g.size.height * 0.3))
            let tabH: CGFloat = g.size.height < 300 ? 26 : 32
            VStack(spacing: spacing * 0.7) {
                TabStrip(model: model).frame(height: tabH)
                ZStack {
                    PlateBackground()
                    GeometryReader { sg in
                        let lfoH = min(112, max(66, sg.size.height * 0.34))
                        VStack(spacing: 6) {
                            SectionView(model: model, section: model.tab)
                            LFOBar(model: model, section: model.tab)
                                .frame(height: lfoH)
                                .padding(.horizontal, 4)
                                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.black.opacity(0.25)))
                        }
                    }
                    .padding(6)
                }
                .frame(maxHeight: .infinity)
                ZStack {
                    PlateBackground()
                    MasterStrip(model: model).padding(.horizontal, 6).padding(.vertical, 4)
                }
                .frame(height: masterH)
            }
        }
    }
}

private struct TabStrip: View {
    @Bindable var model: PanelModel
    var body: some View {
        HStack(spacing: 4) {
            ForEach(ISSection.tabs) { tab in
                let on = model.tab == tab
                let accent = Theme.accent(for: tab)
                Button { model.tab = tab } label: {
                    VStack(spacing: 2) {
                        Capsule().fill(on ? accent : Color.white.opacity(0.1)).frame(height: 2.5)
                            .shadow(color: on ? accent : .clear, radius: 3)
                        Text(tab.title)
                            .font(.system(size: 9.5, weight: .bold, design: .rounded)).tracking(0.8)
                            .foregroundStyle(on ? accent : Theme.engrave)
                            .lineLimit(1).minimumScaleFactor(0.55)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(LinearGradient(colors: [Color(white: on ? 0.2 : 0.17), Color(white: 0.09)], startPoint: .top, endPoint: .bottom)))
                            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .strokeBorder(on ? accent.opacity(0.5) : Color.white.opacity(0.06), lineWidth: 1))
                    }
                }
                .buttonStyle(PressedStyle())
                .accessibilityLabel("\(tab.title.capitalized) controls")
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
    }
}

// MARK: - Sections

enum PanelItem: Hashable {
    case knob(ISParam)
    case toggle(ISParam, String? = nil)
    case capture
}

private struct SectionView: View {
    let model: PanelModel
    let section: ISSection

    var body: some View {
        let accent = Theme.accent(for: section)
        switch section {
        case .bands:
            BandsSection(model: model, accent: accent)
        default:
            ControlGrid(model: model, items: Self.items(for: section), accent: accent)
        }
    }

    static func items(for s: ISSection) -> [PanelItem] {
        switch s {
        case .source: return [.knob(.source), .toggle(.freeze), .capture, .knob(.captureLen), .knob(.span)]
        case .chop: return [.knob(.segments), .toggle(.segSync), .knob(.segDiv), .knob(.segTime), .knob(.segOrder),
                            .knob(.stretch), .knob(.bloom), .knob(.evolve), .knob(.drift)]
        case .particle: return [.knob(.density), .knob(.life), .knob(.body), .knob(.pitchUp), .knob(.upProb),
                                .knob(.particles), .knob(.pitchDown), .knob(.downProb), .knob(.spread)]
        case .harmony: return [.knob(.snap), .knob(.scale), .knob(.key), .knob(.resTune),
                               .knob(.resonance), .knob(.ring), .knob(.strum)]
        case .space: return [.knob(.space), .knob(.size), .knob(.decay), .knob(.predelay), .knob(.damp),
                             .knob(.revMod), .knob(.width), .knob(.shimmer), .toggle(.revFreeze, "INFINITE")]
        case .bands, .master: return []
        }
    }
}

/// Lays out knobs / buttons in the grid that gives the biggest controls for the space available.
struct ControlGrid: View {
    let model: PanelModel
    let items: [PanelItem]
    let accent: Color
    var maxKnob: CGFloat = 84

    var body: some View {
        GeometryReader { g in
            let (cols, k) = Self.layout(count: items.count, in: g.size, maxKnob: maxKnob)
            let rows = Int((Double(items.count) / Double(cols)).rounded(.up))
            VStack(spacing: 0) {
                ForEach(0..<rows, id: \.self) { r in
                    HStack(spacing: 0) {
                        ForEach(0..<cols, id: \.self) { c in
                            let i = r * cols + c
                            Group {
                                if i < items.count { PanelCell(model: model, item: items[i], size: k, accent: accent) }
                                else { Color.clear }
                            }
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                    }
                }
            }
        }
    }

    static func layout(count n: Int, in s: CGSize, maxKnob: CGFloat) -> (Int, CGFloat) {
        guard n > 0, s.width > 0, s.height > 0 else { return (1, 40) }
        var best = (1, CGFloat(0))
        for cols in 1...n {
            let rows = CGFloat((Double(n) / Double(cols)).rounded(.up))
            let k = min(s.width / CGFloat(cols) / 1.45, s.height / rows / 1.85, maxKnob)
            if k >= best.1 - 0.5 { best = (cols, k) }   // ties favour wider rows
        }
        return (best.0, max(28, best.1))
    }
}

private struct PanelCell: View {
    let model: PanelModel
    let item: PanelItem
    let size: CGFloat
    let accent: Color

    var body: some View {
        switch item {
        case .knob(let p):
            HardwareKnob(model: model.model(p), size: size, accent: accent)
                .opacity(isDimmed(p) ? 0.4 : 1)
        case .toggle(let p, let label):
            LEDButton(model: model.model(p), size: size, accent: accent, label: label)
        case .capture:
            MomentaryPad(title: "CAPTURE", lit: model.captureFlash, size: size) { model.capture() }
                .opacity(model.value(.source) >= 0.5 ? 1 : 0.55)
        }
    }

    /// Controls that have no effect in the current mode are dimmed (still usable).
    private func isDimmed(_ p: ISParam) -> Bool {
        let capture = model.value(.source) >= 0.5
        let sync = model.value(.segSync) >= 0.5
        switch p {
        case .captureLen: return !capture
        case .span: return capture
        case .segDiv: return !sync
        case .segTime: return sync
        default: return false
        }
    }
}

private struct BandsSection: View {
    let model: PanelModel
    let accent: Color

    var body: some View {
        GeometryReader { g in
            let knob = min(78, g.size.width / 8.5, g.size.height * 0.5)
            let faderH = max(60, g.size.height - 26)
            HStack(alignment: .center, spacing: 0) {
                HardwareKnob(model: model.model(.tonal), size: knob, accent: accent)
                    .frame(maxWidth: .infinity)
                ForEach([ISParam.band1, .band2, .band3, .band4, .band5, .band6], id: \.self) { p in
                    HardwareFader(model: model.model(p), height: faderH, accent: accent)
                        .frame(maxWidth: .infinity)
                }
            }
            .frame(maxHeight: .infinity)
        }
    }
}

// MARK: - Master strip

private struct MasterStrip: View {
    let model: PanelModel

    var body: some View {
        GeometryReader { g in
            let k = min(74, g.size.width / 6 / 1.45, g.size.height / 1.9)
            HStack(spacing: 0) {
                MomentaryPad(title: "CAPTURE", lit: model.captureFlash, size: k) { model.capture() }
                    .frame(maxWidth: .infinity)
                LEDButton(model: model.model(.freeze), size: k)
                    .frame(maxWidth: .infinity)
                HardwareKnob(model: model.model(.character), size: k, label: model.characterName)
                    .frame(maxWidth: .infinity)
                HardwareKnob(model: model.model(.mix), size: k)
                    .frame(maxWidth: .infinity)
                HardwareKnob(model: model.model(.level), size: k)
                    .frame(maxWidth: .infinity)
                HardwareKnob(model: model.model(.quality), size: k)
                    .frame(maxWidth: .infinity)
            }
            .frame(maxHeight: .infinity)
        }
    }
}
