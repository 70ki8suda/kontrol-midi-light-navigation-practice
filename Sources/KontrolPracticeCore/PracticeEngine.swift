/// Player input relevant to wait-mode judging.
public enum PlayerInput: Sendable, Equatable {
    case noteOn(pitch: UInt8, velocity: UInt8)
    case noteOff(pitch: UInt8)
    case sustain(on: Bool)
}

/// How each key in the light guide should look.
public enum LightRole: Sendable, Hashable {
    /// Must be pressed now.
    case target(Hand)
    /// Part of the current chord and already pressed.
    case satisfied(Hand)
    /// Belongs to the following step (optional, dim).
    case preview(Hand)
}

public enum PracticeState: Sendable, Equatable {
    case idle
    case waiting(step: Int)
    case stopped(step: Int)
    case finished
}

public enum InputResult: Sendable, Equatable {
    case ignored
    case wrongNote(UInt8)
    case partial
    case advanced(to: Int)
    case finished
}

public struct PracticeStats: Sendable, Equatable {
    public var correctNotes = 0
    public var wrongNotes = 0
    public var completedSteps = 0
    public init() {}
}

public struct PracticePosition: Sendable, Equatable {
    public var stepIndex: Int
    public var stepCount: Int
    public var measure: Int
    public var beat: Int
}

public struct PracticeOptions: Sendable, Equatable {
    public enum ChordMode: String, Sendable, Equatable, CaseIterable {
        /// Each chord note may be struck at any time after the step becomes active (forgiving).
        case accumulate
        /// All chord notes must be physically held at the same moment.
        case holdTogether
    }

    public var chordMode: ChordMode
    public var showNextStepPreview: Bool

    public init(chordMode: ChordMode = .accumulate, showNextStepPreview: Bool = false) {
        self.chordMode = chordMode
        self.showNextStepPreview = showNextStepPreview
    }
}

/// Wait-mode practice: lights the next step and waits until every required note is struck.
///
/// Only note-on events received *after* a step becomes active count toward it, so keys still held
/// (or sustained by the pedal) from a previous step never satisfy a repeated note by themselves.
public struct PracticeEngine: Sendable {
    public private(set) var song: PracticeSong
    public var options: PracticeOptions
    public private(set) var state: PracticeState = .idle
    public private(set) var stats = PracticeStats()

    /// Notes struck since the current step became active.
    private var struck: Set<UInt8> = []
    /// Keys physically down right now (pedal not included).
    private var held: Set<UInt8> = []
    private var stepIndex = 0

    public init(song: PracticeSong, options: PracticeOptions = PracticeOptions()) {
        self.song = song
        self.options = options
    }

    // MARK: Transport

    public mutating func start() {
        switch state {
        case .idle, .finished:
            stepIndex = 0
            stats = PracticeStats()
            activate(stepIndex)
        case .stopped(let step):
            activate(step)
        case .waiting:
            break
        }
    }

    public mutating func stop() {
        switch state {
        case .waiting(let step): state = .stopped(step: step)
        case .idle, .stopped, .finished: break
        }
        struck.removeAll()
    }

    public mutating func reset() {
        state = .idle
        stepIndex = 0
        stats = PracticeStats()
        struck.removeAll()
        held.removeAll()
    }

    public mutating func seek(to step: Int) {
        guard !song.steps.isEmpty else { return }
        let target = min(max(0, step), song.steps.count - 1)
        if case .stopped = state {
            stepIndex = target
            state = .stopped(step: target)
            struck.removeAll()
        } else {
            activate(target)
        }
    }

    /// Forget which keys are held, e.g. after the input device disappeared and note-offs were lost.
    public mutating func releaseAll() {
        held.removeAll()
    }

    public mutating func replaceSong(_ newSong: PracticeSong) {
        song = newSong
        reset()
    }

    // MARK: Input

    @discardableResult
    public mutating func handle(_ input: PlayerInput) -> InputResult {
        switch input {
        case .noteOn(let pitch, let velocity) where velocity > 0:
            held.insert(pitch)
            return strike(pitch)
        case .noteOn(let pitch, _), .noteOff(let pitch):
            held.remove(pitch)
            return .ignored
        case .sustain:
            return .ignored
        }
    }

    private mutating func strike(_ pitch: UInt8) -> InputResult {
        guard case .waiting(let index) = state else { return .ignored }
        let required = song.steps[index].pitches
        guard required.contains(pitch) else {
            stats.wrongNotes += 1
            return .wrongNote(pitch)
        }
        stats.correctNotes += 1
        struck.insert(pitch)
        guard satisfied(for: required) == required else { return .partial }

        stats.completedSteps += 1
        let next = index + 1
        if next >= song.steps.count {
            state = .finished
            struck.removeAll()
            return .finished
        }
        activate(next)
        return .advanced(to: next)
    }

    private func satisfied(for required: Set<UInt8>) -> Set<UInt8> {
        switch options.chordMode {
        case .accumulate: return struck.intersection(required)
        case .holdTogether: return struck.intersection(held).intersection(required)
        }
    }

    private mutating func activate(_ index: Int) {
        struck.removeAll()
        guard index < song.steps.count else {
            state = .finished
            return
        }
        stepIndex = index
        state = .waiting(step: index)
    }

    // MARK: Output

    /// Desired light-guide state keyed by MIDI pitch. Empty unless actively waiting.
    public var lights: [UInt8: LightRole] {
        guard case .waiting(let index) = state else { return [:] }
        var result: [UInt8: LightRole] = [:]
        if options.showNextStepPreview, index + 1 < song.steps.count {
            for note in song.steps[index + 1].notes { result[note.pitch] = .preview(note.hand) }
        }
        let step = song.steps[index]
        let done = satisfied(for: step.pitches)
        for note in step.notes {
            result[note.pitch] = done.contains(note.pitch) ? .satisfied(note.hand) : .target(note.hand)
        }
        return result
    }

    public var currentStepIndex: Int {
        switch state {
        case .idle: return 0
        case .waiting(let s), .stopped(let s): return s
        case .finished: return song.steps.count
        }
    }

    public var position: PracticePosition {
        let index = currentStepIndex
        let tick = index < song.steps.count ? song.steps[index].tick : (song.steps.last?.tick ?? 0)
        let mb = song.measureAndBeat(at: tick)
        return PracticePosition(stepIndex: index, stepCount: song.steps.count, measure: mb.measure, beat: mb.beat)
    }
}
