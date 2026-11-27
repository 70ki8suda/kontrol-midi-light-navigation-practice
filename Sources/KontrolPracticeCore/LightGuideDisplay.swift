import Foundation

/// Single source of truth for what the light guide should show.
///
/// The on-screen keyboard and the hardware both consume `current`, so they can never be computed
/// differently. Every composed frame gets a sequence number so diagnostics can match what the
/// screen drew with what was written to the hardware.
public struct LightGuideDisplay: Sendable {
    public struct Composed: Sendable, Equatable {
        public var sequence: Int
        public var frame: LightGuideFrame

        public init(sequence: Int, frame: LightGuideFrame) {
            self.sequence = sequence
            self.frame = frame
        }
    }

    public var palette: LightPalette
    public var flashDuration: TimeInterval
    public private(set) var current = Composed(sequence: 0, frame: .off)
    /// Wrong-note flash expiry time per pitch.
    private var flashUntil: [UInt8: TimeInterval] = [:]

    public init(palette: LightPalette = LightPalette(), flashDuration: TimeInterval = 0.35) {
        self.palette = palette
        self.flashDuration = flashDuration
    }

    public mutating func flash(_ pitch: UInt8, now: TimeInterval = Date().timeIntervalSinceReferenceDate) {
        flashUntil[pitch] = now + flashDuration
    }

    public mutating func clearFlashes() {
        flashUntil.removeAll()
    }

    /// Earliest time a flash expires (to schedule the next recomposition), if any is active.
    public var nextFlashExpiry: TimeInterval? { flashUntil.values.min() }

    @discardableResult
    public mutating func compose(engine: PracticeEngine, now: TimeInterval = Date().timeIntervalSinceReferenceDate) -> Composed {
        flashUntil = flashUntil.filter { $0.value > now }
        let running: Bool
        if case .waiting = engine.state { running = true } else { running = false }
        let flashes = running ? flashUntil.mapValues { _ in palette.wrongNote } : [:]
        current = Composed(sequence: current.sequence + 1,
                           frame: LightGuideFrame(lights: engine.lights, palette: palette, flashes: flashes))
        return current
    }
}
