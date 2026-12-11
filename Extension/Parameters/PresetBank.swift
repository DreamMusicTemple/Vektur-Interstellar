import Foundation
import SwiftUI
import UniformTypeIdentifiers
import AudioToolbox

extension UTType {
    /// Vektur Interstellar preset bank (`.vibank`, JSON). Declared in both Info.plists.
    static let vekturBank = UTType(exportedAs: "com.dreammusictemple.vekturinterstellar.bank", conformingTo: .json)
}

/// Shareable bank of presets. Plain JSON so banks can be read, versioned and shared anywhere
/// (the browser demo exports the same format with a .json extension).
struct ISPresetBank: Codable {
    var format = "VekturInterstellarBank"
    var version = 1
    var name: String
    var author: String?
    var created: Date?
    var presets: [Entry]

    struct Entry: Codable {
        var name: String
        var category: String?
        /// parameter identifier -> value (unknown identifiers are ignored on import, missing ones use defaults)
        var values: [String: Float]
    }

    static func decode(_ data: Data) throws -> ISPresetBank {
        let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601
        let bank = try d.decode(ISPresetBank.self, from: data)
        // "VectaInterstellarBank": banks saved before the app was renamed.
        guard bank.format == "VekturInterstellarBank" || bank.format == "VectaInterstellarBank" else { throw BankError.notABank }
        guard bank.version <= 1 else { throw BankError.tooNew }
        return bank
    }

    func encoded() throws -> Data {
        let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]; e.dateEncodingStrategy = .iso8601
        return try e.encode(self)
    }

    enum BankError: LocalizedError {
        case notABank, tooNew, empty
        var errorDescription: String? {
            switch self {
            case .notABank: return "That file isn't a Vektur Interstellar preset bank."
            case .tooNew: return "That bank was made by a newer version of Vektur Interstellar. Update the app to import it."
            case .empty: return "That bank has no presets in it."
            }
        }
    }
}

/// FileDocument wrapper for the Files exporter / importer.
struct BankDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.vekturBank, .json] }
    static var writableContentTypes: [UTType] { [.vekturBank] }
    var bank: ISPresetBank

    init(bank: ISPresetBank) { self.bank = bank }
    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
        bank = try ISPresetBank.decode(data)
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: try bank.encoded())
    }
}

enum BankScope: String, CaseIterable, Identifiable {
    case current = "Current preset", user = "User presets", all = "All presets (factory + user)"
    var id: String { rawValue }
}

extension PanelModel {
    private func currentValues() -> [String: Float] {
        var v: [String: Float] = [:]
        for spec in ISParamSpec.all where spec.kind != .momentary { v[spec.identifier] = value(spec.param) }
        return v
    }

    private func values(ofUserPreset p: AUAudioUnitPreset) -> [String: Float]? {
        guard let state = try? audioUnit.presetState(for: p),
              let dict = state[InterstellarAudioUnit.stateKey] as? [String: Any] else { return nil }
        var v: [String: Float] = [:]
        for (k, n) in dict { if let num = n as? NSNumber { v[k] = num.floatValue } }
        return v
    }

    func makeBank(_ scope: BankScope) -> ISPresetBank {
        var entries: [ISPresetBank.Entry] = []
        switch scope {
        case .current:
            entries = [.init(name: presetName, category: presetCategory, values: currentValues())]
        case .user, .all:
            if scope == .all {
                for f in ISFactoryPresets.all {
                    var v: [String: Float] = [:]
                    for spec in ISParamSpec.all where spec.kind != .momentary { v[spec.identifier] = f.values[spec.param] ?? spec.defaultValue }
                    entries.append(.init(name: f.name, category: f.category, values: v))
                }
            }
            for p in userPresets { if let v = values(ofUserPreset: p) { entries.append(.init(name: p.name, category: "User", values: v)) } }
        }
        let name = scope == .current ? presetName : (scope == .user ? "My Interstellar Bank" : "Vektur Interstellar")
        return ISPresetBank(name: name, author: nil, created: Date(), presets: entries)
    }

    /// Writes the bank to a temporary file for the share sheet (AirDrop, Messages, Mail...).
    func bankFileURL(_ bank: ISPresetBank) -> URL? {
        let safe = bank.name.replacingOccurrences(of: "/", with: "-")
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(safe).vibank")
        do { try bank.encoded().write(to: url, options: .atomic); return url } catch { lastError = error.localizedDescription; return nil }
    }

    /// Adds every preset in the bank as a user preset (names that already exist get a number).
    /// The live sound is never touched: each preset is saved through `stateOverride`, not by loading it.
    @discardableResult
    func importBank(_ bank: ISPresetBank) -> Int {
        guard !bank.presets.isEmpty else { lastError = ISPresetBank.BankError.empty.localizedDescription; return 0 }
        defer { audioUnit.stateOverride = nil }
        var existing = Set(audioUnit.userPresets.map(\.name))
        var nextNumber = -((audioUnit.userPresets.map { abs($0.number) }.max() ?? 0) + 1)
        var count = 0
        for entry in bank.presets {
            var values: [String: NSNumber] = [:]
            for spec in ISParamSpec.all where spec.kind != .momentary {
                let v = entry.values[spec.identifier] ?? spec.defaultValue
                values[spec.identifier] = NSNumber(value: min(spec.max, max(spec.min, v.isFinite ? v : spec.defaultValue)))
            }
            audioUnit.stateOverride = values
            var name = String(entry.name.prefix(60)).trimmingCharacters(in: .whitespacesAndNewlines)
            if name.isEmpty { name = "Imported" }
            var unique = name; var n = 2
            while existing.contains(unique) { unique = "\(name) (\(n))"; n += 1 }
            let preset = AUAudioUnitPreset()
            preset.name = unique
            preset.number = nextNumber
            do { try audioUnit.saveUserPreset(preset); existing.insert(unique); nextNumber -= 1; count += 1 } catch { continue }
        }
        audioUnit.stateOverride = nil
        reloadUserPresets(); refreshPresetInfo()
        return count
    }
}
