import AudioToolbox
import AVFoundation
import CoreAudioKit

/// Vektur Interstellar AUv3 effect (type 'aufx').
/// The DSP lives in C++ behind `ISDSPBridge`; this class only describes busses, parameters, presets and state.
public final class InterstellarAudioUnit: AUAudioUnit, @unchecked Sendable {

    let dsp = ISDSPBridge()

    private let inputBus: AUAudioUnitBus
    private let outputBus: AUAudioUnitBus
    private var _inputBusses: AUAudioUnitBusArray!
    private var _outputBusses: AUAudioUnitBusArray!
    private var _parameterTree: AUParameterTree
    private let factoryPresetList: [AUAudioUnitPreset]
    private var _currentPreset: AUAudioUnitPreset?

    static let stateKey = "vi.params"
    static let stateVersionKey = "vi.version"
    static let stateVersion = 1
    static let presetNameKey = "vi.preset.name"
    static let presetNumberKey = "vi.preset.number"
    static let panelTabKey = "vi.ui.tab"

    /// The screen (tab) the panel last showed. Saved with the host project so it reopens where you left it.
    public var panelTab: String?
    /// Called on the main thread after a host restores a saved project, so an open panel can refresh.
    public var onStateRestored: (() -> Void)?

    public override init(componentDescription: AudioComponentDescription,
                         options: AudioComponentInstantiationOptions = []) throws {
        guard let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2) else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(kAudioUnitErr_FormatNotSupported))
        }
        inputBus = try AUAudioUnitBus(format: format)
        outputBus = try AUAudioUnitBus(format: format)
        _parameterTree = InterstellarParameters.makeTree()
        factoryPresetList = ISFactoryPresets.all.enumerated().map { index, preset in
            let p = AUAudioUnitPreset()
            p.number = index
            p.name = preset.name
            return p
        }
        try super.init(componentDescription: componentDescription, options: options)

        inputBus.maximumChannelCount = 2
        outputBus.maximumChannelCount = 2
        _inputBusses = AUAudioUnitBusArray(audioUnit: self, busType: .input, busses: [inputBus])
        _outputBusses = AUAudioUnitBusArray(audioUnit: self, busType: .output, busses: [outputBus])

        let bridge = dsp   // capture the bridge, never self
        _parameterTree.implementorValueObserver = { param, value in
            bridge.setParameter(param.address, value: value)
        }
        _parameterTree.implementorValueProvider = { param in
            bridge.value(forParameter: param.address)
        }
        _parameterTree.implementorStringFromValueCallback = { param, valuePtr in
            guard let p = ISParam(rawValue: param.address) else { return "" }
            let v = valuePtr?.pointee ?? param.value
            return ISParamSpec.spec(p).format(v)
        }
        for spec in ISParamSpec.all { dsp.setParameter(spec.address, value: spec.defaultValue) }

        maximumFramesToRender = 4096
        _currentPreset = factoryPresetList.first   // the defaults are the "First Light" preset
    }

    // MARK: - Busses & parameters

    public override var inputBusses: AUAudioUnitBusArray { _inputBusses }
    public override var outputBusses: AUAudioUnitBusArray { _outputBusses }

    public override var parameterTree: AUParameterTree? {
        get { _parameterTree }
        set { if let t = newValue { _parameterTree = t } }
    }

    /// Mono -> mono, mono -> stereo and stereo -> stereo.
    public override var channelCapabilities: [NSNumber]? { [1, 1, 1, 2, 2, 2] }
    public override var canProcessInPlace: Bool { true }
    public override var latency: TimeInterval { 0 }
    /// The reverb can ring for a long time (and forever when Infinite is on).
    public override var tailTime: TimeInterval { 30 }

    public override var shouldBypassEffect: Bool {
        didSet { dsp.bypass = shouldBypassEffect }
    }

    public func parameter(_ p: ISParam) -> AUParameter? { _parameterTree.parameter(withAddress: p.rawValue) }

    // MARK: - Rendering

    public override func allocateRenderResources() throws {
        try super.allocateRenderResources()
        guard inputBus.format.sampleRate == outputBus.format.sampleRate else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(kAudioUnitErr_FormatNotSupported))
        }
        dsp.allocate(withSampleRate: outputBus.format.sampleRate,
                     inputChannels: inputBus.format.channelCount,
                     outputChannels: outputBus.format.channelCount,
                     maxFrames: maximumFramesToRender)
        dsp.setMusicalContextBlock(musicalContextBlock)
        dsp.setTransportStateBlock(transportStateBlock)
    }

    public override func deallocateRenderResources() {
        dsp.releaseResources()
        super.deallocateRenderResources()
    }

    public override var internalRenderBlock: AUInternalRenderBlock { dsp.makeRenderBlock() }

    // MARK: - View configurations (GarageBand, Logic, AUM...)

    public override func supportedViewConfigurations(_ availableViewConfigurations: [AUAudioUnitViewConfiguration]) -> IndexSet {
        IndexSet(integersIn: 0..<availableViewConfigurations.count)   // the panel adapts to any size
    }
    public override func select(_ viewConfiguration: AUAudioUnitViewConfiguration) {}

    // MARK: - Presets

    public override var factoryPresets: [AUAudioUnitPreset]? { factoryPresetList }
    public override var supportsUserPresets: Bool { true }

    public override var currentPreset: AUAudioUnitPreset? {
        get { _currentPreset }
        set {
            guard let preset = newValue else { _currentPreset = nil; return }
            if preset.number >= 0 {
                guard preset.number < ISFactoryPresets.all.count else { return }
                apply(factory: ISFactoryPresets.all[preset.number])
                _currentPreset = factoryPresetList[preset.number]
            } else if let state = try? presetState(for: preset) {
                fullState = state
                _currentPreset = preset
            }
        }
    }

    public func category(ofFactoryPreset number: Int) -> String {
        ISFactoryPresets.all.indices.contains(number) ? ISFactoryPresets.all[number].category : "User"
    }

    private func apply(factory preset: ISFactoryPreset) {
        for spec in ISParamSpec.all where spec.kind != .momentary {
            parameter(spec.param)?.value = preset.values[spec.param] ?? spec.defaultValue
        }
        // a new preset re-arms Capture so captured-source presets grab fresh audio
        pressCapture()
    }

    /// Momentary capture trigger (also host-automatable as the "Capture" parameter).
    public func pressCapture() {
        guard let p = parameter(.capture) else { return }
        p.value = 1
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { p.value = 0 }
    }

    public func resetToDefaults() {
        for spec in ISParamSpec.all where spec.kind != .momentary { parameter(spec.param)?.value = spec.defaultValue }
        _currentPreset = nil
    }

    // MARK: - State (saved with host projects and user presets)

    /// When set, `fullState` reports these values instead of the live ones. Used to save imported presets as user
    /// presets without applying each one to the sound while it plays.
    var stateOverride: [String: NSNumber]?

    public override var fullState: [String: Any]? {
        get {
            var state = super.fullState ?? [:]
            if let override = stateOverride {
                state[Self.stateKey] = override
            } else {
                var values: [String: NSNumber] = [:]
                for spec in ISParamSpec.all where spec.kind != .momentary {
                    values[spec.identifier] = NSNumber(value: parameter(spec.param)?.value ?? spec.defaultValue)
                }
                state[Self.stateKey] = values
                // Only for host projects (not for user presets saved through stateOverride).
                if let p = _currentPreset {
                    state[Self.presetNameKey] = p.name
                    state[Self.presetNumberKey] = NSNumber(value: p.number)
                }
                if let tab = panelTab { state[Self.panelTabKey] = tab }
            }
            state[Self.stateVersionKey] = Self.stateVersion
            return state
        }
        set {
            guard let state = newValue else { return }
            if let values = state[Self.stateKey] as? [String: Any] {
                // Every parameter is set: values missing from older states fall back to their defaults, so recall
                // never depends on what this instance happened to be set to before.
                for spec in ISParamSpec.all where spec.kind != .momentary {
                    let v = (values[spec.identifier] as? NSNumber)?.floatValue ?? spec.defaultValue
                    parameter(spec.param)?.value = v.isFinite ? min(spec.max, max(spec.min, v)) : spec.defaultValue
                }
            } else {
                super.fullState = state
            }
            // Which preset was loaded and which screen was open. User presets set their own name right after this.
            if let name = state[Self.presetNameKey] as? String, let number = (state[Self.presetNumberKey] as? NSNumber)?.intValue {
                if number >= 0, factoryPresetList.indices.contains(number) {
                    _currentPreset = factoryPresetList[number]
                } else {
                    let p = AUAudioUnitPreset(); p.name = name; p.number = number
                    _currentPreset = p
                }
            } else if state[Self.stateKey] != nil {
                _currentPreset = nil   // an older project without a preset name: show "Init", not a wrong name
            }
            if let tab = state[Self.panelTabKey] as? String { panelTab = tab }
            if let callback = onStateRestored { DispatchQueue.main.async(execute: callback) }
        }
    }

    // MARK: - Visual telemetry

    public func visualSnapshot() -> ISVisualSnapshot { dsp.visualSnapshot() }
}
