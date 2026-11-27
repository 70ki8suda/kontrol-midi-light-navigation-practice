import Testing
import KontrolPracticeCore
@testable import KontrolHardware

@Suite struct MIDIMessageTests {
    @Test func parsesMIDI1ChannelVoiceUMP() {
        let words: [UInt32] = [0x2090_3C64, 0x2080_3C00, 0x2090_3E00, 0x20B0_407F, 0x20C0_0500]
        #expect(UMPParser.messages(from: words) == [
            .noteOn(channel: 0, pitch: 60, velocity: 100),
            .noteOff(channel: 0, pitch: 60),
            .noteOff(channel: 0, pitch: 62), // note-on velocity 0
            .controlChange(channel: 0, controller: 64, value: 127),
            .other,
        ])
    }

    @Test func parsesMIDI2NoteOnAndSkipsOtherPacketSizes() {
        let words: [UInt32] = [
            0x1000_F800, // system realtime clock (1 word)
            0x3001_7E00, 0x0000_0000, // sysex7 (2 words)
            0x4091_4000, 0xFFFF_0000, // MIDI 2.0 note on ch1 note 64, max velocity
            0x4081_4000, 0x0000_0000, // MIDI 2.0 note off
            0x40B1_4000, 0x0000_0000, // MIDI 2.0 CC64 = 0
        ]
        #expect(UMPParser.messages(from: words) == [
            .other, .other,
            .noteOn(channel: 1, pitch: 64, velocity: 127),
            .noteOff(channel: 1, pitch: 64),
            .controlChange(channel: 1, controller: 64, value: 0),
        ])
    }

    @Test func midi2TinyVelocityStillCountsAsNoteOn() {
        #expect(UMPParser.messages(from: [0x4090_3C00, 0x0001_0000]) == [.noteOn(channel: 0, pitch: 60, velocity: 1)])
    }

    @Test func truncatedPacketIsDropped() {
        #expect(UMPParser.messages(from: [0x4090_3C00]).isEmpty)
    }

    @Test func mapsToPracticeInput() {
        #expect(MIDIMessage.noteOn(channel: 3, pitch: 60, velocity: 5).practiceInput == .noteOn(pitch: 60, velocity: 5))
        #expect(MIDIMessage.noteOff(channel: 3, pitch: 60).practiceInput == .noteOff(pitch: 60))
        #expect(MIDIMessage.controlChange(channel: 0, controller: 64, value: 64).practiceInput == .sustain(on: true))
        #expect(MIDIMessage.controlChange(channel: 0, controller: 64, value: 63).practiceInput == .sustain(on: false))
        #expect(MIDIMessage.controlChange(channel: 0, controller: 1, value: 64).practiceInput == nil)
    }

    @Test func autoSourceSelectionPrefersKontrolMainPort() {
        let sources = [
            MIDISourceInfo(uniqueID: 1, name: "Scarlett 2i2 USB"),
            MIDISourceInfo(uniqueID: 2, name: "KONTROL S61 MK3 DAW"),
            MIDISourceInfo(uniqueID: 3, name: "KONTROL S61 MK3 Main"),
        ]
        #expect(MIDISourceSelection.auto.resolve(in: sources).map(\.uniqueID) == [3])
        // Without a Kontrol, listen to everything except NI DAW-control ports.
        #expect(MIDISourceSelection.auto.resolve(in: [sources[0], sources[1]]).map(\.uniqueID) == [1])
        #expect(MIDISourceSelection.source(uniqueID: 2, name: "x").resolve(in: sources).map(\.uniqueID) == [2])
        // Re-plugged devices may get a new uniqueID; fall back to the name.
        #expect(MIDISourceSelection.source(uniqueID: 99, name: "KONTROL S61 MK3 Main").resolve(in: sources).map(\.uniqueID) == [3])
        #expect(MIDISourceSelection.source(uniqueID: 99, name: "gone").resolve(in: sources).isEmpty)
        #expect(MIDISourceSelection.all.resolve(in: sources).count == 3)
    }
}
