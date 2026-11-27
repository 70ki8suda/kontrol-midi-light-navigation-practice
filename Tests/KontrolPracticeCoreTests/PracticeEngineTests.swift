import Testing
@testable import KontrolPracticeCore

private func song(_ steps: [[UInt8]]) -> PracticeSong {
    PracticeSong(
        title: "test",
        ticksPerQuarter: 480,
        steps: steps.enumerated().map { i, notes in
            PracticeStep(tick: i * 480, notes: notes.map { PracticeNote(pitch: $0, hand: .right) })
        }
    )
}

@Suite struct PracticeEngineTests {
    @Test func idleBeforeStartAndNoLights() {
        let engine = PracticeEngine(song: song([[60], [62]]))
        #expect(engine.state == .idle)
        #expect(engine.lights.isEmpty)
    }

    @Test func singleNotesAdvanceInOrder() {
        var engine = PracticeEngine(song: song([[60], [62], [64]]))
        engine.start()
        #expect(engine.state == .waiting(step: 0))
        #expect(engine.lights[60] == .target(.right))

        #expect(engine.handle(.noteOn(pitch: 60, velocity: 90)) == .advanced(to: 1))
        #expect(engine.lights[60] == nil)
        #expect(engine.lights[62] == .target(.right))

        _ = engine.handle(.noteOn(pitch: 62, velocity: 90))
        #expect(engine.handle(.noteOn(pitch: 64, velocity: 90)) == .finished)
        #expect(engine.state == .finished)
        #expect(engine.lights.isEmpty)
    }

    @Test func wrongNoteDoesNotAdvanceAndIsCounted() {
        var engine = PracticeEngine(song: song([[60], [62]]))
        engine.start()
        #expect(engine.handle(.noteOn(pitch: 61, velocity: 90)) == .wrongNote(61))
        #expect(engine.state == .waiting(step: 0))
        #expect(engine.stats.wrongNotes == 1)
    }

    @Test func chordWaitsForAllNotesAndShowsProgress() {
        var engine = PracticeEngine(song: song([[60, 64, 67], [72]]))
        engine.start()
        #expect(engine.handle(.noteOn(pitch: 64, velocity: 90)) == .partial)
        #expect(engine.lights[64] == .satisfied(.right))
        #expect(engine.lights[60] == .target(.right))
        _ = engine.handle(.noteOn(pitch: 60, velocity: 90))
        #expect(engine.state == .waiting(step: 0))
        #expect(engine.handle(.noteOn(pitch: 67, velocity: 90)) == .advanced(to: 1))
    }

    @Test func repeatedSameNoteRequiresFreshStrike() {
        var engine = PracticeEngine(song: song([[60], [60], [62]]))
        engine.start()
        _ = engine.handle(.noteOn(pitch: 60, velocity: 90))
        #expect(engine.state == .waiting(step: 1))
        // Still holding the key, or the pedal is down: nothing should advance.
        _ = engine.handle(.sustain(on: true))
        #expect(engine.state == .waiting(step: 1))
        _ = engine.handle(.noteOff(pitch: 60))
        #expect(engine.state == .waiting(step: 1))
        #expect(engine.handle(.noteOn(pitch: 60, velocity: 80)) == .advanced(to: 2))
    }

    @Test func repeatedNoteWorksEvenIfNoteOffWasDropped() {
        var engine = PracticeEngine(song: song([[60], [60]]))
        engine.start()
        _ = engine.handle(.noteOn(pitch: 60, velocity: 90))
        // note-off lost; a second note-on still counts as a new strike
        #expect(engine.handle(.noteOn(pitch: 60, velocity: 90)) == .finished)
    }

    @Test func chordNoteHeldFromPreviousStepMustBeRestruck() {
        var engine = PracticeEngine(song: song([[60], [60, 64]]))
        engine.start()
        _ = engine.handle(.noteOn(pitch: 60, velocity: 90))
        #expect(engine.handle(.noteOn(pitch: 64, velocity: 90)) == .partial)
        #expect(engine.handle(.noteOn(pitch: 60, velocity: 90)) == .finished)
    }

    @Test func simultaneousModeRequiresAllHeldTogether() {
        var engine = PracticeEngine(song: song([[60, 64], [72]]), options: .init(chordMode: .holdTogether))
        engine.start()
        _ = engine.handle(.noteOn(pitch: 60, velocity: 90))
        _ = engine.handle(.noteOff(pitch: 60))
        #expect(engine.handle(.noteOn(pitch: 64, velocity: 90)) == .partial)
        #expect(engine.lights[60] == .target(.right))
        #expect(engine.handle(.noteOn(pitch: 60, velocity: 90)) == .advanced(to: 1))
    }

    @Test func sustainPedalDoesNotCountAsHoldInHoldTogetherMode() {
        var engine = PracticeEngine(song: song([[60, 64]]), options: .init(chordMode: .holdTogether))
        engine.start()
        _ = engine.handle(.sustain(on: true))
        _ = engine.handle(.noteOn(pitch: 60, velocity: 90))
        _ = engine.handle(.noteOff(pitch: 60))
        #expect(engine.handle(.noteOn(pitch: 64, velocity: 90)) == .partial)
    }

    @Test func stopClearsLightsAndResetReturnsToStart() {
        var engine = PracticeEngine(song: song([[60], [62]]))
        engine.start()
        _ = engine.handle(.noteOn(pitch: 60, velocity: 90))
        engine.stop()
        #expect(engine.state == .stopped(step: 1))
        #expect(engine.lights.isEmpty)
        #expect(engine.handle(.noteOn(pitch: 62, velocity: 90)) == .ignored)
        engine.start()
        #expect(engine.state == .waiting(step: 1))
        engine.reset()
        #expect(engine.state == .idle)
        #expect(engine.lights.isEmpty)
        #expect(engine.stats == PracticeStats())
    }

    @Test func seekJumpsToStepAndClearsProgress() {
        var engine = PracticeEngine(song: song([[60, 64], [62], [65]]))
        engine.start()
        _ = engine.handle(.noteOn(pitch: 60, velocity: 90))
        engine.seek(to: 2)
        #expect(engine.state == .waiting(step: 2))
        #expect(engine.lights == [65: .target(.right)])
        engine.seek(to: 99)
        #expect(engine.state == .waiting(step: 2))
    }

    @Test func previewOfNextStepIsShownDimmedWhenEnabled() {
        var engine = PracticeEngine(song: song([[60], [62]]), options: .init(showNextStepPreview: true))
        engine.start()
        #expect(engine.lights[62] == .preview(.right))
        #expect(engine.lights[60] == .target(.right))
    }

    @Test func previewNeverOverridesCurrentTarget() {
        var engine = PracticeEngine(song: song([[60], [60]]), options: .init(showNextStepPreview: true))
        engine.start()
        #expect(engine.lights[60] == .target(.right))
    }

    @Test func emptySongFinishesImmediately() {
        var engine = PracticeEngine(song: PracticeSong(title: "e", ticksPerQuarter: 480, steps: []))
        engine.start()
        #expect(engine.state == .finished)
    }

    @Test func zeroVelocityNoteOnIsNotAStrike() {
        var engine = PracticeEngine(song: song([[60]]))
        engine.start()
        #expect(engine.handle(.noteOn(pitch: 60, velocity: 0)) == .ignored)
        #expect(engine.state == .waiting(step: 0))
    }

    @Test func handFilterSkipsStepsWithNoRemainingNotes() {
        let s = PracticeSong(title: "h", ticksPerQuarter: 480, steps: [
            PracticeStep(tick: 0, notes: [PracticeNote(pitch: 48, hand: .left)]),
            PracticeStep(tick: 480, notes: [PracticeNote(pitch: 60, hand: .right), PracticeNote(pitch: 43, hand: .left)]),
        ])
        var engine = PracticeEngine(song: s.filtered(hands: [.right]))
        engine.start()
        #expect(engine.state == .waiting(step: 0))
        #expect(engine.lights == [60: .target(.right)])
    }

    @Test func positionReportsProgress() {
        var engine = PracticeEngine(song: song([[60], [62], [64], [65]]))
        engine.start()
        _ = engine.handle(.noteOn(pitch: 60, velocity: 1))
        #expect(engine.position.stepIndex == 1)
        #expect(engine.position.stepCount == 4)
        #expect(engine.position.measure == 1)
        #expect(engine.position.beat == 2)
    }

    @Test func releaseAllForgetsStuckKeysAfterDisconnect() {
        var engine = PracticeEngine(song: song([[60, 64]]), options: .init(chordMode: .holdTogether))
        engine.start()
        _ = engine.handle(.noteOn(pitch: 60, velocity: 90)) // note-off for 60 lost (cable pulled)
        engine.releaseAll()
        #expect(engine.handle(.noteOn(pitch: 64, velocity: 90)) == .partial)
        #expect(engine.handle(.noteOn(pitch: 60, velocity: 90)) == .finished)
    }
}
