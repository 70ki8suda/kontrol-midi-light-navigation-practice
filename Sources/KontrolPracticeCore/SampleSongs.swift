import Foundation

/// Original practice pieces written for this project (MIT licensed with the rest of the code).
/// They are generated in code so that no third-party or copyrighted material is bundled.
public struct SampleSong: Sendable, Identifiable {
    public var id: String { fileName }
    public var title: String
    public var fileName: String
    public var summary: String
    let tempoBPM: Double
    let timeSignature: (Int, Int)
    let tracks: [MIDIWriter.Track]

    public static let ticksPerQuarter = 480

    public func midiData() -> Data {
        MIDIWriter.makeFile(ticksPerQuarter: Self.ticksPerQuarter, tempoBPM: tempoBPM, timeSignature: timeSignature, tracks: tracks)
    }

    public func practiceSong() -> PracticeSong {
        // Generated data is always valid; fall back to an empty song rather than crash.
        guard let file = try? MIDIFile(data: midiData()) else {
            return PracticeSong(title: title, ticksPerQuarter: Self.ticksPerQuarter, steps: [])
        }
        return SongBuilder.build(from: file, title: title)
    }
}

public enum SampleSongs {
    private static let q = SampleSong.ticksPerQuarter

    /// Build notes from `(beats, [pitches])` pairs laid end to end.
    private static func line(_ items: [(Double, [UInt8])], startBeat: Double = 0) -> [MIDIWriter.Note] {
        var beat = startBeat
        var notes: [MIDIWriter.Note] = []
        for (length, pitches) in items {
            let tick = Int(beat * Double(q))
            let duration = Int(length * Double(q) * 0.9)
            notes += pitches.map { MIDIWriter.Note(pitch: $0, tick: tick, duration: duration) }
            beat += length
        }
        return notes
    }

    public static let scaleWalk = SampleSong(
        title: "Scale Walk (C major)",
        fileName: "01-scale-walk.mid",
        summary: "右手 / Right hand: C4 → C5 → C4",
        tempoBPM: 90,
        timeSignature: (4, 4),
        tracks: [.init(name: "Right Hand", channel: 0, notes: line(
            [60, 62, 64, 65, 67, 69, 71, 72, 71, 69, 67, 65, 64, 62, 60].map { (1.0, [$0]) }
        ))]
    )

    public static let repeatedNotes = SampleSong(
        title: "Repeated Notes Study",
        fileName: "02-repeated-notes.mid",
        summary: "同音連打 / Each key twice: C C D D E E …",
        tempoBPM: 100,
        timeSignature: (4, 4),
        tracks: [.init(name: "Right Hand", channel: 0, notes: line(
            [60, 62, 64, 65, 67, 65, 64, 62, 60].flatMap { [(0.5, [$0]), (0.5, [$0])] } + [(2.0, [60])]
        ))]
    )

    public static let chordSteps = SampleSong(
        title: "Chord Steps (I–IV–V–I)",
        fileName: "03-chord-steps.mid",
        summary: "両手の和音 / Triads over bass notes",
        tempoBPM: 72,
        timeSignature: (4, 4),
        tracks: [
            .init(name: "Right Hand", channel: 0, notes: line([
                (2, [60, 64, 67]), (2, [60, 65, 69]), (2, [59, 62, 67]), (2, [60, 64, 67]),
                (2, [57, 60, 64]), (2, [57, 62, 65]), (2, [59, 62, 67]), (2, [60, 64, 67, 72]),
            ])),
            .init(name: "Left Hand", channel: 1, notes: line([
                (2, [48]), (2, [41]), (2, [43]), (2, [48]),
                (2, [45]), (2, [38]), (2, [43]), (2, [36, 48]),
            ])),
        ]
    )

    public static let morningWaltz = SampleSong(
        title: "Morning Waltz (original)",
        fileName: "04-morning-waltz.mid",
        summary: "3/4 両手 / Melody with waltz accompaniment",
        tempoBPM: 96,
        timeSignature: (3, 4),
        tracks: [
            .init(name: "Right Hand", channel: 0, notes: line([
                (1, [76]), (1, [74]), (1, [72]),
                (1, [74]), (1, [76]), (1, [79]),
                (1, [81]), (1, [79]), (1, [76]),
                (3, [74]),
                (1, [72]), (1, [74]), (1, [76]),
                (1, [79]), (1, [76]), (1, [74]),
                (1, [72]), (1, [74]), (1, [71]),
                (3, [72]),
            ])),
            .init(name: "Left Hand", channel: 1, notes: line([
                (1, [48]), (1, [55, 64]), (1, [55, 64]),
                (1, [43]), (1, [55, 62]), (1, [55, 62]),
                (1, [41]), (1, [53, 60]), (1, [53, 60]),
                (1, [43]), (1, [55, 59]), (1, [55, 59]),
                (1, [45]), (1, [55, 60]), (1, [55, 60]),
                (1, [41]), (1, [53, 57]), (1, [53, 57]),
                (1, [43]), (1, [53, 59]), (1, [53, 59]),
                (3, [48, 55]),
            ])),
        ]
    )

    public static let all: [SampleSong] = [scaleWalk, repeatedNotes, chordSteps, morningWaltz]
}
