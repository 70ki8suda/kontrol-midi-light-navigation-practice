import Foundation

/// Finds a MIDI file to open at launch, so other tools can hand a song to the app non-interactively:
/// `KontrolPractice /path/song.mid`, or `KONTROL_MIDI_FILE=/path/song.mid KontrolPractice`.
public enum LaunchSong {
    public static let environmentKey = "KONTROL_MIDI_FILE"

    public static func isMIDIPath(_ s: String) -> Bool {
        let lower = s.lowercased()
        return !s.hasPrefix("-") && (lower.hasSuffix(".mid") || lower.hasSuffix(".midi"))
    }

    public static func path(arguments: [String], environment: [String: String]) -> String? {
        let candidate = arguments.dropFirst().first(where: isMIDIPath)
            ?? environment[environmentKey].flatMap { $0.isEmpty ? nil : $0 }
        guard let candidate else { return nil }
        if candidate.hasPrefix("~/"), let home = environment["HOME"] {
            return home + candidate.dropFirst()
        }
        return candidate
    }
}
