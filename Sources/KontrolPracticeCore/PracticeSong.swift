/// Which hand (or part) a note belongs to. Used for colouring and for practising one hand at a time.
public enum Hand: String, Sendable, Hashable, CaseIterable, Codable {
    case left
    case right
}

public struct PracticeNote: Sendable, Hashable {
    public var pitch: UInt8
    public var hand: Hand

    public init(pitch: UInt8, hand: Hand) {
        self.pitch = pitch
        self.hand = hand
    }
}

/// A moment in the song where one or more notes must be pressed (a single note or a chord).
public struct PracticeStep: Sendable, Hashable {
    public var tick: Int
    public var notes: [PracticeNote]

    public init(tick: Int, notes: [PracticeNote]) {
        self.tick = tick
        self.notes = notes
    }

    public var pitches: Set<UInt8> { Set(notes.map(\.pitch)) }

    public func hand(for pitch: UInt8) -> Hand {
        notes.first { $0.pitch == pitch }?.hand ?? .right
    }
}

public struct TimeSignature: Sendable, Hashable {
    public var tick: Int
    public var numerator: Int
    /// Denominator as a note value (4 = quarter note).
    public var denominator: Int

    public init(tick: Int, numerator: Int, denominator: Int) {
        self.tick = tick
        self.numerator = max(1, numerator)
        self.denominator = max(1, denominator)
    }
}

public struct PracticeSong: Sendable, Hashable {
    public var title: String
    public var ticksPerQuarter: Int
    public var steps: [PracticeStep]
    public var timeSignatures: [TimeSignature]

    public init(title: String, ticksPerQuarter: Int, steps: [PracticeStep], timeSignatures: [TimeSignature] = []) {
        self.title = title
        self.ticksPerQuarter = max(1, ticksPerQuarter)
        self.steps = steps.sorted { $0.tick < $1.tick }
        self.timeSignatures = timeSignatures.sorted { $0.tick < $1.tick }
    }

    /// Keep only notes played by the given hands, dropping steps that become empty.
    public func filtered(hands: Set<Hand>) -> PracticeSong {
        var copy = self
        copy.steps = steps.compactMap { step in
            let notes = step.notes.filter { hands.contains($0.hand) }
            return notes.isEmpty ? nil : PracticeStep(tick: step.tick, notes: notes)
        }
        return copy
    }

    /// Shift every pitch by `semitones`, dropping notes that fall outside 0...127.
    public func transposed(by semitones: Int) -> PracticeSong {
        guard semitones != 0 else { return self }
        var copy = self
        copy.steps = steps.compactMap { step in
            let notes = step.notes.compactMap { note -> PracticeNote? in
                let p = Int(note.pitch) + semitones
                guard (0...127).contains(p) else { return nil }
                return PracticeNote(pitch: UInt8(p), hand: note.hand)
            }
            return notes.isEmpty ? nil : PracticeStep(tick: step.tick, notes: notes)
        }
        return copy
    }

    public var pitchRange: ClosedRange<UInt8>? {
        let all = steps.flatMap { $0.notes.map(\.pitch) }
        guard let lo = all.min(), let hi = all.max() else { return nil }
        return lo...hi
    }

    /// 1-based measure and beat for a tick, honouring time-signature changes (default 4/4).
    public func measureAndBeat(at tick: Int) -> (measure: Int, beat: Int) {
        var signatures = timeSignatures.filter { $0.tick <= tick }
        if signatures.first?.tick != 0 {
            signatures.insert(TimeSignature(tick: 0, numerator: 4, denominator: 4), at: 0)
        }
        var measure = 1
        for (i, sig) in signatures.enumerated() {
            let beatTicks = max(1, ticksPerQuarter * 4 / sig.denominator)
            let measureTicks = beatTicks * sig.numerator
            let end = i + 1 < signatures.count ? signatures[i + 1].tick : tick
            let span = end - sig.tick
            if i + 1 < signatures.count {
                measure += Int((Double(span) / Double(measureTicks)).rounded(.up))
            } else {
                measure += span / measureTicks
                let beat = (span % measureTicks) / beatTicks + 1
                return (measure, beat)
            }
        }
        return (measure, 1)
    }
}
