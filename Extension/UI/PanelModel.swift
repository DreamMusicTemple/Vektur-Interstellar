import SwiftUI
import AudioToolbox
import Observation

/// One parameter as seen by the panel. Each control observes only its own model, so dragging one knob
/// never redraws the others.
@Observable
final class ParamModel {
    let spec: ISParamSpec
    var value: AUValue
    /// Live modulated value while an LFO is routed here (nil otherwise).
    var modValue: AUValue?
    @ObservationIgnored weak var parameter: AUParameter?
    @ObservationIgnored var token: AUParameterObserverToken?
    @ObservationIgnored private(set) var isTouching = false

    init(spec: ISParamSpec, parameter: AUParameter?) {
        self.spec = spec
        self.parameter = parameter
        self.value = parameter?.value ?? spec.defaultValue
    }

    var normalized: Double { spec.normalized(value) }
    var display: String { spec.format(value) }
    var isOn: Bool { value >= 0.5 }

    /// Set from the panel. Sends touch / release events so hosts (Logic, GarageBand, AUM) can record automation.
    func set(_ v: AUValue) {
        let c = Swift.min(spec.max, Swift.max(spec.min, spec.isStepped ? v.rounded() : v))
        guard c != value else { return }
        value = c
        parameter?.setValue(c, originator: token, atHostTime: 0, eventType: .value)
    }
    func setNormalized(_ n: Double) { set(spec.value(fromNormalized: n)) }

    func beginGesture() {
        isTouching = true
        parameter?.setValue(value, originator: token, atHostTime: 0, eventType: .touch)
    }
    func endGesture() {
        isTouching = false
        parameter?.setValue(value, originator: token, atHostTime: 0, eventType: .release)
    }
    func reset() {
        beginGesture(); set(spec.defaultValue); endGesture()
    }
    func toggle() { set(isOn ? 0 : 1) }
    func step(_ delta: Int) {
        var v = value + AUValue(delta)
        if spec.kind == .choice, v > spec.max { v = spec.min }          // choices wrap around
        if spec.kind == .choice, v < spec.min { v = spec.max }
        set(v)
    }
}

/// Visual preferences, stored in the extension's own UserDefaults (shared by every instance of the effect).
@Observable
final class VisualSettings {
    private let d = UserDefaults.standard
    var enabled: Bool { didSet { d.set(enabled, forKey: "vi.vis.enabled") } }
    var highQuality: Bool { didSet { d.set(highQuality, forKey: "vi.vis.hq") } }
    var fps: Int { didSet { d.set(fps, forKey: "vi.vis.fps") } }
    var intensity: Double { didSet { d.set(intensity, forKey: "vi.vis.intensity") } }
    var calm: Bool { didSet { d.set(calm, forKey: "vi.vis.calm") } }
    var showHUD: Bool { didSet { d.set(showHUD, forKey: "vi.vis.hud") } }

    init() {
        d.register(defaults: ["vi.vis.enabled": true, "vi.vis.hq": true, "vi.vis.fps": 60,
                              "vi.vis.intensity": 1.0, "vi.vis.calm": false, "vi.vis.hud": true])
        enabled = d.bool(forKey: "vi.vis.enabled")
        highQuality = d.bool(forKey: "vi.vis.hq")
        fps = d.integer(forKey: "vi.vis.fps")
        intensity = d.double(forKey: "vi.vis.intensity")
        calm = d.bool(forKey: "vi.vis.calm")
        showHUD = d.bool(forKey: "vi.vis.hud")
    }
}

enum PanelOverlay: Equatable { case none, presets, savePreset, settings }

/// Everything the panel needs: the AU, a model per parameter, preset state and readouts.
@Observable
final class PanelModel {
    @ObservationIgnored let audioUnit: InterstellarAudioUnit
    @ObservationIgnored private var observerToken: AUParameterObserverToken?
    @ObservationIgnored private var readoutTimer: Timer?
    @ObservationIgnored private(set) var params: [ISParam: ParamModel] = [:]

    var tab: ISSection = .source { didSet { audioUnit.panelTab = tab.rawValue } }
    var overlay: PanelOverlay = .none
    var visualsExpanded = false
    var presetName: String = "First Light"
    var presetCategory: String = "Pad"
    var presetIsUser = false
    var userPresets: [AUAudioUnitPreset] = []
    var lastError: String?

    // Readouts (refreshed ~12 times a second; the Metal view polls the engine directly at full frame rate)
    var keyText = "LISTENING"
    var keyRoot = -1
    var segIndex = 0
    var segments = 4
    var bpm: Float = 120
    var outLevel: Float = 0
    var chroma: [Float] = Array(repeating: 0, count: 12)
    var captureFlash = false
    /// False while the plug-in window is closed or hidden: timers, the space display and LFO orbits all stop.
    private(set) var isVisible = true
    /// True while the host app is in the background (its window can stay "visible" to us then).
    private(set) var hostInBackground = false
    /// True in Low Power Mode or when the device is hot: the display drops to 30 fps and standard quality.
    private(set) var powerLimited = PanelModel.isPowerLimited()
    @ObservationIgnored private var systemObservers: [NSObjectProtocol] = []
    /// iOS updates `userPresets` a moment after a save, import or delete, so the list follows it by key-value observing.
    @ObservationIgnored private var userPresetsObservation: NSKeyValueObservation?

    /// Whether the space display, LFO orbits and readouts should be running.
    var visualsActive: Bool { visuals.enabled && isVisible && !hostInBackground }
    /// The frame rate the display actually uses.
    var effectiveFPS: Int { powerLimited ? min(visuals.fps, 30) : visuals.fps }
    var effectiveHighQuality: Bool { visuals.highQuality && !powerLimited }

    private static func isPowerLimited() -> Bool {
        let info = ProcessInfo.processInfo
        return info.isLowPowerModeEnabled || info.thermalState == .serious || info.thermalState == .critical
    }

    let visuals = VisualSettings()

    /// Extensions can't open URLs from inside a host, so links offer Copy instead.
    let canOpenLinks: Bool

    init(audioUnit: InterstellarAudioUnit, canOpenLinks: Bool) {
        self.audioUnit = audioUnit
        self.canOpenLinks = canOpenLinks
        for spec in ISParamSpec.all {
            params[spec.param] = ParamModel(spec: spec, parameter: audioUnit.parameter(spec.param))
        }
        observerToken = audioUnit.parameterTree?.token(byAddingParameterObserver: { [weak self] address, value in
            DispatchQueue.main.async {
                guard let self, let p = ISParam(rawValue: address), let m = self.params[p] else { return }
                if m.value != value { m.value = value }
            }
        })
        for m in params.values { m.token = observerToken }
        if let saved = audioUnit.panelTab.flatMap(ISSection.init(rawValue:)) { tab = saved }
        audioUnit.onStateRestored = { [weak self] in
            guard let self else { return }
            self.refreshPresetInfo()
            if let saved = self.audioUnit.panelTab.flatMap(ISSection.init(rawValue:)), saved != self.tab { self.tab = saved }
        }
        refreshPresetInfo()
        reloadUserPresets()
        userPresetsObservation = audioUnit.observe(\.userPresets, options: [.new]) { [weak self] _, _ in
            DispatchQueue.main.async { self?.reloadUserPresets() }
        }
        observeSystem()
        startReadouts()
    }

    /// Called by the view controller as the plug-in window appears / disappears.
    func setVisible(_ visible: Bool) {
        guard visible != isVisible else { return }
        isVisible = visible
        updateReadouts()
    }

    private func updateReadouts() {
        if isVisible && !hostInBackground { startReadouts() } else { readoutTimer?.invalidate(); readoutTimer = nil }
    }

    /// Host app background / foreground, Low Power Mode and thermal state.
    private func observeSystem() {
        let nc = NotificationCenter.default
        let onMain = OperationQueue.main
        systemObservers = [
            nc.addObserver(forName: .NSExtensionHostDidEnterBackground, object: nil, queue: onMain) { [weak self] _ in
                guard let self else { return }
                self.hostInBackground = true; self.updateReadouts()
            },
            nc.addObserver(forName: .NSExtensionHostWillEnterForeground, object: nil, queue: onMain) { [weak self] _ in
                guard let self else { return }
                self.hostInBackground = false; self.updateReadouts()
            },
            nc.addObserver(forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: onMain) { [weak self] _ in
                guard let self else { return }
                let limited = Self.isPowerLimited(); if limited != self.powerLimited { self.powerLimited = limited }
            },
            nc.addObserver(forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: onMain) { [weak self] _ in
                guard let self else { return }
                let limited = Self.isPowerLimited(); if limited != self.powerLimited { self.powerLimited = limited }
            },
        ]
    }

    private func startReadouts() {
        guard readoutTimer == nil else { return }
        let t = Timer(timeInterval: 1.0 / 20.0, repeats: true) { [weak self] _ in self?.refreshReadouts() }
        t.tolerance = 0.01                     // lets iOS coalesce wake-ups
        RunLoop.main.add(t, forMode: .common)
        readoutTimer = t
    }

    deinit {
        readoutTimer?.invalidate()
        systemObservers.forEach { NotificationCenter.default.removeObserver($0) }
        userPresetsObservation?.invalidate()
        if let t = observerToken { audioUnit.parameterTree?.removeParameterObserver(t) }
    }

    func model(_ p: ISParam) -> ParamModel { params[p]! }
    func value(_ p: ISParam) -> Float { params[p]?.value ?? ISParamSpec.spec(p).defaultValue }

    // MARK: readouts
    static let noteNames = ["C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"]

    private func refreshReadouts() {
        let s = audioUnit.visualSnapshot()
        // Observable properties are only written when they change: every write redraws the views that read them.
        let manualKey = value(.key) >= 0.5
        var newKey = "LISTENING", newRoot = -1
        if s.hasKey != 0 || manualKey {
            newRoot = Int(s.root) % 12
            newKey = "\(Self.noteNames[newRoot]) \(s.minor != 0 ? "MINOR" : "MAJOR")\(manualKey ? " ·M" : "")"
        }
        if keyText != newKey { keyText = newKey }
        if keyRoot != newRoot { keyRoot = newRoot }
        if segIndex != Int(s.segIndex) { segIndex = Int(s.segIndex) }
        if segments != Int(s.segments) { segments = Int(s.segments) }
        if bpm != s.bpm { bpm = s.bpm }
        if outLevel != s.outLevel { outLevel = s.outLevel }
        var c = s.chroma
        let newChroma = withUnsafeBytes(of: &c) { Array($0.bindMemory(to: Float.self)) }
        if chroma != newChroma { chroma = newChroma }
        followEngineValues()
        refreshModulation(s)
    }

    /// Keeps the controls in step with host automation, however the host delivers it: render-event automation
    /// reaches the engine directly and may not notify parameter observers. One atomic read per parameter.
    private func followEngineValues() {
        for (p, m) in params where !m.isTouching {
            let v = audioUnit.dsp.value(forParameter: p.rawValue)
            if v != m.value { m.value = v }
        }
    }

    // MARK: LFOs

    /// Field 0...5 = Rate, Sync, Length, Shape, Depth, Destination of LFO `index` (0...11, two per screen).
    func lfoParam(_ index: Int, _ field: Int) -> ParamModel {
        model(ISParam(rawValue: ISLfoTable.firstAddress + AUParameterAddress(index * 6 + field))!)
    }

    /// Live LFO phase and value for the orbit animations (read at display rate).
    func lfoLive(_ index: Int) -> (phase: Float, value: Float) {
        var s = audioUnit.visualSnapshot()
        let ph = withUnsafeBytes(of: &s.lfoPhase) { $0.bindMemory(to: Float.self)[index] }
        let v = withUnsafeBytes(of: &s.lfoValue) { $0.bindMemory(to: Float.self)[index] }
        return (ph, v)
    }

    /// Dials that an LFO is routed to show their live modulated position as a satellite dot.
    private func refreshModulation(_ snap: ISVisualSnapshot) {
        var routed = Set<ISParam>()
        for (si, screen) in ISLfoTable.screens.enumerated() where snap.counter != 0 {   // only once audio has run
            guard let dests = ISLfoTable.destinations[screen] else { continue }
            for n in 0..<2 {
                let dest = Int(lfoParam(si * 2 + n, 5).value.rounded())
                let depth = lfoParam(si * 2 + n, 4).value
                if dest >= 1, dest <= dests.count, depth != 0 { routed.insert(dests[dest - 1]) }
            }
        }
        var s = snap
        let eff = withUnsafeBytes(of: &s.effective) { Array($0.bindMemory(to: Float.self)) }
        for p in ISParam.allCases where p.rawValue < ISLfoTable.firstAddress {
            guard let m = params[p] else { continue }
            if routed.contains(p) {
                let v = eff[Int(p.rawValue)]
                if m.modValue != v { m.modValue = v }
            } else if m.modValue != nil {
                m.modValue = nil
            }
        }
    }

    // MARK: presets
    var factoryPresets: [AUAudioUnitPreset] { audioUnit.factoryPresets ?? [] }

    func refreshPresetInfo() {
        if let p = audioUnit.currentPreset {
            presetName = p.name
            presetIsUser = p.number < 0
            presetCategory = presetIsUser ? "User" : audioUnit.category(ofFactoryPreset: p.number)
        } else {
            presetName = "Init"; presetCategory = "—"; presetIsUser = false
        }
    }

    func load(_ preset: AUAudioUnitPreset) {
        audioUnit.currentPreset = preset
        refreshPresetInfo()
    }

    func stepPreset(_ delta: Int) {
        let all = factoryPresets + userPresets
        guard !all.isEmpty else { return }
        let current = audioUnit.currentPreset
        let idx = all.firstIndex { $0.number == current?.number && $0.name == current?.name } ?? -1
        let next = ((idx + delta) % all.count + all.count) % all.count
        load(all[next])
    }

    func reloadUserPresets() { userPresets = audioUnit.userPresets }

    func saveUserPreset(named name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        // reuse the number of an existing user preset with the same name (overwrite), else a new negative number
        let existing = audioUnit.userPresets.first { $0.name == trimmed }
        let preset = AUAudioUnitPreset()
        preset.name = trimmed
        preset.number = existing?.number ?? -((audioUnit.userPresets.map { abs($0.number) }.max() ?? 0) + 1)
        do {
            try audioUnit.saveUserPreset(preset)
            audioUnit.currentPreset = preset
            reloadUserPresets(); refreshPresetInfo()
        } catch {
            lastError = "Couldn't save the preset (\(error.localizedDescription))."
        }
    }

    func deleteUserPreset(_ preset: AUAudioUnitPreset) {
        do { try audioUnit.deleteUserPreset(preset); reloadUserPresets(); refreshPresetInfo() }
        catch { lastError = "Couldn't delete the preset (\(error.localizedDescription))." }
    }

    func initPatch() { audioUnit.resetToDefaults(); refreshPresetInfo() }

    func capture() {
        audioUnit.pressCapture()
        captureFlash = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in self?.captureFlash = false }
    }

    /// Character morph name for the master LCD.
    var characterName: String {
        let names = ["CLEAN", "SHIMMER", "DARK", "CHOIR", "GLASS"]
        return names[min(4, max(0, Int((value(.character) * 4).rounded())))]
    }
}
