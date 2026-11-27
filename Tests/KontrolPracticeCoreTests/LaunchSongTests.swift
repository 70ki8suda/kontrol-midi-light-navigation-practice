import Testing
@testable import KontrolPracticeCore

@Suite struct LaunchSongTests {
    @Test func firstMIDIPathArgumentWins() {
        #expect(LaunchSong.path(arguments: ["/app", "/tmp/song.mid"], environment: [:]) == "/tmp/song.mid")
        #expect(LaunchSong.path(arguments: ["/app", "/tmp/a.MIDI", "/tmp/b.mid"], environment: [:]) == "/tmp/a.MIDI")
    }

    @Test func ignoresSystemFlagsAndNonMIDIArguments() {
        // macOS / Xcode inject "-NSDocumentRevisionsDebugMode YES" or "-psn_0_123" style arguments.
        #expect(LaunchSong.path(arguments: ["/app", "-NSDocumentRevisionsDebugMode", "YES", "-psn_0_42", "notes.txt"], environment: [:]) == nil)
    }

    @Test func environmentIsUsedWhenNoArgument() {
        #expect(LaunchSong.path(arguments: ["/app"], environment: ["KONTROL_MIDI_FILE": "/x/song.mid"]) == "/x/song.mid")
        #expect(LaunchSong.path(arguments: ["/app", "/y.mid"], environment: ["KONTROL_MIDI_FILE": "/x/song.mid"]) == "/y.mid")
        #expect(LaunchSong.path(arguments: ["/app"], environment: ["KONTROL_MIDI_FILE": ""]) == nil)
    }

    @Test func expandsTilde() {
        let p = LaunchSong.path(arguments: ["/app", "~/Music/s.mid"], environment: ["HOME": "/Users/me"])
        #expect(p == "/Users/me/Music/s.mid")
    }
}
