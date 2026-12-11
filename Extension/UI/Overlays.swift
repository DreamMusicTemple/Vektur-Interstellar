import SwiftUI
import AudioToolbox

/// In-view overlays (no modal sheets: modal presentation is unreliable inside some AUv3 hosts).
struct OverlayHost: View {
    @Bindable var model: PanelModel

    var body: some View {
        ZStack {
            if model.overlay != .none {
                Color.black.opacity(0.6).ignoresSafeArea()
                    .onTapGesture { model.overlay = .none }
                    .transition(.opacity)
                GeometryReader { g in
                    card
                        .frame(width: min(g.size.width - 16, 620), height: min(g.size.height - 16, model.overlay == .savePreset ? 190 : 640))
                        .position(x: g.size.width / 2, y: g.size.height / 2)
                }
                .transition(.scale(scale: 0.96).combined(with: .opacity))
            }
            if let err = model.lastError {
                VStack {
                    Spacer()
                    Text(err).font(.footnote).foregroundStyle(.white)
                        .padding(10).background(Capsule().fill(Color.red.opacity(0.8)))
                        .onTapGesture { model.lastError = nil }
                        .padding(.bottom, 14)
                }
            }
        }
        .animation(.easeOut(duration: 0.18), value: model.overlay)
    }

    @ViewBuilder private var card: some View {
        ZStack {
            PanelBackground(corner: 14, screws: true)
            switch model.overlay {
            case .presets: PresetBrowser(model: model)
            case .savePreset: SavePresetDialog(model: model)
            case .settings: SettingsPanel(model: model)
            case .none: EmptyView()
            }
        }
        .shadow(color: .black.opacity(0.8), radius: 20)
    }
}

struct OverlayTitle: View {
    var title: String
    var close: () -> Void
    var body: some View {
        HStack {
            Text(title).font(.system(size: 13, weight: .bold, design: .rounded)).tracking(2.5).foregroundStyle(Theme.engrave)
            Spacer()
            ChromeButton(systemImage: "xmark", label: "Close", size: 28, action: close)
        }
    }
}

// MARK: - Presets

struct PresetBrowser: View {
    @Bindable var model: PanelModel
    @State private var exportDoc: BankDocument?
    @State private var showExporter = false
    @State private var showImporter = false
    @State private var shareURL: URL?
    @State private var notice: String?

    var body: some View {
        VStack(spacing: 10) {
            OverlayTitle(title: "PRESETS") { model.overlay = .none }
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    let factory = model.factoryPresets
                    let categories = Array(Set(factory.map { model.audioUnit.category(ofFactoryPreset: $0.number) })).sorted()
                    ForEach(categories, id: \.self) { cat in
                        Text(cat.uppercased()).font(Theme.label(10)).tracking(2).foregroundStyle(Theme.cyan)
                        PresetGrid(presets: factory.filter { model.audioUnit.category(ofFactoryPreset: $0.number) == cat }, model: model, deletable: false)
                    }
                    Text("USER").font(Theme.label(10)).tracking(2).foregroundStyle(Theme.amber)
                    if model.userPresets.isEmpty {
                        Text("No user presets yet. Shape a sound, then tap the save button in the header.")
                            .font(.footnote).foregroundStyle(Theme.engraveDim)
                    } else {
                        PresetGrid(presets: model.userPresets, model: model, deletable: true)
                    }
                    HStack {
                        Button("Init patch") { model.initPatch(); model.overlay = .none }
                            .font(.footnote.weight(.semibold)).foregroundStyle(Theme.engrave)
                        Spacer()
                    }
                    .padding(.top, 4)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            bankBar
        }
        .padding(16)
        .fileExporter(isPresented: $showExporter, document: exportDoc, contentType: .vekturBank,
                      defaultFilename: exportDoc?.bank.name ?? "Interstellar Bank") { result in
            if case .success = result { notice = "Bank saved." }
            if case .failure(let e) = result { notice = "Couldn't save the bank: \(e.localizedDescription)" }
        }
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.vekturBank, .json], allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls):
                var total = 0
                for url in urls {
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    do { total += model.importBank(try ISPresetBank.decode(try Data(contentsOf: url))) }
                    catch { notice = error.localizedDescription }
                }
                if total > 0 { notice = "Imported \(total) preset\(total == 1 ? "" : "s") into User." }
            case .failure(let e): notice = "Couldn't open the file: \(e.localizedDescription)"
            }
        }
    }

    /// Bank sharing: export to Files, share (AirDrop, Messages, Mail) and import.
    private var bankBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1)
            HStack(spacing: 8) {
                Text("BANKS").font(Theme.label(10)).tracking(2).foregroundStyle(Theme.engrave)
                Spacer()
                Button { showImporter = true } label: { Label("Import", systemImage: "square.and.arrow.down.on.square") }
                Menu {
                    ForEach(BankScope.allCases) { scope in
                        Button(scope.rawValue) {
                            let bank = model.makeBank(scope)
                            exportDoc = BankDocument(bank: bank)
                            shareURL = model.bankFileURL(bank)
                            notice = "\(bank.presets.count) preset\(bank.presets.count == 1 ? "" : "s") ready to share."
                        }
                        .disabled(scope == .user && model.userPresets.isEmpty)
                    }
                } label: { Label("Export", systemImage: "square.and.arrow.up") }
            }
            .font(.system(size: 13, weight: .semibold, design: .rounded))
            .foregroundStyle(Theme.cyan)
            if exportDoc != nil {
                HStack(spacing: 10) {
                    Button { showExporter = true } label: { Label("Save to Files", systemImage: "folder") }
                    if let url = shareURL {
                        ShareLink(item: url) { Label("Share…", systemImage: "paperplane") }
                    }
                    Spacer()
                }
                .font(.system(size: 13, weight: .semibold, design: .rounded))
                .foregroundStyle(Theme.lcdText)
            }
            if let notice { Text(notice).font(.caption).foregroundStyle(Theme.engrave) }
        }
    }
}

private struct PresetGrid: View {
    let presets: [AUAudioUnitPreset]
    let model: PanelModel
    let deletable: Bool

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 8)], spacing: 8) {
            ForEach(presets, id: \.self) { p in
                let current = model.audioUnit.currentPreset
                let selected = current?.number == p.number && current?.name == p.name
                Button { model.load(p); model.overlay = .none } label: {
                    HStack {
                        Text(p.name).font(.system(size: 13, weight: .medium, design: .rounded))
                            .foregroundStyle(selected ? Theme.cyan : .white.opacity(0.88))
                            .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 10).frame(height: 34)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.white.opacity(selected ? 0.1 : 0.04)))
                    .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(selected ? Theme.cyan.opacity(0.6) : Color.white.opacity(0.06), lineWidth: 1))
                }
                .buttonStyle(PressedStyle())
                .contextMenu {
                    if deletable {
                        Button(role: .destructive) { model.deleteUserPreset(p) } label: { Label("Delete", systemImage: "trash") }
                    }
                }
            }
        }
    }
}

struct SavePresetDialog: View {
    @Bindable var model: PanelModel
    @State private var name = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 12) {
            OverlayTitle(title: "SAVE PRESET") { model.overlay = .none }
            TextField("Preset name", text: $name)
                .textFieldStyle(.plain)
                .font(Theme.lcd(15)).foregroundStyle(Theme.lcdText)
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 6).fill(Theme.lcdBack))
                .focused($focused)
                .submitLabel(.done)
                .onSubmit(save)
            HStack {
                Text("Saving with an existing user preset's name replaces it.").font(.caption2).foregroundStyle(Theme.engraveDim)
                Spacer()
                Button("Save", action: save)
                    .font(.system(size: 14, weight: .bold, design: .rounded))
                    .foregroundStyle(name.trimmingCharacters(in: .whitespaces).isEmpty ? Theme.engraveDim : Theme.cyan)
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(16)
        .onAppear {
            name = model.presetIsUser ? model.presetName : ""
            focused = true
        }
    }

    private func save() {
        model.saveUserPreset(named: name)
        model.overlay = .none
    }
}
