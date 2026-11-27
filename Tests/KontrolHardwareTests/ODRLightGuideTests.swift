import Darwin
import Foundation
import KontrolPracticeCore
import Testing
@testable import KontrolHardware

/// Emulates NIHardwareConnectionService closely enough to exercise the client end to end.
final class FakeODRService: @unchecked Sendable {
    let path: String
    let symbols = ODRSymbols(connectDevice: 5, requestFocus: 6, setLEDs: 7, midiAddressing: 8)
    var devices: [(String, String, Int)] = [("Komplete Kontrol S61 MK3", "SERIAL61", 0x2110)]
    /// Close each connection after this many LED writes (nil = never).
    var dropAfterLEDWrites: Int?

    private let listener: UnixSocket
    private let lock = NSLock()
    private var _messages: [(connection: Int, value: MsgPackValue)] = []
    private var _preambles: [[UInt8]] = []
    private var connections = 0
    private var stopped = false

    init() throws {
        path = NSTemporaryDirectory() + "odr-\(UUID().uuidString.prefix(8)).sock"
        listener = try UnixSocket.listen(path: path)
        Thread { [weak self] in self?.acceptLoop() }.start()
    }

    func stop() {
        lock.lock(); stopped = true; lock.unlock()
        unlink(path)
    }

    var messages: [(connection: Int, value: MsgPackValue)] { lock.lock(); defer { lock.unlock() }; return _messages }
    var preambles: [[UInt8]] { lock.lock(); defer { lock.unlock() }; return _preambles }

    /// Every decoded LED array (colour per note) in the order received, including ones the real
    /// service would reject.
    var allLEDWrites: [(connection: Int, colours: [UInt8])] {
        messages.compactMap { item in
            guard item.value[0] == .uint(2), item.value[1]?.intValue == symbols.setLEDs,
                  case .map(let pairs)? = item.value[2]?[2], let entries = pairs.first?.1.arrayValue else { return nil }
            return (item.connection, entries.map { UInt8($0[1]?.intValue ?? 0) })
        }
    }

    /// LED arrays the real service would apply. Like NIHardwareConnectionService, a frame containing a
    /// colour id (`byte >> 2`) outside `NI::NHL2::LEDColor` fails to parse and is dropped as a whole.
    var ledWrites: [(connection: Int, colours: [UInt8])] {
        allLEDWrites.filter { $0.colours.allSatisfy { ODRColourTests.serviceLEDColorIDs.contains($0 >> 2) } }
    }

    var focusRequests: Int { messages.filter { $0.value[1]?.intValue == symbols.requestFocus }.count }

    private func acceptLoop() {
        while true {
            lock.lock(); let done = stopped; lock.unlock()
            if done { return }
            var pfd = pollfd(fd: listener.fd, events: Int16(POLLIN), revents: 0)
            guard poll(&pfd, 1, 50) > 0, let conn = try? listener.accept() else { continue }
            lock.lock(); connections += 1; let id = connections; lock.unlock()
            Thread { [weak self] in self?.serve(conn, id: id) }.start()
        }
    }

    private func serve(_ conn: UnixSocket, id: Int) {
        conn.setTimeout(5)
        guard let preamble = try? conn.readExactly(16) else { return }
        lock.lock(); _preambles.append(preamble); lock.unlock()
        var decoder = ODRFrameDecoder()
        var ledWrites = 0
        while let bytes = try? conn.readSome(), !bytes.isEmpty {
            guard let values = try? decoder.feed(bytes) else { return }
            for v in values {
                lock.lock(); _messages.append((id, v)); lock.unlock()
                if v[2] == .string("instance_hello") {
                    try? conn.writeAll(ODRFrame.encode(MsgPack.encode(helloReply())))
                    // Unsolicited notification, as the real service sends them.
                    try? conn.writeAll(ODRFrame.encode(MsgPack.encode(.array([.uint(2), .uint(99), .array([])]))))
                } else if v[0] == .uint(0), v[2]?.intValue == symbols.connectDevice {
                    let ok = devices.contains { $0.1 == v[3]?[1]?.stringValue }
                    try? conn.writeAll(ODRFrame.encode(MsgPack.encode(.array([.uint(1), v[1]!, .nil, .bool(ok)]))))
                } else if v[1]?.intValue == symbols.setLEDs {
                    ledWrites += 1
                    if let limit = dropAfterLEDWrites, ledWrites >= limit {
                        conn.close()
                        return
                    }
                }
            }
        }
    }

    private func helloReply() -> MsgPackValue {
        var registry = (0..<20).map { MsgPackValue.string("unused\($0)") }
        registry[symbols.connectDevice] = .string("connect_device")
        registry[symbols.requestFocus] = .string("client_request_focus")
        registry[symbols.setLEDs] = .string("client_lightguide_set_leds")
        registry[symbols.midiAddressing] = .string("client_midi_addressing")
        return .array([.uint(1), .uint(0), .nil, .map([
            (.string("agent_version"), .string("2.1.5")),
            (.string("ipc_protocol_version"), .string("2.2.0")),
            (.string("available_devices"), .array(devices.map { p, s, pid in
                .map([(.string("product"), .string(p)), (.string("serialnumber"), .string(s)),
                      (.string("vendorID"), .uint(0x17CC)), (.string("productID"), .uint(UInt64(pid)))])
            })),
            (.string("symbol_registry"), .array(registry)),
        ])])
    }
}

final class StatusRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var _statuses: [LightGuideStatus] = []
    var statuses: [LightGuideStatus] { lock.lock(); defer { lock.unlock() }; return _statuses }
    func record(_ s: LightGuideStatus) { lock.lock(); _statuses.append(s); lock.unlock() }
}

private func waitUntil(_ timeout: TimeInterval = 3, _ condition: () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if condition() { return true }
        usleep(10_000)
    }
    return condition()
}

@Suite(.serialized) struct ODRLightGuideTests {
    private func makeClient(_ service: FakeODRService, keepAlive: TimeInterval = 5) -> (ODRLightGuide, StatusRecorder) {
        let client = ODRLightGuide(configuration: .init(socketPath: service.path, timeout: 1, keepAliveInterval: keepAlive))
        let recorder = StatusRecorder()
        client.setStatusHandler { recorder.record($0) }
        return (client, recorder)
    }

    @Test func connectsClearsStaleLEDsThenLightsRequestedKeys() throws {
        let service = try FakeODRService()
        defer { service.stop() }
        let (client, statuses) = makeClient(service)
        client.start()
        #expect(waitUntil { statuses.statuses.contains { $0.isConnected } })
        #expect(service.preambles.count == 1 && service.preambles[0].count == 16)
        // First write after connecting blanks whatever the previous client left lit.
        #expect(waitUntil { !service.ledWrites.isEmpty })
        #expect(service.ledWrites[0].colours == [UInt8](repeating: 0, count: 128))

        client.show(LightGuideFrame(lights: [60: .target(.right), 48: .target(.left)]))
        #expect(waitUntil { service.ledWrites.count >= 2 })
        let colours = service.ledWrites.last!.colours
        #expect(colours[60] == 0x2C)
        #expect(colours[48] == 0x1C)
        #expect(colours.enumerated().filter { $0.element != 0 }.count == 2)
        // Focus is requested before every LED write.
        #expect(service.focusRequests >= service.ledWrites.count)
        client.shutdown()
    }

    @Test func shutdownTurnsEverythingOff() throws {
        let service = try FakeODRService()
        defer { service.stop() }
        let (client, statuses) = makeClient(service)
        client.start()
        #expect(waitUntil { statuses.statuses.contains { $0.isConnected } })
        client.show(LightGuideFrame(lights: [72: .target(.right)]))
        client.sync()
        client.shutdown()
        #expect(waitUntil { service.ledWrites.last?.colours == [UInt8](repeating: 0, count: 128) && service.ledWrites.count >= 3 })
        #expect(statuses.statuses.last == .stopped)
    }

    @Test func reconnectsAfterServiceDropsAndRestoresFrame() throws {
        let service = try FakeODRService()
        service.dropAfterLEDWrites = 2
        defer { service.stop() }
        let (client, statuses) = makeClient(service, keepAlive: 0.1)
        client.start()
        #expect(waitUntil { statuses.statuses.contains { $0.isConnected } })
        client.show(LightGuideFrame(lights: [64: .target(.right)]))
        // Connection 1 dies after the 2nd write; the keep-alive must reconnect and resend key 64.
        #expect(waitUntil { service.ledWrites.contains { $0.connection >= 2 && $0.colours[64] == 0x2C } })
        client.shutdown()
    }

    @Test func reportsUnavailableWithoutMK3() throws {
        let service = try FakeODRService()
        service.devices = [("Maschine Mikro", "M1", 0x1700)]
        defer { service.stop() }
        let (client, statuses) = makeClient(service)
        client.start()
        #expect(waitUntil { statuses.statuses.contains(.unavailable("\(ODRError.noKontrolMK3)")) })
        client.shutdown()
    }

    @Test func reportsUnavailableWhenServiceIsNotRunning() {
        let client = ODRLightGuide(configuration: .init(socketPath: NSTemporaryDirectory() + "missing-\(UUID().uuidString.prefix(6)).sock", timeout: 0.2))
        let statuses = StatusRecorder()
        client.setStatusHandler { statuses.record($0) }
        client.start()
        #expect(waitUntil {
            statuses.statuses.contains { if case .unavailable = $0 { return true } else { return false } }
        })
        client.shutdown()
    }

    /// Chord end to end: engine lights → frame → bytes the fake service actually receives.
    @Test func chordLightsEveryUnplayedNoteInTheSentPayload() throws {
        let service = try FakeODRService()
        defer { service.stop() }
        let (client, statuses) = makeClient(service)
        client.start()
        #expect(waitUntil { statuses.statuses.contains { $0.isConnected } })
        let song = PracticeSong(title: "chord", ticksPerQuarter: 480, steps: [
            PracticeStep(tick: 0, notes: [60, 64, 67].map { PracticeNote(pitch: $0, hand: .right) }),
            PracticeStep(tick: 480, notes: [PracticeNote(pitch: 72, hand: .right)]),
        ])
        var engine = PracticeEngine(song: song)
        engine.start()

        client.show(LightGuideFrame(lights: engine.lights))
        #expect(waitUntil {
            guard let colours = service.ledWrites.last?.colours else { return false }
            return [60, 64, 67].allSatisfy { colours[$0] == 0x2C }
        })
        #expect(service.ledWrites.last!.colours.filter { $0 != 0 }.count == 3)

        // One chord note played: the other two stay as targets, the played one changes colour, no advance.
        #expect(engine.handle(.noteOn(pitch: 64, velocity: 80)) == .partial)
        client.show(LightGuideFrame(lights: engine.lights))
        #expect(waitUntil { service.ledWrites.last?.colours[64] == ODRColour.byte(for: LightPalette().satisfied) })
        let partial = service.ledWrites.last!.colours
        #expect(partial[60] == 0x2C && partial[67] == 0x2C)
        #expect(engine.state == .waiting(step: 0))
        client.shutdown()
    }

    /// What the screen shows (the composed frame) must be exactly what reaches the service, in order,
    /// for every key, black keys included: start → partial chord → next step → stop.
    @Test func everyComposedFrameReachesTheServiceUnchangedAndInOrder() throws {
        let service = try FakeODRService()
        defer { service.stop() }
        let (client, statuses) = makeClient(service)
        client.start()
        #expect(waitUntil { statuses.statuses.contains { $0.isConnected } })
        client.sync()

        let song = PracticeSong(title: "t", ticksPerQuarter: 480, steps: [
            PracticeStep(tick: 0, notes: [PracticeNote(pitch: 46, hand: .left), PracticeNote(pitch: 69, hand: .right)]),
            PracticeStep(tick: 480, notes: [PracticeNote(pitch: 56, hand: .left), PracticeNote(pitch: 63, hand: .right), PracticeNote(pitch: 68, hand: .right)]),
        ])
        var engine = PracticeEngine(song: song)
        var display = LightGuideDisplay()
        var expected: [[UInt8]] = []
        func push() {
            let composed = display.compose(engine: engine)
            expected.append(ODRColour.bytes(for: composed.frame))
            client.show(composed.frame, sequence: composed.sequence)
            client.sync() // one write per composed frame, so the order is observable
        }
        engine.start(); push()                                   // B♭2 + A4
        _ = engine.handle(.noteOn(pitch: 69, velocity: 80)); push() // partial chord
        _ = engine.handle(.noteOn(pitch: 46, velocity: 80)); push() // next step: A♭3 E♭4 A♭4 (all black)
        engine.stop(); push()                                     // dark

        #expect(waitUntil { service.ledWrites.count >= expected.count + 1 })
        let received = Array(service.ledWrites.map(\.colours).suffix(expected.count))
        #expect(received == expected)
        #expect(received[0][46] == 0x1C && received[2].filter { $0 != 0 }.count == 3)
        #expect(received[3].allSatisfy { $0 == 0 })
        client.shutdown()
    }

    @Test func failedConnectionsAreRetriedWithBackoff() throws {
        let service = try FakeODRService()
        service.devices = [] // service up, keyboard unplugged
        defer { service.stop() }
        let client = ODRLightGuide(configuration: .init(socketPath: service.path, timeout: 1, keepAliveInterval: 0.05, retryInterval: 0.5))
        client.start()
        usleep(1_000_000)
        client.shutdown()
        let hellos = service.messages.filter { $0.value[2] == .string("instance_hello") }.count
        // ~1 s with 0.5 s backoff: about 3 attempts, not ~20 (one per keep-alive tick).
        #expect(hellos >= 2 && hellos <= 4)
    }

    @Test func rapidUpdatesAreCoalesced() throws {
        let service = try FakeODRService()
        defer { service.stop() }
        let (client, statuses) = makeClient(service)
        client.start()
        #expect(waitUntil { statuses.statuses.contains { $0.isConnected } })
        client.sync()
        let before = service.ledWrites.count
        for p in UInt8(36)...UInt8(96) { client.show(LightGuideFrame(lights: [p: .target(.right)])) }
        client.sync()
        #expect(waitUntil { service.ledWrites.last?.colours[96] == 0x2C })
        #expect(service.ledWrites.count - before < 61)
        client.shutdown()
    }
}

@Suite(.serialized) struct ODRQueryTests {
    @Test func queryServiceListsDevicesWithoutConnectingOrLighting() throws {
        let service = try FakeODRService()
        defer { service.stop() }
        let info = try ODRLightGuide.queryService(socketPath: service.path, timeout: 1)
        #expect(info.preferredKontrolMK3?.serial == "SERIAL61")
        usleep(100_000)
        #expect(service.allLEDWrites.isEmpty)
        #expect(service.focusRequests == 0)
        #expect(!service.messages.contains { $0.value[0] == .uint(0) && $0.value[2]?.intValue == service.symbols.connectDevice })
    }
}
