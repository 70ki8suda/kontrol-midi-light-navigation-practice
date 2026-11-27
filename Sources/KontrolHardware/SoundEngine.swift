import AVFoundation
import Foundation

/// Plays notes with macOS's built-in General MIDI sound bank (no third-party samples bundled).
/// The Kontrol S61 has no sound of its own, so this is what makes the practice audible.
public final class SoundEngine: @unchecked Sendable {
    public static let systemSoundBank = URL(fileURLWithPath: "/System/Library/Components/CoreAudio.component/Contents/Resources/gs_instruments.dls")

    private let engine = AVAudioEngine()
    private let sampler = AVAudioUnitSampler()
    private let lock = NSLock()
    public private(set) var isRunning = false
    public private(set) var lastError: String?
    public var volume: Float {
        get { sampler.volume }
        set { sampler.volume = newValue }
    }

    public init() {}

    @discardableResult
    public func start(program: UInt8 = 0) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard !isRunning else { return true }
        engine.attach(sampler)
        engine.connect(sampler, to: engine.mainMixerNode, format: nil)
        do {
            if FileManager.default.fileExists(atPath: Self.systemSoundBank.path) {
                try sampler.loadSoundBankInstrument(at: Self.systemSoundBank, program: program,
                                                    bankMSB: UInt8(kAUSampler_DefaultMelodicBankMSB), bankLSB: UInt8(kAUSampler_DefaultBankLSB))
            }
            // If the bank is missing the sampler still plays its default sine-like tone.
            try engine.start()
            isRunning = true
            lastError = nil
        } catch {
            lastError = "\(error)"
            isRunning = false
        }
        return isRunning
    }

    public func stop() {
        lock.lock(); defer { lock.unlock() }
        guard isRunning else { return }
        allNotesOff()
        engine.stop()
        isRunning = false
    }

    public func play(_ message: MIDIMessage) {
        guard isRunning else { return }
        switch message {
        case .noteOn(_, let p, let v): sampler.startNote(p, withVelocity: v, onChannel: 0)
        case .noteOff(_, let p): sampler.stopNote(p, onChannel: 0)
        case .controlChange(_, let c, let v): sampler.sendController(c, withValue: v, onChannel: 0)
        case .other: break
        }
    }

    /// Short demonstration of a chord / note (used by the "listen" button).
    public func preview(_ pitches: [UInt8], duration: TimeInterval = 0.6) {
        guard isRunning else { return }
        for p in pitches { sampler.startNote(p, withVelocity: 80, onChannel: 0) }
        DispatchQueue.global().asyncAfter(deadline: .now() + duration) { [weak self] in
            for p in pitches { self?.sampler.stopNote(p, onChannel: 0) }
        }
    }

    public func allNotesOff() {
        sampler.sendController(64, withValue: 0, onChannel: 0)
        sampler.sendController(123, withValue: 0, onChannel: 0)
        for p in UInt8(0)...UInt8(127) { sampler.stopNote(p, onChannel: 0) }
    }
}
