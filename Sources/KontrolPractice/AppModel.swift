import AppKit
import Foundation
import KontrolHardware
import KontrolPracticeCore

enum LightBackend: String, CaseIterable, Identifiable {
    case simulated, niService
    var id: String { rawValue }
    var label: String {
        switch self {
        case .simulated: return "模擬 / Simulated"
        case .niService: return "Kontrol MK3 (NI service, unofficial)"
        }
    }
}

enum SoundMode: Hashable, Identifiable {
    case off
    case builtInPiano
    case midiOut(uniqueID: Int32, name: String)
    var id: String {
        switch self {
        case .off: return "off"
        case .builtInPiano: return "piano"
        case .midiOut(let id, _): return "out-\(id)"
        }
    }
    var label: String {
        switch self {
        case .off: return "なし / Off"
        case .builtInPiano: return "内蔵ピアノ / Built-in piano"
        case .midiOut(_, let name): return "MIDI出力 → \(name)"
        }
    }
}

enum HandChoice: String, CaseIterable, Identifiable {
    case both, right, left
    var id: String { rawValue }
    var label: String {
        switch self {
        case .both: return "両手 / Both"
        case .right: return "右手 / Right"
        case .left: return "左手 / Left"
        }
    }
    var hands: Set<Hand> {
        switch self {
        case .both: return [.left, .right]
        case .right: return [.right]
        case .left: return [.left]
        }
    }
}

struct SongSource: Identifiable, Hashable {
    enum Kind: Hashable {
        case sample(Int)
        case file(URL)
    }
    var kind: Kind
    var title: String
    var id: String {
        switch kind {
        case .sample(let i): return "sample-\(i)"
        case .file(let url): return url.path
        }
    }
}

@MainActor
final class AppModel: ObservableObject {
    // Song
    @Published private(set) var songSources: [SongSource] = SampleSongs.all.enumerated().map { SongSource(kind: .sample($0.offset), title: $0.element.title) }
    @Published var selectedSongID: String = "sample-0" { didSet { if oldValue != selectedSongID { loadSelectedSong() } } }
    @Published private(set) var tracks: [SongBuilder.TrackSummary] = []
    @Published var excludedTracks: Set<Int> = [] { didSet { rebuildSong() } }
    @Published var handChoice: HandChoice = .both { didSet { rebuildSong() } }
    @Published var transpose: Int = 0 { didSet { rebuildSong() } }
    @Published private(set) var loadError: String?

    // Practice
    /// Practice state + the light frame derived from it. Every mutation returns the new frame,
    /// which `apply` hands to the screen and the hardware together.
    @Published private(set) var session = PracticeLightSession(song: PracticeSong(title: "", ticksPerQuarter: 480, steps: []))
    var engine: PracticeEngine { session.engine }
    @Published var chordMode: PracticeOptions.ChordMode = .accumulate { didSet { applyOptions() } }
    @Published var showPreview = false { didSet { applyOptions() } }
    @Published private(set) var pressedKeys: Set<UInt8> = []
    /// The frame the screen draws: always exactly the last frame sent to the light guide.
    @Published private(set) var displayed = LightGuideDisplay.Composed(sequence: 0, frame: .off)
    @Published private(set) var lastEvent = ""

    // Devices
    @Published var lightBackend: LightBackend = .simulated { didSet { if oldValue != lightBackend { switchLightBackend() } } }
    @Published private(set) var lightStatus: LightGuideStatus = .stopped
    @Published private(set) var midiSources: [MIDISourceInfo] = []
    @Published private(set) var listeningTo: [MIDISourceInfo] = []
    @Published var midiSelection: MIDISourceSelection = .auto { didSet { midiInput?.selection = midiSelection } }
    @Published private(set) var midiError: String?
    @Published var soundMode: SoundMode = .builtInPiano { didSet { applySoundMode() } }
    @Published private(set) var midiDestinations: [MIDISourceInfo] = []
    @Published private(set) var soundError: String?
    @Published var keyboardRange: ClosedRange<UInt8> = KontrolModel.s61.keyRange

    let palette = LightPalette()
    private var lightGuide: LightGuideOutput = SimulatedLightGuide()
    private var midiInput: MIDIInput?
    private var midiOutput: MIDIOutput?
    private let sound = SoundEngine()
    private var baseSong: PracticeSong?
    private var midiFile: MIDIFile?
    private var keyMonitor: Any?
    private var flashExpiryTask: Task<Void, Never>?

    init() {
        setUpMIDI()
        applySoundMode()
        switchLightBackend()
        loadSelectedSong()
        installComputerKeyboard()
        // Prefer real hardware when the service and a Kontrol port are both present.
        // (Read CoreMIDI directly: `midiSources` is filled asynchronously.)
        let env = ProcessInfo.processInfo.environment
        if env["KONTROL_FORCE_SIMULATION"] == nil,
           FileManager.default.fileExists(atPath: ODRProtocol.socketPath),
           MIDIInput.availableSources().contains(where: { $0.name.lowercased().contains("kontrol") }) {
            lightBackend = .niService
        }
        if let path = LaunchSong.path(arguments: CommandLine.arguments, environment: env) {
            openMIDIFile(URL(fileURLWithPath: path))
        }
        if env["KONTROL_SNAPSHOT_DEMO"] != nil {
            selectedSongID = "sample-2"
            showPreview = true
            start()
            receive(.noteOn(channel: 0, pitch: 64, velocity: 90), playSound: false)
        }
    }

    // MARK: Transport

    var isRunning: Bool { if case .waiting = engine.state { return true } else { return false } }

    func start() {
        apply(session.start())
    }

    func stop() {
        flashExpiryTask?.cancel()
        apply(session.stop())
    }

    func reset() {
        flashExpiryTask?.cancel()
        apply(session.reset())
    }

    func step(by delta: Int) {
        guard !engine.song.steps.isEmpty else { return }
        apply(session.seek(to: engine.currentStepIndex + delta))
    }

    func seek(to index: Int) {
        guard !engine.song.steps.isEmpty else { return }
        apply(session.seek(to: index))
    }

    private func applyOptions() {
        apply(session.setOptions(PracticeOptions(chordMode: chordMode, showNextStepPreview: showPreview)))
    }

    /// Play the notes the player is waiting on, so they can hear the target.
    func listen() {
        let index = engine.currentStepIndex
        guard index < engine.song.steps.count else { return }
        let pitches = engine.song.steps[index].notes.map(\.pitch)
        if case .midiOut = soundMode {
            pitches.forEach { midiOutput?.send(.noteOn(channel: 0, pitch: $0, velocity: 80)) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                pitches.forEach { self?.midiOutput?.send(.noteOff(channel: 0, pitch: $0)) }
            }
        } else {
            sound.preview(pitches)
        }
    }

    // MARK: Input

    /// Entry point for every note, whether from hardware, the on-screen keyboard or the computer keyboard.
    func receive(_ message: MIDIMessage, playSound: Bool) {
        if diagnostics != nil, message != .other { diag("midi \(message)") }
        if playSound { emitSound(message) }
        switch message {
        case .noteOn(_, let p, _): pressedKeys.insert(p)
        case .noteOff(_, let p): pressedKeys.remove(p)
        default: break
        }
        guard let input = message.practiceInput else { return }
        let (result, composed) = session.handle(input)
        apply(composed)
        switch result {
        case .wrongNote(let p):
            lastEvent = "✗ \(NoteName.name(p))"
            scheduleFlashExpiry()
        case .advanced, .partial:
            lastEvent = ""
        case .finished:
            lastEvent = "🎉 完了 / Finished"
        case .ignored:
            break
        }
    }

    private func emitSound(_ message: MIDIMessage) {
        switch soundMode {
        case .off: break
        case .builtInPiano: sound.play(message)
        case .midiOut: midiOutput?.send(message)
        }
    }

    /// Recompose once the earliest flash has expired, so screen and hardware drop it together.
    private func scheduleFlashExpiry() {
        flashExpiryTask?.cancel()
        guard let expiry = session.nextFlashExpiry else { return }
        let delay = max(0, expiry - Date().timeIntervalSinceReferenceDate) + 0.005
        flashExpiryTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            self.apply(self.session.refresh())
            self.scheduleFlashExpiry()
        }
    }

    var frame: LightGuideFrame { displayed.frame }

    /// Hand one composed frame to the screen and to the light guide — the only place either is updated.
    private func apply(_ composed: LightGuideDisplay.Composed) {
        displayed = composed
        if diagnostics != nil {
            let lit = composed.frame.colors.enumerated().compactMap { i, c in c.map { "\(NoteName.name(UInt8(i)))=0x\(String(ODRColour.byte(for: $0), radix: 16))" } }
            diag("push seq=\(composed.sequence) state=\(engine.state) step=\(engine.currentStepIndex + 1) lights=\(engine.lights.count) frame=\(lit.count) [\(lit.joined(separator: " "))]")
        }
        lightGuide.show(composed.frame, sequence: composed.sequence)
    }

    // MARK: Diagnostics (KONTROL_DIAG_LOG=/path/to/file)

    private let diagnostics: FileHandle? = {
        guard let path = ProcessInfo.processInfo.environment["KONTROL_DIAG_LOG"], !path.isEmpty else { return nil }
        FileManager.default.createFile(atPath: path, contents: nil)
        return FileHandle(forWritingAtPath: path)
    }()
    private let diagStart = Date()

    nonisolated private func diagLine(_ text: String, start: Date, handle: FileHandle?) {
        guard let handle else { return }
        handle.write(String(format: "[%8.3f] %@\n", Date().timeIntervalSince(start), text).data(using: .utf8)!)
    }

    private func diag(_ text: String) { diagLine(text, start: diagStart, handle: diagnostics) }

    // MARK: Songs

    func openMIDIFile(_ url: URL) {
        let source = SongSource(kind: .file(url), title: url.deletingPathExtension().lastPathComponent)
        if !songSources.contains(source) { songSources.append(source) }
        if selectedSongID == source.id { loadSelectedSong() } else { selectedSongID = source.id }
    }

    private func loadSelectedSong() {
        guard let source = songSources.first(where: { $0.id == selectedSongID }) else { return }
        loadError = nil
        do {
            switch source.kind {
            case .sample(let i): midiFile = try MIDIFile(data: SampleSongs.all[i].midiData())
            case .file(let url): midiFile = try MIDIFile(contentsOf: url)
            }
        } catch {
            loadError = "読み込めませんでした / Could not read MIDI file: \(error)"
            midiFile = nil
        }
        tracks = midiFile.map { SongBuilder.trackSummaries(for: $0) } ?? []
        excludedTracks = []
        baseSong = midiFile.map { SongBuilder.build(from: $0, title: source.title) }
        rebuildSong()
    }

    private func rebuildSong() {
        guard let midiFile, let source = songSources.first(where: { $0.id == selectedSongID }) else {
            flashExpiryTask?.cancel()
            apply(session.replaceSong(PracticeSong(title: "", ticksPerQuarter: 480, steps: [])))
            return
        }
        let included = Set(tracks.map(\.index)).subtracting(excludedTracks)
        let song = SongBuilder.build(from: midiFile, title: source.title, options: .init(includedTracks: included))
            .filtered(hands: handChoice.hands)
            .transposed(by: transpose)
        flashExpiryTask?.cancel()
        apply(session.replaceSong(song))
        lastEvent = ""
    }

    /// Notes that cannot be lit or played on the connected keyboard.
    var outOfRangeNotes: Int {
        engine.song.steps.reduce(0) { $0 + $1.notes.filter { !keyboardRange.contains($0.pitch) }.count }
    }

    /// Octave shift (in semitones) that best fits the song into the keyboard, or nil when it already fits.
    var suggestedTranspose: Int? {
        guard outOfRangeNotes > 0, let range = baseSong?.pitchRange else { return nil }
        for octaves in [0, -1, 1, -2, 2, -3, 3] {
            let lo = Int(range.lowerBound) + octaves * 12, hi = Int(range.upperBound) + octaves * 12
            if lo >= Int(keyboardRange.lowerBound) && hi <= Int(keyboardRange.upperBound) { return octaves * 12 }
        }
        return nil
    }

    // MARK: Devices

    private func switchLightBackend() {
        diag("light backend → \(lightBackend.rawValue)")
        lightGuide.shutdown()
        let guide: LightGuideOutput
        switch lightBackend {
        case .simulated: guide = SimulatedLightGuide()
        case .niService:
            let handle = diagnostics, start = diagStart
            let config = ODRLightGuide.Configuration(appVersion: AppInfo.version)
            guide = ODRLightGuide(configuration: config, log: { [weak self] text in
                self?.diagLine(text, start: start, handle: handle)
            })
        }
        guide.setStatusHandler { [weak self] status in
            Task { @MainActor in self?.lightStatus = status }
        }
        lightGuide = guide
        guide.start()
        // A new backend gets the frame the screen is already showing.
        guide.show(displayed.frame, sequence: displayed.sequence)
    }

    func reconnectLights() { lightGuide.reconnect() }

    private func setUpMIDI() {
        do {
            let input = try MIDIInput(clientName: "Kontrol Practice")
            input.onMessage = { [weak self] message, _ in
                // Keep CoreMIDI's order; judging happens on the main actor.
                DispatchQueue.main.async { self?.receive(message, playSound: true) }
            }
            input.onSourcesChanged = { [weak self] all, connected in
                DispatchQueue.main.async {
                    guard let self else { return }
                    let wasEmpty = self.listeningTo.isEmpty
                    let lostSource = connected.count < self.listeningTo.count
                    self.midiSources = all
                    self.listeningTo = connected
                    self.midiDestinations = MIDIOutput.availableDestinations()
                    // Keyboard came back (re-plug / wake): refresh the light-guide session too.
                    if wasEmpty && !connected.isEmpty && self.lightBackend == .niService { self.lightGuide.reconnect() }
                    if lostSource {
                        // Note-offs from a vanished device will never arrive.
                        self.pressedKeys.removeAll()
                        self.apply(self.session.releaseAll())
                        self.sound.allNotesOff()
                    }
                }
            }
            midiInput = input
            input.selection = midiSelection
            midiOutput = try MIDIOutput()
            midiDestinations = MIDIOutput.availableDestinations()
        } catch {
            midiError = "\(error)"
        }
    }

    func refreshMIDI() { midiInput?.refreshConnections() }

    private func applySoundMode() {
        soundError = nil
        switch soundMode {
        case .off:
            sound.stop()
            midiOutput?.setDestination(uniqueID: nil)
        case .builtInPiano:
            midiOutput?.setDestination(uniqueID: nil)
            if !sound.start() { soundError = sound.lastError }
        case .midiOut(let id, _):
            sound.stop()
            midiOutput?.setDestination(uniqueID: id)
        }
    }

    // MARK: Simulation input

    /// A W S E D F T G Y H U J K → C4…C5 (works whenever the window is focused, with or without hardware).
    private static let computerKeys: [String: UInt8] = ["a": 60, "w": 61, "s": 62, "e": 63, "d": 64, "f": 65, "t": 66, "g": 67, "y": 68, "h": 69, "u": 70, "j": 71, "k": 72, "o": 73, "l": 74]
    @Published var computerKeyboardOctave = 0

    private func installComputerKeyboard() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self] event in
            guard let self, !event.modifierFlags.contains(.command),
                  !(NSApp.keyWindow?.firstResponder is NSTextView) else { return event }
            let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
            if event.type == .keyDown, key == "z" { self.computerKeyboardOctave = max(-3, self.computerKeyboardOctave - 1); return nil }
            if event.type == .keyDown, key == "x" { self.computerKeyboardOctave = min(3, self.computerKeyboardOctave + 1); return nil }
            if event.type == .keyDown, key == " " { self.isRunning ? self.stop() : self.start(); return nil }
            guard let base = Self.computerKeys[key] else { return event }
            let pitch = UInt8(clamping: Int(base) + self.computerKeyboardOctave * 12)
            if event.type == .keyDown {
                if !event.isARepeat { self.receive(.noteOn(channel: 0, pitch: pitch, velocity: 90), playSound: true) }
            } else {
                self.receive(.noteOff(channel: 0, pitch: pitch), playSound: true)
            }
            return nil
        }
    }

    // MARK: Lifecycle

    /// Turns the keyboard dark and silences sound. Called on quit.
    func shutdown() {
        flashExpiryTask?.cancel()
        apply(session.stop())
        lightGuide.shutdown()
        sound.allNotesOff()
        sound.stop()
    }
}

enum AppInfo {
    static let version = "0.1.0"
}
