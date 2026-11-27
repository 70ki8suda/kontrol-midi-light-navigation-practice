import Foundation

/// Writes simple type-1 Standard MIDI Files (used for the bundled sample songs and tests).
public enum MIDIWriter {
    public struct Note: Sendable, Hashable {
        public var pitch: UInt8
        public var tick: Int
        public var duration: Int
        public var velocity: UInt8
        public init(pitch: UInt8, tick: Int, duration: Int, velocity: UInt8 = 80) {
            self.pitch = pitch
            self.tick = tick
            self.duration = duration
            self.velocity = velocity
        }
    }

    public struct Track: Sendable, Hashable {
        public var name: String
        public var channel: UInt8
        public var notes: [Note]
        public init(name: String, channel: UInt8, notes: [Note]) {
            self.name = name
            self.channel = channel
            self.notes = notes
        }
    }

    public static func makeFile(ticksPerQuarter: Int, tempoBPM: Double, timeSignature: (Int, Int), tracks: [Track]) -> Data {
        var out: [UInt8] = Array("MThd".utf8)
        out += be32(6) + be16(1) + be16(tracks.count + 1) + be16(ticksPerQuarter)

        // Conductor track: tempo + time signature.
        let mpq = Int((60_000_000 / tempoBPM).rounded())
        let denomPower = UInt8(max(0, Int(log2(Double(timeSignature.1)))))
        var conductor: [UInt8] = []
        conductor += [0x00, 0xFF, 0x51, 0x03, UInt8(mpq >> 16 & 0xFF), UInt8(mpq >> 8 & 0xFF), UInt8(mpq & 0xFF)]
        conductor += [0x00, 0xFF, 0x58, 0x04, UInt8(timeSignature.0), denomPower, 24, 8]
        conductor += [0x00, 0xFF, 0x2F, 0x00]
        out += chunk("MTrk", conductor)

        for track in tracks {
            // (tick, order, bytes): note-offs sort before note-ons at the same tick.
            var events: [(Int, Int, [UInt8])] = []
            for n in track.notes {
                events.append((n.tick, 1, [0x90 | track.channel, n.pitch & 0x7F, max(1, n.velocity & 0x7F)]))
                events.append((n.tick + max(1, n.duration), 0, [0x80 | track.channel, n.pitch & 0x7F, 0]))
            }
            events.sort { ($0.0, $0.1) < ($1.0, $1.1) }
            var body: [UInt8] = [0x00, 0xFF, 0x03] + vlq(track.name.utf8.count) + Array(track.name.utf8)
            var last = 0
            for e in events {
                body += vlq(e.0 - last) + e.2
                last = e.0
            }
            body += [0x00, 0xFF, 0x2F, 0x00]
            out += chunk("MTrk", body)
        }
        return Data(out)
    }

    static func vlq(_ value: Int) -> [UInt8] {
        var v = max(0, value)
        var bytes = [UInt8(v & 0x7F)]
        v >>= 7
        while v > 0 {
            bytes.insert(UInt8(v & 0x7F) | 0x80, at: 0)
            v >>= 7
        }
        return bytes
    }

    private static func be16(_ v: Int) -> [UInt8] { [UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)] }
    private static func be32(_ v: Int) -> [UInt8] { [UInt8(v >> 24 & 0xFF), UInt8(v >> 16 & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)] }
    private static func chunk(_ type: String, _ body: [UInt8]) -> [UInt8] { Array(type.utf8) + be32(body.count) + body }
}
