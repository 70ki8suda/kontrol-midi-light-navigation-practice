import Testing
@testable import KontrolPracticeCore

/// The screen and the hardware must show the same frame: one composer produces it, with a sequence number.
@Suite struct LightGuideDisplayTests {
    private let palette = LightPalette()

    /// Opening of a two-hand piece: B♭2 (black, left) + A4 (right), then D4 F4 (right) + A3 (left).
    private func song() -> PracticeSong {
        PracticeSong(title: "t", ticksPerQuarter: 480, steps: [
            PracticeStep(tick: 0, notes: [PracticeNote(pitch: 46, hand: .left), PracticeNote(pitch: 69, hand: .right)]),
            PracticeStep(tick: 480, notes: [PracticeNote(pitch: 57, hand: .left), PracticeNote(pitch: 62, hand: .right), PracticeNote(pitch: 65, hand: .right)]),
        ])
    }

    private func lit(_ frame: LightGuideFrame) -> [UInt8: GuideColor] {
        var out: [UInt8: GuideColor] = [:]
        for p in UInt8(0)...UInt8(127) { if let c = frame[p] { out[p] = c } }
        return out
    }

    @Test func idleIsDarkAndSequenceStarts() {
        var display = LightGuideDisplay(palette: palette)
        let f = display.compose(engine: PracticeEngine(song: song()))
        #expect(f.frame.isDark)
        #expect(f.sequence == 1)
    }

    @Test func everyChordKeyIncludingBlackKeysIsInTheFrame() {
        var engine = PracticeEngine(song: song())
        engine.start()
        var display = LightGuideDisplay(palette: palette)
        let f = display.compose(engine: engine)
        #expect(lit(f.frame) == [46: palette.leftTarget, 69: palette.rightTarget])
    }

    @Test func partialChordKeepsUnplayedTargetsAndMarksPlayedOne() {
        var engine = PracticeEngine(song: song())
        engine.start()
        _ = engine.handle(.noteOn(pitch: 69, velocity: 80))
        var display = LightGuideDisplay(palette: palette)
        #expect(lit(display.compose(engine: engine).frame) == [46: palette.leftTarget, 69: palette.satisfied])
    }

    @Test func nextStepReplacesThePreviousKeysCompletely() {
        var engine = PracticeEngine(song: song())
        engine.start()
        _ = engine.handle(.noteOn(pitch: 69, velocity: 80))
        _ = engine.handle(.noteOn(pitch: 46, velocity: 80))
        var display = LightGuideDisplay(palette: palette)
        #expect(lit(display.compose(engine: engine).frame) == [57: palette.leftTarget, 62: palette.rightTarget, 65: palette.rightTarget])
    }

    @Test func stoppedAndFinishedAreDarkEvenWithPendingFlashes() {
        var engine = PracticeEngine(song: song())
        engine.start()
        var display = LightGuideDisplay(palette: palette)
        display.flash(70, now: 0)
        engine.stop()
        #expect(display.compose(engine: engine, now: 0.1).frame.isDark)
    }

    @Test func wrongNoteFlashShowsOnlyUntilItExpiresAndNeverHidesATarget() {
        var engine = PracticeEngine(song: song())
        engine.start()
        var display = LightGuideDisplay(palette: palette, flashDuration: 0.35)
        display.flash(70, now: 10)
        display.flash(46, now: 10) // a target key: the target colour must win
        #expect(lit(display.compose(engine: engine, now: 10.1).frame) == [46: palette.leftTarget, 69: palette.rightTarget, 70: palette.wrongNote])
        #expect(lit(display.compose(engine: engine, now: 10.4).frame) == [46: palette.leftTarget, 69: palette.rightTarget])
    }

    @Test func sequenceIncreasesWithEveryComposedFrame() {
        let engine = PracticeEngine(song: song())
        var display = LightGuideDisplay(palette: palette)
        let a = display.compose(engine: engine).sequence
        let b = display.compose(engine: engine).sequence
        #expect(b == a + 1)
        #expect(display.current.sequence == b)
    }
}
