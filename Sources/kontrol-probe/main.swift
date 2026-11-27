import Darwin
import Foundation
import KontrolHardware
import KontrolPracticeCore

// kontrol-probe — hardware probe and terminal practice runner.
// Unofficial; not affiliated with Native Instruments.

setvbuf(stdout, nil, _IOLBF, 0)
let startTime = Date()

func log(_ text: String) {
    print(String(format: "[%7.3f] ", Date().timeIntervalSince(startTime)) + text)
}

func usage() -> Never {
    print("""
    kontrol-probe — Kontrol S-Series MK3 light-guide probe (unofficial)

    USAGE
      kontrol-probe status [--hello]       List MIDI sources; --hello also asks the NI service
                                           which devices it sees (read-only, no LEDs touched)
      kontrol-probe scale [options]        Light C4, wait for it, then D4 … up to C5
      kontrol-probe practice <file.mid|sample:N> [options]
                                           Wait-mode practice in the terminal
      kontrol-probe palette [--seconds N] [--raw 0x2C,0x2D,…]
                                           Show colour samples across the keys
      kontrol-probe light <notes…> [--left C3,E3] [--raw C#3=1d,…] [--seconds N]
                                           Light exactly these keys (right colour; --left in left colour)
      kontrol-probe listen [--seconds N]   Print incoming notes only (no LEDs), e.g. to find the leftmost key
      kontrol-probe inspect <file.mid|sample:N> [--from N] [--steps N]
                                           Read-only: steps → lights → bytes that would be sent
      kontrol-probe samples list | samples export <dir>

    OPTIONS
      --sim              No hardware: type note names (C4, F#3, 60) on stdin, LEDs printed only
      --source <name|id> MIDI source (default: Kontrol "Main" port, else all sources)
      --from <note> --to <note>   Range for `scale` (default C4…C5)
      --hand left|right|both      Hands to practise (default both)
      --hold             Chords must be held together (default: strike in any order)
      --preview          Also show the next step dimmed
      --sound            Play notes with the built-in macOS piano
    """)
    exit(2)
}

var args = Array(CommandLine.arguments.dropFirst())
guard let command = args.first else { usage() }
args.removeFirst()

func flag(_ name: String) -> Bool {
    if let i = args.firstIndex(of: name) { args.remove(at: i); return true }
    return false
}

func option(_ name: String) -> String? {
    guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
    let v = args[i + 1]
    args.removeSubrange(i...(i + 1))
    return v
}

// MARK: - Shared session

final class TerminalSession: @unchecked Sendable {
    let simulate: Bool
    let lightGuide: LightGuideOutput
    var engine: PracticeEngine
    var input: MIDIInput?
    let sound: SoundEngine?
    var lastLightTime = Date()
    var hadInput = false
    var lightStarted = false
    let onFinish: () -> Void

    init(song: PracticeSong, options: PracticeOptions, simulate: Bool, source: String?, sound: Bool, onFinish: @escaping () -> Void) {
        self.simulate = simulate
        self.engine = PracticeEngine(song: song, options: options)
        self.onFinish = onFinish
        self.sound = sound ? SoundEngine() : nil
        if simulate {
            lightGuide = SimulatedLightGuide()
        } else {
            lightGuide = ODRLightGuide(log: { log($0) })
        }
        lightGuide.setStatusHandler { status in log("light guide status: \(status)") }

        if let s = self.sound {
            log(s.start() ? "sound: built-in piano ready" : "sound: unavailable (\(s.lastError ?? "?"))")
        }

        if !simulate {
            do {
                let midi = try MIDIInput(clientName: "kontrol-probe")
                midi.onSourcesChanged = { [weak self] all, connected in
                    DispatchQueue.main.async {
                        guard let self else { return }
                        log("MIDI sources: \(all.map(\.name)) — listening to: \(connected.map(\.name))")
                        // Only a keyboard coming back (re-plug / wake) needs a fresh LED session;
                        // unrelated ports appearing (e.g. a DAW's virtual port) must not churn it.
                        if !self.hadInput && !connected.isEmpty && self.lightStarted { self.lightGuide.reconnect() }
                        self.hadInput = !connected.isEmpty
                    }
                }
                midi.onMessage = { [weak self] message, source in
                    self?.sound?.play(message)
                    DispatchQueue.main.async { self?.receive(message, from: source.name) }
                }
                if let source {
                    let sources = MIDIInput.availableSources()
                    if let match = sources.first(where: { "\($0.uniqueID)" == source || $0.name.localizedCaseInsensitiveContains(source) }) {
                        midi.selection = .source(uniqueID: match.uniqueID, name: match.name)
                    } else {
                        log("no MIDI source matches '\(source)'; available: \(sources.map(\.name))")
                        midi.selection = .auto
                    }
                } else {
                    midi.selection = .auto
                }
                input = midi
            } catch {
                log("MIDI unavailable: \(error)")
            }
        }
    }

    func begin() {
        lightStarted = true
        lightGuide.start()
        engine.start()
        render(reason: "start")
        if simulate { readStdin() }
    }

    func receive(_ message: MIDIMessage, from source: String) {
        guard let practice = message.practiceInput else { return }
        if case .noteOn(_, let p, let v) = message {
            log(String(format: "MIDI note-on  %@ (%d) vel %d from %@  (+%.0f ms since LEDs updated)", NoteName.name(p), p, v, source, Date().timeIntervalSince(lastLightTime) * 1000))
        } else if case .noteOff(_, let p) = message {
            log("MIDI note-off \(NoteName.name(p)) (\(p))")
        } else if case .sustain(let on) = practice {
            log("MIDI sustain \(on ? "down" : "up")")
        }
        let result = engine.handle(practice)
        switch result {
        case .wrongNote(let p): log("  ✗ \(NoteName.name(p)) is not in this step")
        case .partial: render(reason: "chord in progress")
        case .advanced: render(reason: "advanced")
        case .finished:
            render(reason: "finished")
            log("🎉 finished — correct \(engine.stats.correctNotes), wrong \(engine.stats.wrongNotes)")
            onFinish()
        case .ignored: break
        }
    }

    func render(reason: String) {
        let lights = engine.lights
        lightGuide.show(LightGuideFrame(lights: lights))
        lastLightTime = Date()
        let pos = engine.position
        guard case .waiting = engine.state else { return }
        let targets = lights.filter { if case .target = $0.value { return true } else { return false } }.keys.sorted()
        let names = targets.map { p -> String in
            let hand = engine.song.steps[pos.stepIndex].hand(for: p) == .left ? "L" : "R"
            return "\(NoteName.name(p))(\(hand))"
        }
        log("step \(pos.stepIndex + 1)/\(pos.stepCount)  measure \(pos.measure) beat \(pos.beat)  → press: \(names.joined(separator: " "))")
    }

    func readStdin() {
        log("simulation: type note names (e.g. C4 or 60), several per line for chords, 'q' to quit")
        Thread {
            while let line = readLine() {
                let tokens = line.split(separator: " ").map(String.init)
                if tokens.first == "q" { DispatchQueue.main.async { self.onFinish() }; return }
                for t in tokens {
                    guard let p = NoteName.parse(t) else { log("? \(t)"); continue }
                    DispatchQueue.main.async {
                        self.receive(.noteOn(channel: 0, pitch: p, velocity: 90), from: "stdin")
                        self.receive(.noteOff(channel: 0, pitch: p), from: "stdin")
                    }
                }
            }
            DispatchQueue.main.async { self.onFinish() }
        }.start()
    }

    func end() {
        log("turning LEDs off…")
        lightGuide.shutdown()
        sound?.stop()
    }
}

var activeSession: TerminalSession?

func installSignalHandlers() {
    for sig in [SIGINT, SIGTERM] {
        signal(sig, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
        source.setEventHandler {
            activeSession?.end()
            exit(130)
        }
        source.resume()
        signalSources.append(source)
    }
}
var signalSources: [DispatchSourceSignal] = []

func runSession(_ song: PracticeSong) -> Never {
    let options = PracticeOptions(chordMode: flag("--hold") ? .holdTogether : .accumulate, showNextStepPreview: flag("--preview"))
    let simulate = flag("--sim")
    let sound = flag("--sound")
    let source = option("--source")
    var song = song
    switch option("--hand") {
    case "left": song = song.filtered(hands: [.left])
    case "right": song = song.filtered(hands: [.right])
    default: break
    }
    log("song: \(song.title) — \(song.steps.count) steps\(simulate ? " [simulation]" : "")")
    let session = TerminalSession(song: song, options: options, simulate: simulate, source: source, sound: sound) {
        activeSession?.end()
        exit(0)
    }
    activeSession = session
    installSignalHandlers()
    // Give CoreMIDI a moment to report sources before the first step is lit.
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { session.begin() }
    RunLoop.main.run()
    exit(0)
}

func loadSong(_ spec: String) -> PracticeSong {
    if spec.hasPrefix("sample:"), let n = Int(spec.dropFirst(7)), SampleSongs.all.indices.contains(n - 1) {
        return SampleSongs.all[n - 1].practiceSong()
    }
    do {
        let url = URL(fileURLWithPath: spec)
        let file = try MIDIFile(contentsOf: url)
        return SongBuilder.build(from: file, title: url.deletingPathExtension().lastPathComponent)
    } catch {
        print("cannot read \(spec): \(error)")
        exit(1)
    }
}

// MARK: - Commands

switch command {
case "status":
    let sources = MIDIInput.availableSources()
    print("MIDI sources (\(sources.count)):")
    for s in sources { print("  [\(s.uniqueID)] \(s.name)") }
    print("Auto selection would listen to: \(MIDISourceSelection.auto.resolve(in: sources).map(\.name))")
    let socketExists = FileManager.default.fileExists(atPath: ODRProtocol.socketPath)
    print("NI Hardware Connection Service socket: \(socketExists ? "present" : "missing") (\(ODRProtocol.socketPath))")
    if flag("--hello") {
        do {
            let info = try ODRLightGuide.queryService()
            print("Service agent \(info.agentVersion), IPC \(info.ipcProtocolVersion); symbols \(info.symbols)")
            print("Devices reported by the service (\(info.devices.count)):")
            for d in info.devices {
                print("  \(d.product) pid=0x\(String(d.productID, radix: 16)) serial=\(d.serial.prefix(3))… \(d.model.map { "→ \($0.displayName), keys \(NoteName.name($0.keyRange.lowerBound))–\(NoteName.name($0.keyRange.upperBound))" } ?? "")")
            }
            if info.preferredKontrolMK3 == nil { print("No Kontrol MK3 connected (light guide will stay unavailable).") }
            if let grep = option("--symbols") {
                let matches = info.symbolNames.enumerated().filter { $0.element.lowercased().contains(grep.lowercased()) }
                print("Symbols containing '\(grep)' (\(matches.count)):")
                for (i, name) in matches { print("  \(i) \(name)") }
            }
        } catch {
            print("Service query failed: \(error)")
        }
    }

case "scale":
    let from = option("--from").flatMap(NoteName.parse) ?? 60
    let to = option("--to").flatMap(NoteName.parse) ?? 72
    let major: Set<Int> = [0, 2, 4, 5, 7, 9, 11]
    let pitches = (Int(from)...Int(max(from, to))).filter { major.contains(($0 - Int(from) % 12 + 12) % 12) || $0 == Int(from) }
    let steps = pitches.enumerated().map { i, p in PracticeStep(tick: i * 480, notes: [PracticeNote(pitch: UInt8(p), hand: .right)]) }
    runSession(PracticeSong(title: "Probe scale \(NoteName.name(from))–\(NoteName.name(to))", ticksPerQuarter: 480, steps: steps))

case "practice":
    guard let spec = args.first, !spec.hasPrefix("--") else { usage() }
    args.removeFirst()
    runSession(loadSong(spec))

case "palette":
    let seconds = option("--seconds").flatMap(Double.init) ?? 10
    let raw = option("--raw")?.split(separator: ",").compactMap { UInt8($0.replacingOccurrences(of: "0x", with: ""), radix: 16) }
    let guide = ODRLightGuide(log: { log($0) })
    guide.setStatusHandler { log("light guide status: \($0)") }
    guide.start()
    var colours = [UInt8](repeating: 0, count: 128)
    let values: [UInt8] = raw ?? GuideColor.Hue.allCases.flatMap { [ODRColour.base($0), ODRColour.base($0) | 1, ODRColour.base($0) | 2, ODRColour.base($0) | 3] }
    for (i, v) in values.enumerated() where 36 + i < 128 {
        colours[36 + i] = v
        log("\(NoteName.name(UInt8(36 + i))) ← 0x\(String(v, radix: 16, uppercase: true))")
    }
    guide.showRaw(colours)
    activeSession = nil
    for sig in [SIGINT, SIGTERM] {
        signal(sig, SIG_IGN)
        let s = DispatchSource.makeSignalSource(signal: sig, queue: .main)
        s.setEventHandler { guide.shutdown(); exit(130) }
        s.resume()
        signalSources.append(s)
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + seconds) {
        log("done; LEDs off")
        guide.shutdown()
        exit(0)
    }
    RunLoop.main.run()

case "inspect":
    // Read-only diagnostic: show every layer between the MIDI file and the bytes sent to the service.
    guard let spec = args.first, !spec.hasPrefix("--") else { usage() }
    args.removeFirst()
    let limit = option("--steps").flatMap(Int.init) ?? 12
    let from = option("--from").flatMap(Int.init) ?? 1
    if !spec.hasPrefix("sample:") {
        let file = try MIDIFile(contentsOf: URL(fileURLWithPath: spec))
        print("SMF format \(file.format), ticksPerQuarter \(file.ticksPerQuarter), notes \(file.notes.count), chord tolerance \(Int(Double(file.ticksPerQuarter) / 24)) ticks")
        for t in SongBuilder.trackSummaries(for: file) { print("  track \(t.index) '\(t.name)' \(t.noteCount) notes hand=\(t.hand.map(\.rawValue) ?? "pitch-split")") }
        let onsets = Dictionary(grouping: file.notes, by: \.tick)
        print("  distinct onset ticks \(onsets.count); ticks with ≥2 notes \(onsets.values.filter { $0.count > 1 }.count)")
    }
    let song = loadSong(spec)
    let multi = song.steps.filter { $0.notes.count > 1 }.count
    print("steps \(song.steps.count); steps with ≥2 notes \(multi); max notes in a step \(song.steps.map(\.notes.count).max() ?? 0)")
    var engine = PracticeEngine(song: song)
    engine.start()
    if from > 1 { engine.seek(to: from - 1) }
    for _ in 0..<limit {
        guard case .waiting(let i) = engine.state else { break }
        let step = song.steps[i]
        let lights = engine.lights
        let bytes = ODRColour.bytes(for: LightGuideFrame(lights: lights))
        let lit = bytes.enumerated().filter { $0.element != 0 }.map { "\(NoteName.name(UInt8($0.offset)))=0x\(String($0.element, radix: 16))" }
        print(String(format: "step %3d tick %6d", i + 1, step.tick) + "  notes [\(step.notes.map { "\(NoteName.name($0.pitch))\($0.hand == .left ? "L" : "R")" }.joined(separator: " "))]  lights \(lights.count)  payload non-zero \(lit.count): \(lit.joined(separator: " "))")
        for n in step.notes { engine.handle(.noteOn(pitch: n.pitch, velocity: 80)) }
    }

case "light":
    // Light an exact set of keys: right-hand colour for the arguments, left-hand colour for --left.
    // Example: kontrol-probe light C4 E4 G4 --left C3,E3,G3 --seconds 120
    let seconds = option("--seconds").flatMap(Double.init) ?? 60
    let leftNotes = (option("--left") ?? "").split(separator: ",").compactMap { NoteName.parse(String($0)) }
    let rightNotes = args.compactMap(NoteName.parse)
    var lights: [UInt8: LightRole] = [:]
    for p in rightNotes { lights[p] = .target(.right) }
    for p in leftNotes { lights[p] = .target(.left) }
    let frame = LightGuideFrame(lights: lights)
    var bytes = ODRColour.bytes(for: frame)
    // --raw C#3=1d,D#3=1e : exact colour bytes per note (for palette / intensity experiments)
    for pair in (option("--raw") ?? "").split(separator: ",") {
        let kv = pair.split(separator: "=")
        guard kv.count == 2, let p = NoteName.parse(String(kv[0])), let v = UInt8(kv[1].replacingOccurrences(of: "0x", with: ""), radix: 16) else { continue }
        bytes[Int(p)] = v
    }
    log("sending 128-entry frame, non-zero: " + bytes.enumerated().filter { $0.element != 0 }.map { "\(NoteName.name(UInt8($0.offset)))=0x\(String($0.element, radix: 16))" }.joined(separator: " "))
    let guide = ODRLightGuide(log: { log($0) })
    guide.setStatusHandler { log("light guide status: \($0)") }
    guide.start()
    guide.showRaw(bytes)
    for sig in [SIGINT, SIGTERM] {
        signal(sig, SIG_IGN)
        let src = DispatchSource.makeSignalSource(signal: sig, queue: .main)
        src.setEventHandler { guide.shutdown(); log("LEDs off"); exit(130) }
        src.resume()
        signalSources.append(src)
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { guide.shutdown(); log("done; LEDs off"); exit(0) }
    RunLoop.main.run()

case "listen":
    // MIDI only (never touches LEDs): print every note so key positions / octave shift can be read off.
    let seconds = option("--seconds").flatMap(Double.init) ?? 120
    do {
        let midi = try MIDIInput(clientName: "kontrol-probe listen")
        midi.onSourcesChanged = { _, connected in log("listening to: \(connected.map(\.name))") }
        midi.onMessage = { message, source in
            if case .noteOn(_, let p, let v) = message { log("note-on \(NoteName.name(p)) (\(p)) vel \(v) from \(source.name)") }
        }
        midi.selection = .auto
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { exit(0) }
        withExtendedLifetime(midi) { RunLoop.main.run() }
    } catch {
        print("MIDI unavailable: \(error)")
    }

case "settings":
    // Read-only: ask the service for device properties/settings (no connect, no focus, no LEDs).
    func named(_ v: MsgPackValue, _ names: [String]) -> MsgPackValue {
        switch v {
        case .array(let a): return .array(a.map { named($0, names) })
        case .map(let pairs):
            return .map(pairs.map { k, val in
                if let i = k.intValue, names.indices.contains(i) { return (.string(names[i]), named(val, names)) }
                return (k, named(val, names))
            })
        default: return v
        }
    }
    do {
        let (info, results) = try ODRLightGuide.readOnlyRequests(["get_devices", "get_device_properties", "get_device_settings"]) { uuid, device in
            [.string(uuid.uuidString.lowercased())] + (device.map { [.string($0.serial)] } ?? [])
        }
        for (name, reply) in results {
            guard let reply else { print("\(name): no reply"); continue }
            var text = named(reply, info.symbolNames).description
            if let serial = info.preferredKontrolMK3?.serial { text = text.replacingOccurrences(of: serial, with: "<serial>") }
            print("\(name): \(text.prefix(4000))")
        }
    } catch {
        print("settings query failed: \(error)")
    }

case "samples":
    switch args.first {
    case "export":
        guard args.count >= 2 else { usage() }
        let dir = URL(fileURLWithPath: args[1], isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for s in SampleSongs.all {
            let url = dir.appendingPathComponent(s.fileName)
            do { try s.midiData().write(to: url); print("wrote \(url.path)") } catch { print("failed \(url.path): \(error)") }
        }
    default:
        for (i, s) in SampleSongs.all.enumerated() {
            print("sample:\(i + 1)  \(s.title) — \(s.summary) (\(s.practiceSong().steps.count) steps)")
        }
    }

default:
    usage()
}
