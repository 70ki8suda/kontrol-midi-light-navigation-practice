import Foundation

/// Practice state plus the light-guide frame derived from it.
///
/// Every operation that can change what should be lit returns the newly composed frame, so callers
/// have exactly one thing to do afterwards: hand that frame to the screen *and* the hardware.
public struct PracticeLightSession: Sendable {
    public private(set) var engine: PracticeEngine
    private var display: LightGuideDisplay

    public init(song: PracticeSong, options: PracticeOptions = PracticeOptions(), palette: LightPalette = LightPalette()) {
        engine = PracticeEngine(song: song, options: options)
        display = LightGuideDisplay(palette: palette)
        display.compose(engine: engine, now: 0)
    }

    public var current: LightGuideDisplay.Composed { display.current }
    public var palette: LightPalette { display.palette }
    public var nextFlashExpiry: TimeInterval? { display.nextFlashExpiry }

    public static var now: TimeInterval { Date().timeIntervalSinceReferenceDate }

    @discardableResult
    public mutating func start(now: TimeInterval = now) -> LightGuideDisplay.Composed {
        engine.start()
        return display.compose(engine: engine, now: now)
    }

    @discardableResult
    public mutating func stop(now: TimeInterval = now) -> LightGuideDisplay.Composed {
        engine.stop()
        display.clearFlashes()
        return display.compose(engine: engine, now: now)
    }

    @discardableResult
    public mutating func reset(now: TimeInterval = now) -> LightGuideDisplay.Composed {
        engine.reset()
        display.clearFlashes()
        return display.compose(engine: engine, now: now)
    }

    @discardableResult
    public mutating func seek(to step: Int, now: TimeInterval = now) -> LightGuideDisplay.Composed {
        switch engine.state {
        case .idle, .finished: engine.start()
        case .waiting, .stopped: break
        }
        engine.seek(to: step)
        return display.compose(engine: engine, now: now)
    }

    @discardableResult
    public mutating func handle(_ input: PlayerInput, now: TimeInterval = now) -> (result: InputResult, frame: LightGuideDisplay.Composed) {
        let result = engine.handle(input)
        if case .wrongNote(let p) = result { display.flash(p, now: now) }
        return (result, display.compose(engine: engine, now: now))
    }

    /// Keys can no longer be considered held (input device vanished, note-offs lost).
    @discardableResult
    public mutating func releaseAll(now: TimeInterval = now) -> LightGuideDisplay.Composed {
        engine.releaseAll()
        return display.compose(engine: engine, now: now)
    }

    @discardableResult
    public mutating func setOptions(_ options: PracticeOptions, now: TimeInterval = now) -> LightGuideDisplay.Composed {
        engine.options = options
        return display.compose(engine: engine, now: now)
    }

    @discardableResult
    public mutating func replaceSong(_ song: PracticeSong, now: TimeInterval = now) -> LightGuideDisplay.Composed {
        engine.replaceSong(song)
        display.clearFlashes()
        return display.compose(engine: engine, now: now)
    }

    /// Recompose without a state change (e.g. a flash expired).
    @discardableResult
    public mutating func refresh(now: TimeInterval = now) -> LightGuideDisplay.Composed {
        display.compose(engine: engine, now: now)
    }
}
