import SwiftUI
import UIKit

/// Settings: user guide, visual options, developer & contact info, and the other Vektur apps.
struct SettingsPanel: View {
    @Bindable var model: PanelModel
    @State private var page: Page = .guide

    enum Page: String, CaseIterable, Identifiable {
        case guide = "GUIDE", visuals = "VISUALS", about = "ABOUT", apps = "MORE APPS"
        var id: String { rawValue }
    }

    var body: some View {
        VStack(spacing: 10) {
            OverlayTitle(title: "SETTINGS") { model.overlay = .none }
            HStack(spacing: 4) {
                ForEach(Page.allCases) { p in
                    Button { page = p } label: {
                        Text(p.rawValue).font(.system(size: 10, weight: .bold, design: .rounded)).tracking(1)
                            .foregroundStyle(page == p ? Theme.cyan : Theme.engrave)
                            .frame(maxWidth: .infinity).frame(height: 28)
                            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.white.opacity(page == p ? 0.1 : 0.04)))
                            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(page == p ? Theme.cyan.opacity(0.5) : .clear, lineWidth: 1))
                    }
                    .buttonStyle(PressedStyle())
                    .accessibilityAddTraits(page == p ? .isSelected : [])
                }
            }
            ScrollView {
                Group {
                    switch page {
                    case .guide: UserGuideView()
                    case .visuals: VisualSettingsView(settings: model.visuals)
                    case .about: AboutView(canOpenLinks: model.canOpenLinks)
                    case .apps: MoreAppsView(canOpenLinks: model.canOpenLinks)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.bottom, 12)
            }
        }
        .padding(16)
    }
}

// MARK: - Shared bits

private struct Card<Content: View>: View {
    var title: String
    var accent: Color = Theme.cyan
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title.uppercased()).font(Theme.label(10.5)).tracking(1.8).foregroundStyle(accent)
            content
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.white.opacity(0.04)))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.white.opacity(0.06), lineWidth: 1))
    }
}

private struct GuideText: View {
    var text: String
    init(_ t: String) { text = t }
    var body: some View {
        Text(text).font(.system(size: 13)).foregroundStyle(.white.opacity(0.82)).fixedSize(horizontal: false, vertical: true)
    }
}

/// A link row with Copy (extensions can't open URLs from inside a host; the container app has the tappable links).
private struct LinkRow: View {
    var title: String
    var value: String
    var url: URL?
    var canOpenLinks: Bool
    @State private var copied = false
    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.caption2).foregroundStyle(Theme.engraveDim)
                Text(value).font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.cyan).textSelection(.enabled)
            }
            Spacer()
            if canOpenLinks, let url {
                Link(destination: url) { Image(systemName: "arrow.up.right.square").foregroundStyle(Theme.cyan) }
                    .accessibilityLabel("Open \(title)")
            }
            Button {
                UIPasteboard.general.string = value
                copied = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { copied = false }
            } label: {
                Image(systemName: copied ? "checkmark" : "doc.on.doc").foregroundStyle(copied ? Theme.green : Theme.engrave)
            }
            .accessibilityLabel("Copy \(title)")
        }
    }
}

// MARK: - Guide

private struct UserGuideView: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Card(title: "What Interstellar does") {
                GuideText("Interstellar turns any sound into a slowly evolving ambient pad. It listens to the incoming audio, chops it into segments, analyses each moment into six frequency bands, then releases pitched \"particles\" that are snapped to the detected key. Tuned resonators and a shimmering stereo reverb finish the sound. Put it on a synth, vocal, guitar or drum bus as an insert effect.")
            }
            Card(title: "Getting started", accent: Theme.amber) {
                GuideText("1. Load Vektur Interstellar as an audio effect (GarageBand: Plug-ins & EQ › Audio Unit Extensions; AUM: tap + on a channel's effects slot; Logic Pro: Plug-ins › Audio Units).\n2. Pick a preset with the arrows or tap the preset display to browse.\n3. Play. Give it a few seconds - the pad builds from what you have just played.\n4. Turn MIX down to blend the dry signal back in.")
            }
            Card(title: "Source", accent: Theme.amber) {
                GuideText("LIVE keeps a rolling buffer of the last few seconds (SPAN). CAPTURE records a fixed slice (CAP LEN) when you press CAPTURE (also on preset load) and loops it forever. FREEZE stops the live buffer so the pad holds while you play something else on top.")
            }
            Card(title: "Bands", accent: Theme.green) {
                GuideText("TONAL focuses on pitched content and ignores noise. The six faders (Sub, Low, Low-Mid, High-Mid, High, Air) weight how much each band feeds the pad and how likely particles are born there. Pull a band to the bottom to remove it.")
            }
            Card(title: "Chop") {
                GuideText("SEGMENTS splits the source into up to 16 slices that are visited in ORDER (forward, reverse, random, walk, ping-pong). Each slice lasts TIME, or a musical DIVISION when SYNC is on (follows the host tempo). STRETCH slows the playhead through a slice (up to 50x) and BLOOM smears the spectrum over time. EVOLVE adds slow, random variation to everything; DRIFT adds gentle detune and wander.")
            }
            Card(title: "Particles", accent: Theme.magenta) {
                GuideText("DENSITY sets how many particles are alive, LIFE how long each lasts. UP ST / DOWN ST set the largest jump in semitones and UP % / DOWN % how often a particle is pitched up or down - jumps are snapped to the key. BODY is the un-pitched bed underneath, PARTICLE the level of the particles and SPREAD their stereo width.")
            }
            Card(title: "Harmony", accent: Theme.violet) {
                GuideText("SNAP chooses how particle pitches are quantised: to the key's scale, to fifths and octaves, or free. SCALE and KEY are detected automatically (Auto) or can be set by hand - the detected key shows top-left of the display. RESONATE blends tuned resonators that ring at the notes of the current segment, the key's chord, or stacked fifths (TUNED). RING sets how long they sustain and STRUM sweeps them in time with the segments.")
            }
            Card(title: "Space") {
                GuideText("SPACE blends the reverb. SIZE, DECAY, PRE-DLY, DAMP and MOD shape it, WIDTH spreads the stereo image and SHIMMER adds octave-up sparkle. INFINITE freezes the reverb tail forever - play over it.")
            }
            Card(title: "Master", accent: Theme.amber) {
                GuideText("CHARACTER morphs the tone: Clean › Shimmer › Dark › Choir › Glass. MIX is dry/wet, LEVEL is the output gain. QUALITY trades CPU for detail: Eco (lightest, 10 particles), Normal, Lush (36 particles, finest spectrum).")
            }
            Card(title: "LFOs", accent: Theme.violet) {
                GuideText("Every screen has two LFOs of its own. Pick a dial from that screen in the destination menu and the LFO moves it - the dial shows a small satellite dot riding along with the modulation. SYNC locks the LFO to your host's tempo and bars (LENGTH from 1/4 note up to 64 bars); FREE runs in Hz, from very slow drifts of several minutes up to 10 Hz. DEPTH is bipolar: negative depth inverts the movement. Shapes: Sine, Triangle, Ramp Up, Ramp Down, Square, Random (stepped) and Drift (smooth random). Tap the orbit display to change shape.")
            }
            Card(title: "Preset banks", accent: Theme.green) {
                GuideText("Open the preset browser and use EXPORT to save the current preset, your user presets, or everything as a .vibank file - save it to Files or share it by AirDrop, Messages or Mail. IMPORT adds every preset in a bank to your User presets; names that already exist get a number. Banks also open in the browser demo.")
            }
            Card(title: "The display", accent: Theme.cyan) {
                GuideText("Every particle you hear is drawn as a comet flying out of the central star - pitched-up particles glow cyan to violet, pitched-down amber to red. Each planet is a segment; the lit planet is the one playing. Nebula colours follow CHARACTER and the detected key. Higher DECAY, SPACE, SHIMMER and INFINITE push the visuals into feedback trails, bloom, colour drift and chromatic aberration. Tap the display to expand it.")
            }
            Card(title: "Tips", accent: Theme.green) {
                GuideText("• Double-tap a knob or fader to reset it. Tap a stepped knob to move to its next value.\n• Every control can be automated from your host.\n• Presets save everything except the momentary Capture button.\n• CPU tight? Switch QUALITY to Eco and turn visuals to standard quality in Visuals.")
            }
        }
    }
}

// MARK: - Visuals

private struct VisualSettingsView: View {
    @Bindable var settings: VisualSettings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Card(title: "Display") {
                Toggle("Animations (turn off to save CPU and battery)", isOn: $settings.enabled).tint(Theme.cyan)
                Toggle("High quality (sharper, more GPU)", isOn: $settings.highQuality).tint(Theme.cyan)
                Toggle("Show key, segment and tempo readouts", isOn: $settings.showHUD).tint(Theme.cyan)
                Picker("Frame rate", selection: $settings.fps) {
                    Text("30 fps").tag(30); Text("60 fps").tag(60); Text("120 fps").tag(120)
                }
                .pickerStyle(.segmented)
                GuideText("To save battery the display runs at 30 fps in standard quality while Low Power Mode is on or the device is hot, and it stops while the plug-in window is closed or your music app is in the background. The sound is never affected.")
            }
            Card(title: "Psychedelic intensity", accent: Theme.magenta) {
                Slider(value: $settings.intensity, in: 0...1.5).tint(Theme.magenta)
                GuideText("How far feedback trails, bloom, hue drift and chromatic aberration go when DECAY, SPACE, SHIMMER or INFINITE are high. \(Int(settings.intensity * 100))%")
            }
            Card(title: "Comfort", accent: Theme.amber) {
                Toggle("Calm visuals", isOn: $settings.calm).tint(Theme.amber)
                GuideText("Slows colour cycling and limits flashing and trails. Turned on automatically while Reduce Motion is enabled in iOS Settings\(reduceMotion ? " (currently on)" : "").")
                GuideText("Photosensitivity warning: at high settings the display produces moving, colour-cycling and flashing patterns. If you are sensitive to flashing light, use Calm visuals or switch the visuals off.")
            }
        }
        .font(.system(size: 13))
        .foregroundStyle(.white.opacity(0.88))
    }
}

// MARK: - About

private struct AboutView: View {
    var canOpenLinks: Bool
    private var version: String {
        let b = Bundle(for: PanelModelAnchor.self)
        let v = b.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
        let n = b.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1"
        return "\(v) (\(n))"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Card(title: "Vektur Interstellar") {
                GuideText("Spectral particle ambient effect - AUv3 for iPhone and iPad.")
                Text("Version \(version)").font(.caption).foregroundStyle(Theme.engraveDim)
            }
            Card(title: "Developer", accent: Theme.amber) {
                GuideText("Dream Music Temple")
                GuideText("Sound design and presets: DMT Cymatics")
                GuideText("Interstellar began life as an FX stage in the Vektur Vortex synthesiser and is now available as its own plug-in.")
            }
            Card(title: "Contact & support", accent: Theme.green) {
                LinkRow(title: "Email", value: "DMTcymatics@humanoid.net", url: URL(string: "mailto:DMTcymatics@humanoid.net?subject=Vektur%20Interstellar"), canOpenLinks: canOpenLinks)
                LinkRow(title: "Website", value: "dreammusictemple.github.io/vektur-interstellar.html", url: URL(string: "https://dreammusictemple.github.io/vektur-interstellar.html"), canOpenLinks: canOpenLinks)
                LinkRow(title: "Privacy Policy", value: "dreammusictemple.github.io/privacy.html", url: URL(string: "https://dreammusictemple.github.io/privacy.html"), canOpenLinks: canOpenLinks)
                GuideText("Bug reports are easiest to fix if you include your device, iOS version, host app and the preset you were using.")
            }
            Card(title: "Privacy", accent: Theme.violet) {
                GuideText("Vektur Interstellar collects no data. No accounts, no ads, no tracking, and it works fully offline. Audio is processed on your device only.")
                GuideText("Full policy: dreammusictemple.github.io/privacy.html")
            }
        }
    }
}

/// Class used to find the extension's bundle.
final class PanelModelAnchor {}

// MARK: - More apps

private struct MoreAppsView: View {
    var canOpenLinks: Bool

    struct AppInfo: Identifiable {
        let id = UUID()
        let name: String
        let status: String
        let summary: String
        let accent: Color
        let link: String?
    }

    private let apps: [AppInfo] = [
        AppInfo(name: "Vektur Vortex", status: "Hybrid synthesiser · AUv3",
                summary: "Seven synth engines, deep modulation, a full studio FX chain and audio-reactive visuals - the original home of Interstellar.",
                accent: Theme.cyan, link: "https://dreammusictemple.github.io/index.html#vektur-vortex"),
        AppInfo(name: "Vektur Drum", status: "12-track drum synth · AUv3",
                summary: "Hybrid drum synth, FM percussion and breakbeat sampler with song generation, BREAK LAB slicing, A/B morph and X/Y pads.",
                accent: Theme.amber, link: "https://dreammusictemple.github.io/vektur-drum.html"),
        AppInfo(name: "Vektur Modular", status: "Modular synthesiser · AUv3",
                summary: "Vintage-inspired modular synth with 77 modules, 500+ patch points and 700 factory presets.",
                accent: Theme.green, link: "https://dreammusictemple.github.io/vektur-modular.html"),
        AppInfo(name: "Vektur VJ", status: "Live visual instrument · iPad · AUv3",
                summary: "Build generators, video, camera and code into scenes and play them in time with music, with everything reacting to sound.",
                accent: Theme.magenta, link: "https://dreammusictemple.github.io/index.html#vektur-vj"),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(apps) { app in
                Card(title: app.name, accent: app.accent) {
                    Text(app.status.uppercased()).font(Theme.label(9)).tracking(1.2).foregroundStyle(Theme.engraveDim)
                    GuideText(app.summary)
                    if let link = app.link {
                        LinkRow(title: "More info", value: link.replacingOccurrences(of: "https://", with: ""), url: URL(string: link), canOpenLinks: canOpenLinks)
                    }
                }
            }
            Text("All apps by Dream Music Temple.").font(.caption).foregroundStyle(Theme.engraveDim)
        }
    }
}
