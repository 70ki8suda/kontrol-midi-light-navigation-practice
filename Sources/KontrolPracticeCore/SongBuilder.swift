import Foundation

/// Converts parsed MIDI notes into wait-mode practice steps.
public enum SongBuilder {
    public struct Options: Sendable, Equatable {
        /// MTrk indices to include; `nil` = every track with notes.
        public var includedTracks: Set<Int>?
        /// Notes whose onsets are within this fraction of a quarter note of the first note form one chord.
        public var chordToleranceQuarters: Double
        /// Exclude General MIDI percussion channel 10.
        public var excludeDrums: Bool
        /// Used when hands cannot be inferred from track names or track count.
        public var splitPoint: UInt8

        public init(includedTracks: Set<Int>? = nil, chordToleranceQuarters: Double = 1.0 / 24.0, excludeDrums: Bool = true, splitPoint: UInt8 = 60) {
            self.includedTracks = includedTracks
            self.chordToleranceQuarters = chordToleranceQuarters
            self.excludeDrums = excludeDrums
            self.splitPoint = splitPoint
        }
    }

    public struct TrackSummary: Sendable, Hashable, Identifiable {
        public var id: Int { index }
        public var index: Int
        public var name: String
        public var noteCount: Int
        public var hand: Hand?
    }

    public static func build(from file: MIDIFile, title: String, options: Options = Options()) -> PracticeSong {
        let playable = file.notes.filter { !(options.excludeDrums && $0.channel == 9) }
        let hands = inferHands(file: file, notes: playable)
        let selected = playable.filter { options.includedTracks?.contains($0.track) ?? true }

        let tolerance = max(0, Int(Double(file.ticksPerQuarter) * options.chordToleranceQuarters))
        var steps: [PracticeStep] = []
        var groupStart = Int.min
        for note in selected {
            let hand = hands[note.track] ?? (note.pitch < options.splitPoint ? .left : .right)
            let practiceNote = PracticeNote(pitch: note.pitch, hand: hand)
            if let last = steps.indices.last, note.tick - groupStart <= tolerance {
                if !steps[last].notes.contains(where: { $0.pitch == note.pitch }) {
                    steps[last].notes.append(practiceNote)
                }
            } else {
                groupStart = note.tick
                steps.append(PracticeStep(tick: note.tick, notes: [practiceNote]))
            }
        }
        for i in steps.indices { steps[i].notes.sort { $0.pitch < $1.pitch } }
        return PracticeSong(title: title, ticksPerQuarter: file.ticksPerQuarter, steps: steps, timeSignatures: file.timeSignatures)
    }

    public static func trackSummaries(for file: MIDIFile, excludeDrums: Bool = true) -> [TrackSummary] {
        let playable = file.notes.filter { !(excludeDrums && $0.channel == 9) }
        let hands = inferHands(file: file, notes: playable)
        let counts = Dictionary(grouping: playable, by: \.track).mapValues(\.count)
        return counts.keys.sorted().map { index in
            TrackSummary(index: index, name: index < file.trackNames.count ? file.trackNames[index] : "", noteCount: counts[index] ?? 0, hand: hands[index])
        }
    }

    /// Hand per track: explicit names win, otherwise two note tracks map to right then left.
    /// Tracks without a hand fall back to a pitch split.
    static func inferHands(file: MIDIFile, notes: [MIDINoteEvent]) -> [Int: Hand] {
        let tracks = Array(Set(notes.map(\.track))).sorted()
        var result: [Int: Hand] = [:]
        for t in tracks {
            let name = t < file.trackNames.count ? file.trackNames[t] : ""
            if let hand = hand(fromName: name) { result[t] = hand }
        }
        if result.isEmpty, tracks.count == 2 {
            result[tracks[0]] = .right
            result[tracks[1]] = .left
        }
        return result
    }

    static func hand(fromName name: String) -> Hand? {
        let n = name.lowercased().trimmingCharacters(in: .whitespaces)
        let words = Set(n.split(whereSeparator: { !$0.isLetter }).map(String.init))
        if n.contains("左") || n.contains("left") || words.contains("lh") || n.contains("l.h") || n.contains("bass") { return .left }
        if n.contains("右") || n.contains("right") || words.contains("rh") || n.contains("r.h") || n.contains("melody") || n.contains("treble") { return .right }
        return nil
    }
}
