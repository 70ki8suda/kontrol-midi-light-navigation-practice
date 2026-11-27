import KontrolPracticeCore

public enum MIDIMessage: Sendable, Equatable {
    case noteOn(channel: UInt8, pitch: UInt8, velocity: UInt8)
    case noteOff(channel: UInt8, pitch: UInt8)
    case controlChange(channel: UInt8, controller: UInt8, value: UInt8)
    case other

    public var practiceInput: PlayerInput? {
        switch self {
        case .noteOn(_, let p, let v): return .noteOn(pitch: p, velocity: v)
        case .noteOff(_, let p): return .noteOff(pitch: p)
        case .controlChange(_, 64, let v): return .sustain(on: v >= 64)
        default: return nil
        }
    }
}

/// Decodes Universal MIDI Packets (as delivered by CoreMIDI's MIDIEventList).
public enum UMPParser {
    /// Packet size in 32-bit words for each message type (UMP spec table).
    static func wordCount(forType type: UInt32) -> Int {
        switch type {
        case 0x0, 0x1, 0x2, 0x6, 0x7: return 1
        case 0x3, 0x4, 0x8, 0x9, 0xA: return 2
        case 0xB, 0xC: return 3
        default: return 4
        }
    }

    public static func messages(from words: [UInt32]) -> [MIDIMessage] {
        var out: [MIDIMessage] = []
        var i = 0
        while i < words.count {
            let w = words[i]
            let type = w >> 28
            let size = wordCount(forType: type)
            guard i + size <= words.count else { break }
            let status = UInt8(w >> 20 & 0xF)
            let channel = UInt8(w >> 16 & 0xF)
            let d1 = UInt8(w >> 8 & 0x7F)
            switch type {
            case 0x2:
                let d2 = UInt8(w & 0x7F)
                switch status {
                case 0x9: out.append(d2 > 0 ? .noteOn(channel: channel, pitch: d1, velocity: d2) : .noteOff(channel: channel, pitch: d1))
                case 0x8: out.append(.noteOff(channel: channel, pitch: d1))
                case 0xB: out.append(.controlChange(channel: channel, controller: d1, value: d2))
                default: out.append(.other)
                }
            case 0x4:
                let w1 = words[i + 1]
                switch status {
                case 0x9:
                    // MIDI 2.0 velocity is 16 bit; zero is a valid note-on there, so never map it to 0.
                    out.append(.noteOn(channel: channel, pitch: d1, velocity: max(1, UInt8(w1 >> 25))))
                case 0x8: out.append(.noteOff(channel: channel, pitch: d1))
                case 0xB: out.append(.controlChange(channel: channel, controller: d1, value: UInt8(w1 >> 25)))
                default: out.append(.other)
                }
            default:
                out.append(.other)
            }
            i += size
        }
        return out
    }
}

public struct MIDISourceInfo: Sendable, Hashable, Identifiable {
    public var id: Int32 { uniqueID }
    public var uniqueID: Int32
    public var name: String
    public init(uniqueID: Int32, name: String) {
        self.uniqueID = uniqueID
        self.name = name
    }

    var isKontrolMain: Bool {
        let n = name.lowercased()
        return n.contains("kontrol") && n.contains("main")
    }

    /// NI's DAW-control port carries buttons/encoders, not keys.
    var isNIDAWPort: Bool {
        let n = name.lowercased()
        return n.contains("kontrol") && n.hasSuffix("daw")
    }
}

public enum MIDISourceSelection: Sendable, Hashable {
    /// Kontrol MK3 "Main" port if present, otherwise every source except NI DAW ports.
    case auto
    case all
    case source(uniqueID: Int32, name: String)

    public func resolve(in sources: [MIDISourceInfo]) -> [MIDISourceInfo] {
        switch self {
        case .all:
            return sources
        case .auto:
            let main = sources.filter(\.isKontrolMain)
            return main.isEmpty ? sources.filter { !$0.isNIDAWPort } : main
        case .source(let id, let name):
            if let exact = sources.first(where: { $0.uniqueID == id }) { return [exact] }
            return sources.filter { $0.name == name }.prefix(1).map { $0 }
        }
    }
}
