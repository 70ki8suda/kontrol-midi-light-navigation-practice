import Foundation

public enum MIDIFileError: Error, Equatable {
    case notAMIDIFile
    case truncated
    case unsupportedSMPTE
    case malformed(String)
}

public struct MIDINoteEvent: Sendable, Hashable {
    /// Index of the MTrk chunk the note came from (0-based).
    public var track: Int
    public var channel: UInt8
    public var pitch: UInt8
    public var velocity: UInt8
    public var tick: Int
    public var durationTicks: Int

    public init(track: Int, channel: UInt8, pitch: UInt8, velocity: UInt8, tick: Int, durationTicks: Int) {
        self.track = track
        self.channel = channel
        self.pitch = pitch
        self.velocity = velocity
        self.tick = tick
        self.durationTicks = durationTicks
    }
}

public struct TempoChange: Sendable, Hashable {
    public var tick: Int
    public var microsecondsPerQuarter: Int
    public init(tick: Int, microsecondsPerQuarter: Int) {
        self.tick = tick
        self.microsecondsPerQuarter = microsecondsPerQuarter
    }
}

struct ByteReader {
    private let bytes: [UInt8]
    private(set) var offset = 0

    init(_ bytes: [UInt8]) { self.bytes = bytes }

    var isAtEnd: Bool { offset >= bytes.count }

    mutating func readByte() throws -> UInt8 {
        guard offset < bytes.count else { throw MIDIFileError.truncated }
        defer { offset += 1 }
        return bytes[offset]
    }

    func peekByte() throws -> UInt8 {
        guard offset < bytes.count else { throw MIDIFileError.truncated }
        return bytes[offset]
    }

    mutating func readBytes(_ count: Int) throws -> [UInt8] {
        guard count >= 0, offset + count <= bytes.count else { throw MIDIFileError.truncated }
        defer { offset += count }
        return Array(bytes[offset..<offset + count])
    }

    mutating func readUInt16() throws -> Int {
        let b = try readBytes(2)
        return Int(b[0]) << 8 | Int(b[1])
    }

    mutating func readUInt32() throws -> Int {
        let b = try readBytes(4)
        return Int(b[0]) << 24 | Int(b[1]) << 16 | Int(b[2]) << 8 | Int(b[3])
    }

    /// Standard MIDI variable-length quantity (max 4 bytes).
    mutating func readVLQ() throws -> Int {
        var value = 0
        for _ in 0..<4 {
            let byte = try readByte()
            value = value << 7 | Int(byte & 0x7F)
            if byte & 0x80 == 0 { return value }
        }
        throw MIDIFileError.malformed("variable-length quantity longer than 4 bytes")
    }
}

/// Minimal Standard MIDI File (type 0/1) reader focused on what practice mode needs.
public struct MIDIFile: Sendable {
    public private(set) var format = 0
    public private(set) var ticksPerQuarter = 480
    /// Note events sorted by tick, then track, then pitch.
    public private(set) var notes: [MIDINoteEvent] = []
    public private(set) var tempoChanges: [TempoChange] = []
    public private(set) var timeSignatures: [TimeSignature] = []
    /// Track name (meta 0x03) per MTrk chunk; empty string when absent.
    public private(set) var trackNames: [String] = []

    public init(contentsOf url: URL) throws {
        try self.init(data: try Data(contentsOf: url))
    }

    public init(data: Data) throws {
        var reader = ByteReader([UInt8](data))
        guard (try? reader.readBytes(4)) == Array("MThd".utf8) else { throw MIDIFileError.notAMIDIFile }
        let headerLength = try reader.readUInt32()
        guard headerLength >= 6 else { throw MIDIFileError.malformed("header too short") }
        format = try reader.readUInt16()
        let trackCount = try reader.readUInt16()
        let division = try reader.readUInt16()
        _ = try reader.readBytes(headerLength - 6)
        guard division & 0x8000 == 0 else { throw MIDIFileError.unsupportedSMPTE }
        guard division > 0 else { throw MIDIFileError.malformed("zero division") }
        ticksPerQuarter = division

        var trackIndex = 0
        while trackIndex < trackCount, !reader.isAtEnd {
            let chunkType = try reader.readBytes(4)
            let length = try reader.readUInt32()
            let body = try reader.readBytes(length)
            guard chunkType == Array("MTrk".utf8) else { continue } // skip unknown chunks
            try parseTrack(body, index: trackIndex)
            trackIndex += 1
        }
        guard trackIndex == trackCount else { throw MIDIFileError.truncated }

        notes.sort { ($0.tick, $0.track, $0.channel, $0.pitch) < ($1.tick, $1.track, $1.channel, $1.pitch) }
        tempoChanges.sort { $0.tick < $1.tick }
        timeSignatures.sort { $0.tick < $1.tick }
    }

    private mutating func parseTrack(_ body: [UInt8], index: Int) throws {
        var r = ByteReader(body)
        var tick = 0
        var runningStatus: UInt8?
        var name = ""
        // Open notes keyed by channel<<8|pitch; FIFO so overlapping retriggers close in order.
        var open: [Int: [Int]] = [:]

        func close(_ key: Int, at tick: Int) {
            guard var stack = open[key], !stack.isEmpty else { return }
            let i = stack.removeFirst()
            open[key] = stack
            notes[i].durationTicks = tick - notes[i].tick
        }

        while !r.isAtEnd {
            tick += try r.readVLQ()
            var status = try r.peekByte()
            if status & 0x80 != 0 {
                _ = try r.readByte()
            } else {
                guard let rs = runningStatus else { throw MIDIFileError.malformed("data byte without status") }
                status = rs
            }

            switch status {
            case 0xFF:
                runningStatus = nil
                let type = try r.readByte()
                let length = try r.readVLQ()
                let data = try r.readBytes(length)
                switch type {
                case 0x03 where name.isEmpty:
                    name = String(decoding: data, as: UTF8.self)
                case 0x51 where data.count == 3:
                    tempoChanges.append(TempoChange(tick: tick, microsecondsPerQuarter: Int(data[0]) << 16 | Int(data[1]) << 8 | Int(data[2])))
                case 0x58 where data.count >= 2:
                    timeSignatures.append(TimeSignature(tick: tick, numerator: Int(data[0]), denominator: 1 << min(Int(data[1]), 6)))
                case 0x2F:
                    for key in open.keys { while open[key]?.isEmpty == false { close(key, at: tick) } }
                    trackNames.append(name)
                    return
                default:
                    break
                }
            case 0xF0, 0xF7:
                runningStatus = nil
                _ = try r.readBytes(try r.readVLQ())
            case 0xF1...0xFE:
                throw MIDIFileError.malformed(String(format: "unexpected status 0x%02X in track", status))
            default:
                runningStatus = status
                let kind = status & 0xF0
                let channel = status & 0x0F
                let d1 = try r.readByte() & 0x7F
                let d2: UInt8 = (kind == 0xC0 || kind == 0xD0) ? 0 : try r.readByte() & 0x7F
                let key = Int(channel) << 8 | Int(d1)
                if kind == 0x90 && d2 > 0 {
                    // Retrigger without note-off: end the previous one here.
                    if open[key]?.isEmpty == false { close(key, at: tick) }
                    notes.append(MIDINoteEvent(track: index, channel: channel, pitch: d1, velocity: d2, tick: tick, durationTicks: 0))
                    open[key, default: []].append(notes.count - 1)
                } else if kind == 0x80 || kind == 0x90 {
                    close(key, at: tick)
                }
            }
        }
        // Missing end-of-track: leave unreleased notes at zero length.
        trackNames.append(name)
    }
}
