import AudioToolbox
import Foundation

/// Panel sections (tabs). `master` controls live in the always-visible master strip.
public enum ISSection: String, CaseIterable, Identifiable {
    case source, bands, chop, particle, harmony, space, master
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .source: return "SOURCE"
        case .bands: return "BANDS"
        case .chop: return "CHOP"
        case .particle: return "PARTICLE"
        case .harmony: return "HARMONY"
        case .space: return "SPACE"
        case .master: return "MASTER"
        }
    }
    /// Sections shown as tabs (master is always visible).
    public static var tabs: [ISSection] { [.source, .bands, .chop, .particle, .harmony, .space] }
}

public enum ISParamKind { case continuous, integer, choice, toggle, momentary }
public enum ISDisplay { case percent, bipolarPercent, hertz, seconds, milliseconds, decibels, semitones, multiplier, integer, choice, onOff }

/// Static description of one parameter. The table itself is generated into ParameterSpecs.swift.
public struct ISParamSpec {
    public let param: ISParam
    public let identifier: String
    public let name: String
    public let short: String
    public let section: ISSection
    public let kind: ISParamKind
    public let unit: AudioUnitParameterUnit
    public let min: AUValue
    public let max: AUValue
    public let defaultValue: AUValue
    public let display: ISDisplay
    public let valueStrings: [String]?

    public var address: AUParameterAddress { param.rawValue }
    public var isStepped: Bool { kind != .continuous }

    public static func spec(_ p: ISParam) -> ISParamSpec { all[Int(p.rawValue)] }

    /// Human readable value for the panel's readouts.
    public func format(_ v: AUValue) -> String {
        switch display {
        case .percent: return "\(Int((v * 100).rounded()))%"
        case .bipolarPercent: return (v > 0.005 ? "+" : "") + "\(Int((v * 100).rounded()))%"
        case .hertz:
            // slow rates read better as a period
            if v < 1 { let p = 1 / v; return p >= 10 ? String(format: "%.0fs", p) : String(format: "%.1fs", p) }
            return String(format: "%.2fHz", v)
        case .seconds: return v < 10 ? String(format: "%.2fs", v) : String(format: "%.1fs", v)
        case .milliseconds: return "\(Int((v * 1000).rounded()))ms"
        case .decibels: return v <= min + 0.01 && min <= -47 ? "-inf" : String(format: "%+.1fdB", v)
        case .semitones: return "\(Int(v.rounded()))st"
        case .multiplier: return String(format: "%.1fx", v)
        case .integer: return "\(Int(v.rounded()))"
        case .choice:
            let i = Int(v.rounded() - min)
            if let s = valueStrings, s.indices.contains(i) { return s[i] }
            return "\(Int(v.rounded()))"
        case .onOff: return v >= 0.5 ? "ON" : "OFF"
        }
    }

    /// Value <-> 0...1 position on a knob. Long-range time controls use a curved taper for finer low-end control.
    public func normalized(_ v: AUValue) -> Double {
        if display == .hertz {   // LFO rates: logarithmic, most of the travel is slow
            return Swift.min(1, Swift.max(0, log(Double(v) / Double(min)) / log(Double(max) / Double(min))))
        }
        let t = Double((v - min) / (max - min))
        let c = Swift.min(1, Swift.max(0, t))
        return usesCurve ? sqrt(c) : c
    }
    public func value(fromNormalized n: Double) -> AUValue {
        let c = Swift.min(1, Swift.max(0, n))
        if display == .hertz { return AUValue(Double(min) * pow(Double(max) / Double(min), c)) }
        let t = usesCurve ? c * c : c
        var v = min + AUValue(t) * (max - min)
        if isStepped { v = v.rounded() }
        return v
    }
    private var usesCurve: Bool {
        switch param {
        case .captureLen, .span, .segTime, .stretch, .life, .ring, .predelay: return true
        default: return false
        }
    }
}

public enum InterstellarParameters {
    /// Builds the AUParameterTree, grouped by panel section.
    public static func makeTree() -> AUParameterTree {
        var groups: [AUParameterGroup] = []
        for section in ISSection.allCases {
            let children: [AUParameter] = ISParamSpec.all.filter { $0.section == section }.map { spec in
                var flags: AudioUnitParameterOptions = [.flag_IsReadable, .flag_IsWritable]
                // Not flagged CanRamp: hosts that see that flag may send ramp events, and the engine applies parameter
                // changes as values (it smooths the ones that need it), so hosts should send plain value changes.
                if spec.display == .hertz { flags.insert(.flag_DisplayLogarithmic) }
                let p = AUParameterTree.createParameter(
                    withIdentifier: spec.identifier,
                    name: spec.name,
                    address: spec.address,
                    min: spec.min,
                    max: spec.max,
                    unit: spec.unit,
                    unitName: spec.display == .multiplier ? "x" : nil,
                    flags: flags,
                    valueStrings: spec.valueStrings,
                    dependentParameters: nil)
                p.value = spec.defaultValue
                return p
            }
            groups.append(AUParameterTree.createGroup(withIdentifier: section.rawValue,
                                                      name: section.title.capitalized,
                                                      children: children))
        }
        return AUParameterTree.createTree(withChildren: groups)
    }
}
