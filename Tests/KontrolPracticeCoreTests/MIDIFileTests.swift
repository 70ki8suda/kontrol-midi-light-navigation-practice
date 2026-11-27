import Foundation
import Testing
@testable import KontrolPracticeCore

@Suite struct MIDIFileTests {
    /// Hand-assembled type-0 file using running status, a zero-velocity note-off and a tempo meta event.
    private let runningStatusFile: [UInt8] = [
        0x4D, 0x54, 0x68, 0x64, 0, 0, 0, 6, 0, 0, 0, 1, 0x01, 0xE0, // MThd, type 0, 1 track, 480 tpq
        0x4D, 0x54, 0x72, 0x6B, 0, 0, 0, 27,
        0x00, 0xFF, 0x51, 0x03, 0x07, 0xA1, 0x20, // tempo 500000
        0x00, 0x90, 60, 100, // note on C4
        0x83, 0x60, 60, 0, // delta 480, running status note-on vel 0 => off
        0x00, 62, 90, // running status, D4 on
        0x83, 0x60, 0x80, 62, 0, // explicit note off
        0x00, 0xFF, 0x2F, 0x00,
    ]

    @Test func variableLengthQuantities() throws {
        var r = ByteReader([0x00, 0x7F, 0x81, 0x00, 0xFF, 0xFF, 0xFF, 0x7F])
        #expect(try r.readVLQ() == 0)
        #expect(try r.readVLQ() == 127)
        #expect(try r.readVLQ() == 128)
        #expect(try r.readVLQ() == 0x0FFF_FFFF)
    }

    @Test func parsesRunningStatusAndZeroVelocityOff() throws {
        let file = try MIDIFile(data: Data(runningStatusFile))
        #expect(file.format == 0)
        #expect(file.ticksPerQuarter == 480)
        #expect(file.notes.count == 2)
        #expect(file.notes[0] == MIDINoteEvent(track: 0, channel: 0, pitch: 60, velocity: 100, tick: 0, durationTicks: 480))
        #expect(file.notes[1] == MIDINoteEvent(track: 0, channel: 0, pitch: 62, velocity: 90, tick: 480, durationTicks: 480))
        #expect(file.tempoChanges == [TempoChange(tick: 0, microsecondsPerQuarter: 500_000)])
    }

    @Test func rejectsGarbage() {
        #expect(throws: MIDIFileError.self) { try MIDIFile(data: Data([1, 2, 3])) }
        #expect(throws: MIDIFileError.self) { try MIDIFile(data: Data(runningStatusFile.prefix(30))) }
    }

    @Test func rejectsSystemRealtimeByteInsteadOfMisparsing() {
        let bytes: [UInt8] = [
            0x4D, 0x54, 0x68, 0x64, 0, 0, 0, 6, 0, 0, 0, 1, 0, 96,
            0x4D, 0x54, 0x72, 0x6B, 0, 0, 0, 9,
            0x00, 0xF8, 60, 100, // clock byte where an event is expected
            0x00, 0xFF, 0x2F, 0x00, 0x00,
        ]
        #expect(throws: MIDIFileError.self) { try MIDIFile(data: Data(bytes)) }
    }

    @Test func rejectsSMPTEDivision() {
        var bytes = runningStatusFile
        bytes[12] = 0xE7; bytes[13] = 0x28
        #expect(throws: MIDIFileError.unsupportedSMPTE) { try MIDIFile(data: Data(bytes)) }
    }

    @Test func writerRoundTrips() throws {
        let tracks: [MIDIWriter.Track] = [
            .init(name: "Right", channel: 0, notes: [.init(pitch: 64, tick: 0, duration: 240), .init(pitch: 67, tick: 240, duration: 240)]),
            .init(name: "Left", channel: 1, notes: [.init(pitch: 48, tick: 0, duration: 480)]),
        ]
        let data = MIDIWriter.makeFile(ticksPerQuarter: 480, tempoBPM: 100, timeSignature: (3, 4), tracks: tracks)
        let file = try MIDIFile(data: data)
        #expect(file.format == 1)
        #expect(file.trackNames == ["", "Right", "Left"])
        #expect(file.notes.map(\.pitch) == [64, 48, 67])
        #expect(file.timeSignatures == [TimeSignature(tick: 0, numerator: 3, denominator: 4)])
        #expect(file.tempoChanges.first?.microsecondsPerQuarter == 600_000)
    }

    @Test func sysexAndUnknownMetaAreSkipped() throws {
        let bytes: [UInt8] = [
            0x4D, 0x54, 0x68, 0x64, 0, 0, 0, 6, 0, 0, 0, 1, 0, 96,
            0x4D, 0x54, 0x72, 0x6B, 0, 0, 0, 23,
            0x00, 0xF0, 0x03, 0x7E, 0x09, 0xF7, // sysex
            0x00, 0xFF, 0x7F, 0x01, 0x00, // sequencer specific
            0x00, 0xB0, 64, 127, // CC sustain (ignored by note list)
            0x00, 0x91, 50, 1,
            0x00, 0xFF, 0x2F, 0x00,
        ]
        let file = try MIDIFile(data: Data(bytes))
        #expect(file.notes.map(\.pitch) == [50])
        #expect(file.notes[0].durationTicks == 0) // never released: zero length, still a note
    }
}

@Suite struct SongBuilderTests {
    private func file(_ tracks: [MIDIWriter.Track]) throws -> MIDIFile {
        try MIDIFile(data: MIDIWriter.makeFile(ticksPerQuarter: 480, tempoBPM: 120, timeSignature: (4, 4), tracks: tracks))
    }

    @Test func groupsNearlySimultaneousNotesIntoChords() throws {
        let f = try file([.init(name: "P", channel: 0, notes: [
            .init(pitch: 60, tick: 0, duration: 400), .init(pitch: 64, tick: 5, duration: 400), .init(pitch: 67, tick: 10, duration: 400),
            .init(pitch: 62, tick: 480, duration: 400),
        ])])
        let song = SongBuilder.build(from: f, title: "x")
        #expect(song.steps.count == 2)
        #expect(song.steps[0].pitches == [60, 64, 67])
        #expect(song.steps[1].pitches == [62])
    }

    @Test func twoTracksMapToRightThenLeftHand() throws {
        let f = try file([
            .init(name: "Melody", channel: 0, notes: [.init(pitch: 72, tick: 0, duration: 480)]),
            .init(name: "Bass", channel: 0, notes: [.init(pitch: 48, tick: 0, duration: 480)]),
        ])
        let song = SongBuilder.build(from: f, title: "x")
        #expect(song.steps[0].hand(for: 72) == .right)
        #expect(song.steps[0].hand(for: 48) == .left)
    }

    @Test func trackNamedLeftIsLeftEvenWhenFirst() throws {
        let f = try file([
            .init(name: "LH", channel: 0, notes: [.init(pitch: 48, tick: 0, duration: 480)]),
            .init(name: "RH", channel: 0, notes: [.init(pitch: 72, tick: 0, duration: 480)]),
        ])
        let song = SongBuilder.build(from: f, title: "x")
        #expect(song.steps[0].hand(for: 48) == .left)
        #expect(song.steps[0].hand(for: 72) == .right)
    }

    @Test func singleTrackSplitsByPitch() throws {
        let f = try file([.init(name: "Piano", channel: 0, notes: [.init(pitch: 48, tick: 0, duration: 480), .init(pitch: 72, tick: 0, duration: 480)])])
        let song = SongBuilder.build(from: f, title: "x")
        #expect(song.steps[0].hand(for: 48) == .left)
        #expect(song.steps[0].hand(for: 72) == .right)
    }

    @Test func drumChannelIsExcluded() throws {
        let f = try file([
            .init(name: "Drums", channel: 9, notes: [.init(pitch: 36, tick: 0, duration: 100)]),
            .init(name: "Piano", channel: 0, notes: [.init(pitch: 60, tick: 0, duration: 100)]),
        ])
        let song = SongBuilder.build(from: f, title: "x")
        #expect(song.steps.map(\.pitches) == [[60]])
    }

    @Test func duplicatePitchInStepIsMerged() throws {
        let f = try file([
            .init(name: "A", channel: 0, notes: [.init(pitch: 60, tick: 0, duration: 100)]),
            .init(name: "B", channel: 1, notes: [.init(pitch: 60, tick: 0, duration: 100)]),
        ])
        let song = SongBuilder.build(from: f, title: "x")
        #expect(song.steps[0].notes.count == 1)
    }

    @Test func trackSelectionLimitsNotes() throws {
        let f = try file([
            .init(name: "A", channel: 0, notes: [.init(pitch: 72, tick: 0, duration: 100)]),
            .init(name: "B", channel: 1, notes: [.init(pitch: 48, tick: 0, duration: 100)]),
        ])
        let song = SongBuilder.build(from: f, title: "x", options: .init(includedTracks: [2]))
        #expect(song.steps.map(\.pitches) == [[48]])
    }

    @Test func sampleSongsAreValidAndInS61Range() throws {
        for sample in SampleSongs.all {
            let f = try MIDIFile(data: sample.midiData())
            let song = SongBuilder.build(from: f, title: sample.title)
            #expect(!song.steps.isEmpty, "\(sample.title)")
            let range = try #require(song.pitchRange)
            #expect(range.lowerBound >= 36 && range.upperBound <= 96, "\(sample.title) must fit 61 keys C2-C7")
        }
    }
}
