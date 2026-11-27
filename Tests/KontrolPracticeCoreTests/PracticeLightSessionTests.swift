import Testing
@testable import KontrolPracticeCore

/// Every mutation of the practice state must yield a fresh frame (new sequence) that matches the
/// engine's lights, so the screen and the hardware — both fed from that frame — cannot drift apart.
@Suite struct PracticeLightSessionTests {
    private let palette = LightPalette()

    private func song() -> PracticeSong {
        PracticeSong(title: "t", ticksPerQuarter: 480, steps: [
            PracticeStep(tick: 0, notes: [PracticeNote(pitch: 46, hand: .left), PracticeNote(pitch: 69, hand: .right)]),
            PracticeStep(tick: 480, notes: [PracticeNote(pitch: 57, hand: .left), PracticeNote(pitch: 62, hand: .right)]),
        ])
    }

    private func lit(_ frame: LightGuideFrame) -> [UInt8: GuideColor] {
        var out: [UInt8: GuideColor] = [:]
        for p in UInt8(0)...UInt8(127) { if let c = frame[p] { out[p] = c } }
        return out
    }

    /// The invariant itself: frame == engine lights (+ flashes only while waiting).
    private func expectConsistent(_ session: PracticeLightSession, flashes: [UInt8] = [], sourceLocation: SourceLocation = #_sourceLocation) {
        var expected = LightGuideFrame(lights: session.engine.lights, palette: palette).colors
        if case .waiting = session.engine.state {
            for p in flashes where session.engine.lights[p] == nil { expected[Int(p)] = palette.wrongNote }
        }
        #expect(session.current.frame.colors == expected, sourceLocation: sourceLocation)
    }

    @Test func everyOperationReturnsANewConsistentFrame() {
        var s = PracticeLightSession(song: song())
        var last = s.current.sequence
        func step(_ composed: LightGuideDisplay.Composed, _ flashes: [UInt8] = []) {
            #expect(composed == s.current)
            #expect(composed.sequence == last + 1)
            last = composed.sequence
            expectConsistent(s, flashes: flashes)
        }
        step(s.start(now: 0))
        #expect(lit(s.current.frame) == [46: palette.leftTarget, 69: palette.rightTarget])
        step(s.handle(.noteOn(pitch: 69, velocity: 80), now: 0).frame)          // partial
        step(s.handle(.noteOn(pitch: 70, velocity: 80), now: 0).frame, [70])     // wrong note flashes
        step(s.handle(.noteOff(pitch: 70), now: 0).frame, [70])
        step(s.refresh(now: 1))                                                   // flash expired
        step(s.handle(.noteOn(pitch: 46, velocity: 80), now: 1).frame)           // next step
        #expect(lit(s.current.frame) == [57: palette.leftTarget, 62: palette.rightTarget])
        step(s.seek(to: 0, now: 1))
        step(s.setOptions(PracticeOptions(chordMode: .accumulate, showNextStepPreview: true), now: 1))
        #expect(lit(s.current.frame)[62] == palette.rightPreview)
        step(s.stop(now: 1))
        #expect(s.current.frame.isDark)
        step(s.reset(now: 1))
        step(s.replaceSong(song(), now: 1))
    }

    @Test func wrongNoteResultIsReportedAndFlashIsInTheSameFrame() {
        var s = PracticeLightSession(song: song())
        s.start(now: 0)
        let r = s.handle(.noteOn(pitch: 70, velocity: 80), now: 0)
        #expect(r.result == .wrongNote(70))
        #expect(lit(r.frame.frame)[70] == palette.wrongNote)
        #expect(s.nextFlashExpiry != nil)
    }

    @Test func stopResetAndSongChangeDropPendingFlashes() {
        for action in ["stop", "reset", "song"] {
            var s = PracticeLightSession(song: song())
            s.start(now: 0)
            s.handle(.noteOn(pitch: 70, velocity: 80), now: 0)
            switch action {
            case "stop": s.stop(now: 0.1)
            case "reset": s.reset(now: 0.1)
            default: s.replaceSong(song(), now: 0.1)
            }
            s.start(now: 0.15) // restarted well within the old flash's 0.35 s
            #expect(lit(s.current.frame)[70] == nil, "\(action) must not carry the old flash over")
            #expect(s.nextFlashExpiry == nil)
        }
    }

    @Test func releasingHeldKeysAfterDeviceLossUpdatesTheFrame() {
        var s = PracticeLightSession(song: song(), options: PracticeOptions(chordMode: .holdTogether))
        s.start(now: 0)
        s.handle(.noteOn(pitch: 69, velocity: 80), now: 0)
        #expect(lit(s.current.frame)[69] == palette.satisfied)
        let before = s.current.sequence
        let composed = s.releaseAll(now: 0)
        #expect(composed.sequence == before + 1)
        #expect(lit(composed.frame)[69] == palette.rightTarget) // no longer held → target again
        expectConsistent(s)
    }

    @Test func finishedIsDark() {
        var s = PracticeLightSession(song: song())
        s.start(now: 0)
        for p: UInt8 in [46, 69, 57, 62] { s.handle(.noteOn(pitch: p, velocity: 80), now: 0) }
        #expect(s.engine.state == .finished)
        #expect(s.current.frame.isDark)
    }

    @Test func nextFlashExpiryTracksTheEarliestFlash() {
        var s = PracticeLightSession(song: song())
        s.start(now: 0)
        s.handle(.noteOn(pitch: 70, velocity: 80), now: 1)
        s.handle(.noteOn(pitch: 71, velocity: 80), now: 1.2)
        #expect(abs((s.nextFlashExpiry ?? 0) - 1.35) < 1e-9)
        s.refresh(now: 1.4)
        #expect(abs((s.nextFlashExpiry ?? 0) - 1.55) < 1e-9)
    }
}
