import XCTest
import AVFoundation
import AudioToolbox

// Simulator tests for the Vektur Interstellar audio unit. The extension's sources are compiled into this bundle,
// so the AU is created in-process exactly as a host would get it, and its render block is driven directly.
// Lines starting with "VI-RESULT" are collected by CI (tools/ci/test_report.py) into the run's annotations.

private func fourCC(_ s: String) -> FourCharCode { s.utf8.reduce(0) { ($0 << 8) | FourCharCode($1) } }

private let componentDescription = AudioComponentDescription(
    componentType: kAudioUnitType_Effect, componentSubType: fourCC("vIst"), componentManufacturer: fourCC("Dmtp"),
    componentFlags: 0, componentFlagsMask: 0)

private func report(_ s: String) { print("VI-RESULT \(s)") }

/// CPU time of the calling thread in microseconds. Unlike wall-clock time it ignores moments when the
/// (shared, virtual) test machine runs something else, so it shows what the render itself costs.
private func threadCPUus() -> Double {
    var t = timespec(); clock_gettime(CLOCK_THREAD_CPUTIME_ID, &t)
    return Double(t.tv_sec) * 1e6 + Double(t.tv_nsec) / 1e3
}

/// Spins the run loop until `condition` holds or `timeout` passes (for state iOS updates asynchronously).
private func waitUntil(_ timeout: TimeInterval, _ condition: () -> Bool) -> Bool {
    let end = Date().addingTimeInterval(timeout)
    while !condition() && Date() < end { RunLoop.current.run(until: Date().addingTimeInterval(0.05)) }
    return condition()
}

/// Drives an InterstellarAudioUnit like a host does: set formats, allocate, then call the render block
/// with a pull-input block that supplies a deterministic test signal.
private final class Harness {
    let au: InterstellarAudioUnit
    let sampleRate: Double
    let maxFrames: AUAudioFrameCount
    let outChannels: Int
    private var sampleTime: Double = 0
    private var n = 0                    // input sample counter
    private var noise: UInt32 = 22222
    private let outMem: [UnsafeMutablePointer<Float>]
    private let outABL: UnsafeMutableAudioBufferListPointer
    var inputGain: Float = 0.3
    var silentInput = false
    /// The last block's input (left channel), for bypass checks.
    private(set) var lastInput: [Float] = []

    init(sampleRate: Double = 48_000, maxFrames: AUAudioFrameCount = 512, inChannels: UInt32 = 2, outChannels: UInt32 = 2,
         au existing: InterstellarAudioUnit? = nil) throws {
        au = try existing ?? InterstellarAudioUnit(componentDescription: componentDescription, options: [])
        self.sampleRate = sampleRate
        self.maxFrames = maxFrames
        self.outChannels = Int(outChannels)
        let inFmt = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: inChannels)!
        let outFmt = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: outChannels)!
        try au.inputBusses[0].setFormat(inFmt)
        try au.outputBusses[0].setFormat(outFmt)
        au.maximumFramesToRender = maxFrames
        try au.allocateRenderResources()
        outMem = (0..<Int(outChannels)).map { _ in
            let p = UnsafeMutablePointer<Float>.allocate(capacity: Int(maxFrames)); p.initialize(repeating: 0, count: Int(maxFrames)); return p }
        outABL = AudioBufferList.allocate(maximumBuffers: Int(outChannels))
        lastInput = [Float](repeating: 0, count: Int(maxFrames))
    }

    deinit {
        au.deallocateRenderResources()
        free(outABL.unsafeMutablePointer)
        outMem.forEach { $0.deallocate() }
    }

    private func inputSample(_ ch: Int) -> Float {
        if silentInput { return 0 }
        let t = Double(n) / sampleRate
        // A soft A-minor chord with a little noise: tonal enough for key detection, busy enough for every band.
        var v = sin(2 * .pi * 220 * t) + 0.7 * sin(2 * .pi * 261.63 * t) + 0.6 * sin(2 * .pi * 329.63 * t)
        v += 0.25 * sin(2 * .pi * 55 * t + Double(ch))
        noise = noise &* 1_664_525 &+ 1_013_904_223
        v += 0.05 * (Double(noise >> 8) / Double(1 << 24) - 0.5)
        let env = 0.6 + 0.4 * sin(2 * .pi * 0.25 * t)                  // slow swell so the analysis keeps moving
        return Float(v * env / 2.6) * inputGain
    }

    struct Stats {
        var peak: Float = 0; var sumSq: Double = 0; var count = 0; var finite = true
        var totalUs: Double = 0                 // thread CPU time of all callbacks
        var callbackUs: [Double] = []           // thread CPU time per callback (measured part)
        var rms: Float { count > 0 ? Float((sumSq / Double(count)).squareRoot()) : 0 }
        var worstCallbackUs: Double { callbackUs.max() ?? 0 }
        func percentile(_ p: Double) -> Double {
            guard !callbackUs.isEmpty else { return 0 }
            let sorted = callbackUs.sorted(); return sorted[min(sorted.count - 1, Int(Double(sorted.count) * p))]
        }
    }

    /// Renders `seconds` of audio in blocks of `frames` (or random sizes up to maxFrames when `frames` is nil).
    @discardableResult
    func render(seconds: Double, frames: AUAudioFrameCount? = nil, measureFrom: Double = 0,
                eachBlock: ((Int) -> Void)? = nil) -> (Stats, AUAudioUnitStatus) {
        var stats = Stats()
        let renderBlock = au.internalRenderBlock
        let total = Int(seconds * sampleRate), skip = Int(measureFrom * sampleRate)
        var done = 0, block = 0
        var rng: UInt32 = 12345
        while done < total {
            var count: AUAudioFrameCount
            if let frames { count = frames } else { rng = rng &* 1_103_515_245 &+ 12345; count = 1 + (rng >> 8) % maxFrames }
            count = min(count, AUAudioFrameCount(total - done))
            eachBlock?(block)
            for c in 0..<outChannels {
                outABL[c].mNumberChannels = 1
                outABL[c].mDataByteSize = count * 4
                outABL[c].mData = UnsafeMutableRawPointer(outMem[c])
            }
            let start = n
            let pull: AURenderPullInputBlock = { [unowned self] _, _, frameCount, _, abl in
                let list = UnsafeMutableAudioBufferListPointer(abl)
                for i in 0..<Int(frameCount) {
                    self.n = start + i
                    for (ch, buf) in list.enumerated() {
                        let s = self.inputSample(ch)
                        buf.mData!.assumingMemoryBound(to: Float.self)[i] = s
                        if ch == 0 { self.lastInput[i] = s }
                    }
                }
                self.n = start + Int(frameCount)
                return noErr
            }
            var flags = AudioUnitRenderActionFlags()
            var ts = AudioTimeStamp()
            ts.mSampleTime = sampleTime
            ts.mFlags = .sampleTimeValid
            let t0 = threadCPUus()
            let status = renderBlock(&flags, &ts, count, 0, outABL.unsafeMutablePointer, nil, pull)
            let us = threadCPUus() - t0
            if status != noErr { return (stats, status) }
            stats.totalUs += us
            if done >= skip {
                stats.callbackUs.append(us)
                for c in 0..<outChannels {
                    let p = outABL[c].mData!.assumingMemoryBound(to: Float.self)
                    for i in 0..<Int(count) {
                        let v = p[i]
                        if !v.isFinite { stats.finite = false; continue }
                        stats.peak = max(stats.peak, abs(v)); stats.sumSq += Double(v * v); stats.count += 1
                    }
                }
            }
            sampleTime += Double(count); done += Int(count); block += 1
        }
        return (stats, noErr)
    }

    func output(_ ch: Int, _ i: Int) -> Float { outMem[ch][i] }
}

final class InterstellarAUTests: XCTestCase {

    private func makeAU() throws -> InterstellarAudioUnit {
        try InterstellarAudioUnit(componentDescription: componentDescription, options: [])
    }

    // MARK: - Basics

    func testAudioUnitDescribesItselfToHosts() throws {
        let au = try makeAU()
        XCTAssertEqual(au.parameterTree?.allParameters.count, ISParamSpec.all.count)
        XCTAssertEqual(au.factoryPresets?.count, ISFactoryPresets.all.count)
        XCTAssertEqual(ISFactoryPresets.all.count, 24)
        XCTAssertTrue(au.supportsUserPresets)
        XCTAssertEqual(au.channelCapabilities?.map(\.intValue), [1, 1, 1, 2, 2, 2])
        XCTAssertEqual(au.currentPreset?.name, "First Light")
        XCTAssertEqual(au.latency, 0)
        XCTAssertGreaterThan(au.tailTime, 0)
        // Every parameter's identifier is unique (hosts key automation on it) and its default is in range.
        XCTAssertEqual(Set(ISParamSpec.all.map(\.identifier)).count, ISParamSpec.all.count)
        for spec in ISParamSpec.all {
            XCTAssertTrue(spec.min <= spec.defaultValue && spec.defaultValue <= spec.max, spec.identifier)
            XCTAssertEqual(au.parameter(spec.param)?.value ?? .nan, spec.defaultValue, accuracy: 1e-6, spec.identifier)
        }
        report("basics: \(ISParamSpec.all.count) parameters, \(ISFactoryPresets.all.count) factory presets")
    }

    // MARK: - Rendering

    func testEveryFactoryPresetRendersCleanly() throws {
        let h = try Harness(sampleRate: 48_000, maxFrames: 256)
        var lines: [String] = [], silent: [String] = [], loudest: Float = 0
        for (i, preset) in (h.au.factoryPresets ?? []).enumerated() {
            h.au.currentPreset = preset
            XCTAssertEqual(h.au.currentPreset?.name, ISFactoryPresets.all[i].name)
            let (s, status) = h.render(seconds: 4, frames: 256, measureFrom: 1)
            XCTAssertEqual(status, noErr, preset.name)
            XCTAssertTrue(s.finite, "\(preset.name) produced NaN or Inf")
            XCTAssertLessThan(s.peak, 4, "\(preset.name) peaks at \(s.peak)")
            if s.rms < 1e-4 { silent.append(preset.name) }
            loudest = max(loudest, s.peak)
            lines.append(String(format: "%@ rms %.3f peak %.2f", preset.name, s.rms, s.peak))
        }
        XCTAssertLessThanOrEqual(silent.count, 2, "Silent presets with a steady input: \(silent)")
        report("presets: 24 rendered at 48 kHz / 256, all finite, loudest peak \(String(format: "%.2f", loudest)), near-silent: \(silent.isEmpty ? "none" : silent.joined(separator: ", "))")
        print(lines.joined(separator: "\n"))
    }

    func testSampleRatesBufferSizesAndLayouts() throws {
        let cases: [(Double, AUAudioFrameCount?, UInt32, UInt32, AUAudioFrameCount)] = [
            (44_100, 64, 2, 2, 4096), (48_000, 128, 2, 2, 4096), (48_000, 4096, 2, 2, 4096), (88_200, 333, 2, 2, 1024),
            (96_000, 32, 2, 2, 1024), (96_000, nil, 2, 2, 1024), (48_000, nil, 1, 2, 2048), (48_000, 256, 1, 1, 512),
            (22_050, 17, 2, 2, 256), (192_000, 512, 2, 2, 512)]
        for (sr, frames, inCh, outCh, maxFrames) in cases {
            let h = try Harness(sampleRate: sr, maxFrames: maxFrames, inChannels: inCh, outChannels: outCh)
            h.au.currentPreset = h.au.factoryPresets?[2]        // Event Horizon: long stretch and big reverb
            let (s, status) = h.render(seconds: 2, frames: frames)
            let label = "\(Int(sr)) Hz, \(frames.map(String.init) ?? "random") frames, \(inCh)->\(outCh)"
            XCTAssertEqual(status, noErr, label)
            XCTAssertTrue(s.finite, label)
            XCTAssertLessThan(s.peak, 4, label)
        }
        report("formats: 22.05-192 kHz, 17-4096 frame blocks, random block sizes, mono->mono, mono->stereo, stereo: all clean")
    }

    func testRejectsOversizedBlocksAndRecovers() throws {
        let h = try Harness(sampleRate: 48_000, maxFrames: 256)
        XCTAssertEqual(h.render(seconds: 0.1, frames: 512).1, kAudioUnitErr_TooManyFramesToProcess)
        XCTAssertEqual(h.render(seconds: 0.5, frames: 256).1, noErr)
    }

    func testAutomationOfEveryParameterStaysClean() throws {
        let h = try Harness(sampleRate: 48_000, maxFrames: 128)
        var rng: UInt64 = 0x9E37_79B9_7F4A_7C15
        func next() -> Float { rng ^= rng << 13; rng ^= rng >> 7; rng ^= rng << 17; return Float(rng % 10_000) / 10_000 }
        let specs = ISParamSpec.all.filter { $0.kind != .momentary }
        let (s, status) = h.render(seconds: 8, frames: 128) { block in
            guard block % 8 == 0 else { return }
            for _ in 0..<6 {                                     // six random parameter jumps every ~21 ms
                let spec = specs[Int(next() * Float(specs.count)) % specs.count]
                h.au.parameter(spec.param)?.value = spec.min + (spec.max - spec.min) * next()
            }
        }
        XCTAssertEqual(status, noErr)
        XCTAssertTrue(s.finite)
        XCTAssertLessThan(s.peak, 8)
        report(String(format: "automation: random jumps on all %d parameters for 8 s, clean (peak %.2f)", specs.count, s.peak))
    }

    func testBypassPassesTheInputThrough() throws {
        let h = try Harness(sampleRate: 48_000, maxFrames: 256)
        h.render(seconds: 1, frames: 256)
        h.au.shouldBypassEffect = true
        h.render(seconds: 0.1, frames: 256)                     // 10 ms crossfade
        h.render(seconds: 256 / 48_000, frames: 256)
        var worst: Float = 0
        for i in 0..<256 { worst = max(worst, abs(h.output(0, i) - h.lastInput[i])) }
        XCTAssertLessThan(worst, 1e-5, "bypassed output differs from the input by \(worst)")
        h.au.shouldBypassEffect = false
        XCTAssertTrue(h.render(seconds: 1, frames: 256).0.finite)
    }

    func testSilenceAfterAudioDecaysWithoutDenormalSlowdown() throws {
        let h = try Harness(sampleRate: 48_000, maxFrames: 256)
        h.au.currentPreset = h.au.factoryPresets?[5]           // Dead Star Drone: longest decay
        let loud = h.render(seconds: 3, frames: 256).0
        h.silentInput = true
        let tail = h.render(seconds: 40, frames: 256, measureFrom: 35).0
        XCTAssertTrue(tail.finite)
        let perBlockLoud = loud.totalUs / (3 * 48_000 / 256), perBlockTail = tail.totalUs / (40 * 48_000 / 256)
        XCTAssertLessThan(perBlockTail, perBlockLoud * 3 + 50, "render got slower in silence (denormals?)")
        report(String(format: "tail: after 40 s of silence level %.1e, %.0f us/block vs %.0f us/block with audio", tail.rms, perBlockTail, perBlockLoud))
    }

    // MARK: - Saving (host projects)

    func testProjectStateRestoresSoundPresetAndScreen() throws {
        let a = try makeAU()
        a.currentPreset = a.factoryPresets?[3]                  // Glass Cathedral
        a.panelTab = ISSection.harmony.rawValue
        let state = try XCTUnwrap(a.fullState)
        let b = try makeAU()
        XCTAssertEqual(b.currentPreset?.name, "First Light")
        b.fullState = state
        for spec in ISParamSpec.all where spec.kind != .momentary {
            XCTAssertEqual(b.parameter(spec.param)?.value ?? .nan, a.parameter(spec.param)?.value ?? .nan, accuracy: 1e-6, spec.identifier)
        }
        XCTAssertEqual(b.currentPreset?.name, "Glass Cathedral")
        XCTAssertEqual(b.currentPreset?.number, 3)
        XCTAssertEqual(b.panelTab, ISSection.harmony.rawValue)

        // The same through a property-list round trip, as hosts store it in project files.
        let data = try PropertyListSerialization.data(fromPropertyList: state, format: .binary, options: 0)
        let decoded = try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        let c = try makeAU()
        c.fullState = decoded
        XCTAssertEqual(c.currentPreset?.name, "Glass Cathedral")
        XCTAssertEqual(c.parameter(.decay)?.value ?? .nan, a.parameter(.decay)?.value ?? .nan, accuracy: 1e-6)
        report("project state: values, preset name and open screen survive a save and reload (\(data.count) bytes)")
    }

    func testOlderProjectWithoutPresetNameShowsInit() throws {
        let a = try makeAU()
        var state = try XCTUnwrap(a.fullState)
        state.removeValue(forKey: InterstellarAudioUnit.presetNameKey)
        state.removeValue(forKey: InterstellarAudioUnit.presetNumberKey)
        let b = try makeAU()
        b.fullState = state
        XCTAssertNil(b.currentPreset)
    }

    func testDamagedStateIsClampedAndStillRenders() throws {
        let au = try makeAU()
        var values: [String: NSNumber] = [:]
        for spec in ISParamSpec.all { values[spec.identifier] = NSNumber(value: Float.nan) }
        values[ISParamSpec.spec(.stretch).identifier] = NSNumber(value: 1e9)
        values[ISParamSpec.spec(.level).identifier] = NSNumber(value: -1e9)
        au.fullState = [InterstellarAudioUnit.stateKey: values, InterstellarAudioUnit.presetNameKey: "Broken", InterstellarAudioUnit.presetNumberKey: NSNumber(value: 999)]
        for spec in ISParamSpec.all where spec.kind != .momentary {
            let v = au.parameter(spec.param)?.value ?? .nan
            XCTAssertTrue(v.isFinite && v >= spec.min && v <= spec.max, "\(spec.identifier) = \(v)")
        }
        let h = try Harness(au: au)
        XCTAssertTrue(h.render(seconds: 2, frames: 256).0.finite)
    }

    // MARK: - Preset banks (.vibank)

    func testBankEncodeDecodeAndLegacyName() throws {
        let entry = ISPresetBank.Entry(name: "Test", category: "Pad", values: [ISParamSpec.spec(.decay).identifier: 0.42])
        let bank = ISPresetBank(name: "Unit Bank", author: "CI", created: Date(timeIntervalSince1970: 1_700_000_000), presets: [entry])
        let data = try bank.encoded()
        let back = try ISPresetBank.decode(data)
        XCTAssertEqual(back.name, "Unit Bank")
        XCTAssertEqual(back.presets.first?.values[ISParamSpec.spec(.decay).identifier] ?? .nan, 0.42, accuracy: 1e-6)

        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        legacy["format"] = "VectaInterstellarBank"
        XCTAssertNoThrow(try ISPresetBank.decode(JSONSerialization.data(withJSONObject: legacy)))
        legacy["format"] = "SomethingElse"
        XCTAssertThrowsError(try ISPresetBank.decode(JSONSerialization.data(withJSONObject: legacy)))
        legacy["format"] = "VekturInterstellarBank"; legacy["version"] = 2
        XCTAssertThrowsError(try ISPresetBank.decode(JSONSerialization.data(withJSONObject: legacy)))
        XCTAssertThrowsError(try ISPresetBank.decode(Data("not json".utf8)))
    }

    @MainActor
    func testExportAllAndImportBankAsUserPresets() throws {
        // User presets are stored per registered component, so register it in-process as a host would find it.
        AUAudioUnit.registerSubclass(InterstellarAudioUnit.self, as: componentDescription,
                                     name: "Dream Music Temple: Vektur Interstellar", version: 0x10000)
        let au = try makeAU()
        let model = PanelModel(audioUnit: au, canOpenLinks: false)
        let all = model.makeBank(.all)
        XCTAssertGreaterThanOrEqual(all.presets.count, 24)
        XCTAssertEqual(all.presets.first?.name, "First Light")
        let url = try XCTUnwrap(model.bankFileURL(all))
        XCTAssertEqual(url.pathExtension, "vibank")
        let reread = try ISPresetBank.decode(Data(contentsOf: url))
        XCTAssertEqual(reread.presets.count, all.presets.count)

        // Import two presets. The live sound must not change while importing.
        let before = au.parameter(.decay)?.value
        let small = ISPresetBank(name: "CI", author: nil, created: nil, presets: Array(reread.presets.prefix(2)).map {
            var e = $0; e.name = "CI Import \(e.name)"; return e })
        let imported = model.importBank(small)
        defer { for p in au.userPresets where p.name.hasPrefix("CI Import") { try? au.deleteUserPreset(p) } }
        XCTAssertEqual(au.parameter(.decay)?.value, before)
        if imported == 0 { throw XCTSkip("User-preset storage is not available to unhosted tests on this simulator") }
        XCTAssertEqual(imported, 2)
        // iOS updates userPresets asynchronously; the panel's list must follow it (key-value observing).
        let appeared = waitUntil(5) { model.userPresets.contains { $0.name == "CI Import First Light" } }
        if !appeared && au.userPresets.isEmpty {
            report("banks: exported \(all.presets.count) presets and re-read the file; user-preset storage is not available to unhosted tests (check on device)")
            throw XCTSkip("User-preset storage is not available to unhosted tests on this simulator; saveUserPreset returned without error")
        }
        XCTAssertTrue(appeared, "imported presets did not appear in the panel's list; userPresets: \(au.userPresets.map(\.name))")
        let saved = try XCTUnwrap(au.userPresets.first { $0.name == "CI Import First Light" })
        au.currentPreset = saved
        XCTAssertEqual(au.currentPreset?.name, "CI Import First Light")
        XCTAssertEqual(au.parameter(.decay)?.value ?? .nan, ISFactoryPresets.all[0].values[.decay] ?? .nan, accuracy: 1e-6)
        report("banks: exported \(all.presets.count) presets to .vibank, re-imported 2 as user presets without touching the live sound")
    }

    // MARK: - Performance

    func testRenderCostPerPreset() throws {
        // Real-time budget: a 128-frame block at 48 kHz must finish within 2.67 ms. Report the cost on this machine.
        let h = try Harness(sampleRate: 48_000, maxFrames: 128)
        let deadline = 128.0 / 48_000 * 1_000_000
        var all = Harness.Stats(), sumCPU = 0.0, worstPreset = "", worstMax = 0.0
        var slowByPreset: [String: Int] = [:]
        for preset in h.au.factoryPresets ?? [] {
            h.au.currentPreset = preset
            let s = h.render(seconds: 3, frames: 128, measureFrom: 0.5).0
            sumCPU += s.totalUs / (3 * 1_000_000) * 100
            all.callbackUs += s.callbackUs
            let slow = s.callbackUs.filter { $0 > deadline * 0.5 }.count
            if slow > 0 { slowByPreset[preset.name] = slow }
            if s.worstCallbackUs > worstMax { worstMax = s.worstCallbackUs; worstPreset = preset.name }
        }
        let p99 = all.percentile(0.99), p999 = all.percentile(0.999)
        let slowList = slowByPreset.sorted { $0.value > $1.value }.prefix(6).map { "\($0.key) \($0.value)" }.joined(separator: ", ")
        report(String(format: "render cost (simulator, CPU time, 48 kHz / 128, %d blocks): mean %.1f%% of real time; p99 %.0f us (%.0f%% of the %.0f us deadline), p99.9 %.0f us; worst %.0f us (%@); blocks over half the deadline: %@",
                      all.callbackUs.count, sumCPU / 24, p99, p99 / deadline * 100, deadline, p999, worstMax, worstPreset, slowList.isEmpty ? "none" : slowList))
        // The p99 is the stable figure on a shared CI machine; single worst blocks there include the virtual machine
        // being paused by its host. Device worst cases are measured with Instruments (Time Profiler) on hardware.
        XCTAssertLessThan(p99, deadline * 0.5, "1% of blocks use more than half the real-time budget")
        XCTAssertLessThan(sumCPU / 24, 50, "average render cost is too high for real time")
    }

    func testRenderPerformanceMetric() throws {
        let h = try Harness(sampleRate: 48_000, maxFrames: 256)
        h.au.currentPreset = h.au.factoryPresets?.first { $0.name == "Light Years" } ?? h.au.factoryPresets?.first
        h.render(seconds: 1, frames: 256)
        let options = XCTMeasureOptions(); options.iterationCount = 5
        measure(metrics: [XCTClockMetric(), XCTMemoryMetric()], options: options) {
            h.render(seconds: 10, frames: 256)
        }
    }
}
