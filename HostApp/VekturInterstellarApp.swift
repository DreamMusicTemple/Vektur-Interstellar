import SwiftUI

/// Vektur Interstellar is an AUv3 effect only. This container app has no audio of its own:
/// it installs the plug-in and explains how to load it, with support, website and privacy links.
@main
struct VekturInterstellarApp: App {
    var body: some Scene {
        WindowGroup {
            HomeView().preferredColorScheme(.dark)
        }
    }
}

enum AppLinks {
    static let supportEmail = "DMTcymatics@humanoid.net"
    static let email = URL(string: "mailto:DMTcymatics@humanoid.net?subject=Vektur%20Interstellar")!
    static let website = URL(string: "https://dreammusictemple.github.io/vektur-interstellar.html")!
    static let privacy = URL(string: "https://dreammusictemple.github.io/privacy.html")!
    static let allApps = URL(string: "https://dreammusictemple.github.io/index.html#our-music-apps")!
}

/// Secondary text colour: brighter than the system's secondary label so small text keeps a high contrast
/// ratio on every row background (Apple's accessibility audit flags the system grey at footnote sizes).
private let secondaryText = Color(white: 0.80)

struct HomeView: View {
    private var version: String {
        let v = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
        let n = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1"
        return "Version \(v) (\(n))"
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    VStack(spacing: 12) {
                        Image("Logo")
                            .resizable().scaledToFit()
                            .frame(width: 116, height: 116)
                            .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
                            .shadow(color: .cyan.opacity(0.35), radius: 18)
                            .accessibilityHidden(true)
                        Text("VEKTUR INTERSTELLAR")
                            .font(.system(.title2, design: .rounded, weight: .heavy)).tracking(3)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityAddTraits(.isHeader)
                        Text("Spectral particle ambient effect · AUv3")
                            .font(.subheadline).foregroundStyle(secondaryText)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .listRowBackground(Color.clear)
                }

                Section {
                    Text("Vektur Interstellar is an Audio Unit (AUv3) effect. It runs inside your music app rather than on its own, and it is now installed and ready to use.")
                    Label("GarageBand: track controls › Plug-ins & EQ › Edit › Audio Unit Extensions › Dream Music Temple", systemImage: "music.note")
                    Label("Logic Pro for iPad: plug-in slot › Audio Units › Dream Music Temple", systemImage: "waveform")
                    Label("AUM, Loopy Pro, Cubasis: add an effect to a channel › Audio Unit Extensions", systemImage: "slider.vertical.3")
                    Text("The full user guide, presets and settings are inside the plug-in: tap the gear icon on its panel.")
                        .foregroundStyle(secondaryText)
                } header: {
                    Text("Use it in your music apps")
                }

                Section("Support") {
                    Link(destination: AppLinks.email) {
                        Label(AppLinks.supportEmail, systemImage: "envelope")
                    }
                    .accessibilityLabel("Email support, DMTcymatics at humanoid dot net")
                    .accessibilityHint("Writes an email to Vektur Interstellar support")
                    Link(destination: AppLinks.website) {
                        Label("Website", systemImage: "globe")
                    }
                    Link(destination: AppLinks.privacy) {
                        Label("Privacy Policy", systemImage: "hand.raised")
                    }
                    Text("Vektur Interstellar collects no data. No accounts, no ads, no tracking, and it works fully offline.")
                        .font(.footnote).foregroundStyle(secondaryText)
                }

                Section("More Vektur apps") {
                    ForEach(OtherApp.all) { app in
                        Link(destination: app.url) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(app.name).font(.body.weight(.semibold))
                                Text(app.summary).font(.footnote).foregroundStyle(secondaryText)
                            }
                        }
                    }
                    Link("All Vektur apps", destination: AppLinks.allApps)
                }

                Section {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Created by DMT Cymatics — Dream Music Temple.")
                        Text(version)
                        Text("© 2026 DMT Cymatics / Dream Music Temple. All rights reserved.")
                    }
                    .font(.footnote).foregroundStyle(secondaryText)
                    .textSelection(.enabled)
                }
            }
            .navigationTitle("Vektur Interstellar")
            .navigationBarTitleDisplayMode(.inline)
            // A solid bar: list text scrolling under a see-through bar lowers the title's contrast.
            .toolbarBackground(Color.black, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
        }
        // Brand cyan for links: brighter than the system blue, so links keep a high contrast ratio on the
        // lighter row background iPad uses (Apple's accessibility audit flags the system blue there).
        .tint(Color(red: 0.33, green: 0.82, blue: 1.0))
    }
}

struct OtherApp: Identifiable {
    let name: String
    let summary: String
    let url: URL
    var id: String { name }

    static let all: [OtherApp] = [
        OtherApp(name: "Vektur Vortex", summary: "Hybrid synthesiser with seven engines, deep modulation and the original home of Interstellar.",
                 url: URL(string: "https://dreammusictemple.github.io/index.html#vektur-vortex")!),
        OtherApp(name: "Vektur Drum", summary: "12-track drum synth, FM percussion and breakbeat sampler.",
                 url: URL(string: "https://dreammusictemple.github.io/vektur-drum.html")!),
        OtherApp(name: "Vektur Modular", summary: "Vintage-inspired modular synth with 77 modules.",
                 url: URL(string: "https://dreammusictemple.github.io/vektur-modular.html")!),
        OtherApp(name: "Vektur VJ", summary: "Live visual instrument for iPad that reacts to sound.",
                 url: URL(string: "https://dreammusictemple.github.io/index.html#vektur-vj")!),
    ]
}
