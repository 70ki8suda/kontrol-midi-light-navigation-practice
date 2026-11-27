import Foundation
import KontrolPracticeCore

/// Lights a Kontrol S-Series MK3 through NIHardwareConnectionService's local socket.
///
/// The service keeps exclusive ownership of the USB device; we act as one more client, exactly like
/// NI's own software does. MIDI input therefore keeps flowing through CoreMIDI untouched
/// (unlike the HID "legacy LED mode", which pauses key MIDI).
///
/// All socket work happens on a private serial queue. A keep-alive re-sends focus and the current
/// frame periodically, because focus lapses and other NI apps can take it over.
public final class ODRLightGuide: LightGuideOutput, @unchecked Sendable {
    public struct Configuration: Sendable {
        public var socketPath: String
        public var appVersion: String
        public var timeout: TimeInterval
        public var keepAliveInterval: TimeInterval
        /// Minimum pause after a failed connection attempt before trying again.
        public var retryInterval: TimeInterval
        /// Pick a specific device; otherwise S61 MK3 is preferred, then any MK3.
        public var serial: String?

        public init(socketPath: String = ODRProtocol.socketPath, appVersion: String = "0.1.0", timeout: TimeInterval = 2, keepAliveInterval: TimeInterval = 1, retryInterval: TimeInterval = 3, serial: String? = nil) {
            self.socketPath = socketPath
            self.appVersion = appVersion
            self.timeout = timeout
            self.keepAliveInterval = keepAliveInterval
            self.retryInterval = retryInterval
            self.serial = serial
        }
    }

    public let displayName = "Kontrol MK3 via NI Hardware Connection Service (unofficial)"
    public let configuration: Configuration
    public private(set) var helloInfo: ODRHelloInfo?

    private let queue = DispatchQueue(label: "kontrol.odr-lightguide")
    private let clientID = UUID()
    private var socket: UnixSocket?
    private var device: ODRDevice?
    private var desired = [UInt8](repeating: 0, count: 128)
    private var running = false
    private var flushPending = false
    private var timer: DispatchSourceTimer?
    private var statusHandler: (@Sendable (LightGuideStatus) -> Void)?
    private var lastStatus: LightGuideStatus = .stopped
    private var lastConnectFailure: Date?
    private var lastLoggedFrame: [UInt8] = []
    private var desiredSequence: Int?
    private let log: @Sendable (String) -> Void

    public init(configuration: Configuration = Configuration(), log: @escaping @Sendable (String) -> Void = { _ in }) {
        self.configuration = configuration
        self.log = log
    }

    deinit { timer?.cancel() }

    public func setStatusHandler(_ handler: @escaping @Sendable (LightGuideStatus) -> Void) {
        queue.async { self.statusHandler = handler }
    }

    public func start() {
        queue.async {
            guard !self.running else { return }
            self.running = true
            self.connectIfNeeded()
            let t = DispatchSource.makeTimerSource(queue: self.queue)
            t.schedule(deadline: .now() + self.configuration.keepAliveInterval, repeating: self.configuration.keepAliveInterval)
            t.setEventHandler { [weak self] in self?.keepAlive() }
            t.resume()
            self.timer = t
        }
    }

    public func show(_ frame: LightGuideFrame) {
        showRaw(ODRColour.bytes(for: frame))
    }

    public func show(_ frame: LightGuideFrame, sequence: Int) {
        showRaw(ODRColour.bytes(for: frame), sequence: sequence)
    }

    /// Send raw ODR colour bytes indexed by MIDI note (used by the hardware probe to test palettes).
    public func showRaw(_ colours: [UInt8], sequence: Int? = nil) {
        queue.async {
            self.desiredSequence = sequence
            self.desired = Array(colours.prefix(128)) + Array(repeating: 0, count: max(0, 128 - colours.count))
            guard !self.flushPending else { return }
            self.flushPending = true
            self.queue.async {
                self.flushPending = false
                self.flush()
            }
        }
    }

    public func reconnect() {
        queue.async {
            self.dropConnection(reason: "reconnect requested")
            if self.running { self.connectIfNeeded() }
        }
    }

    public func shutdown() {
        queue.sync {
            running = false
            timer?.cancel()
            timer = nil
            desired = [UInt8](repeating: 0, count: 128)
            flush()
            socket?.close()
            socket = nil
            device = nil
            setStatus(.stopped)
        }
    }

    /// Non-destructive check: say hello, read the device list and symbol table, then disconnect.
    /// Does not connect to a device, request focus or change any LED.
    public static func queryService(socketPath: String = ODRProtocol.socketPath, timeout: TimeInterval = 2) throws -> ODRHelloInfo {
        let client = ODRLightGuide(configuration: .init(socketPath: socketPath, timeout: timeout))
        let sock = try UnixSocket.connect(path: socketPath, timeout: timeout)
        defer { sock.close() }
        var decoder = ODRFrameDecoder()
        try sock.writeAll(ODRProtocol.preamble(client.clientID))
        try sock.writeAll(ODRFrame.encode(ODRProtocol.hello(clientID: client.clientID, appVersion: client.configuration.appVersion)))
        return try ODRProtocol.parseHelloReply(try client.awaitReply(id: 0, on: sock, decoder: &decoder))
    }

    /// Read-only: hello, then the given `get_*` requests by name with `[uuid, serial]`-style params built by
    /// `params`. Never connects a device, requests focus or writes LEDs. Returns (name, reply) pairs.
    public static func readOnlyRequests(_ methods: [String], socketPath: String = ODRProtocol.socketPath, timeout: TimeInterval = 2,
                                        params: (UUID, ODRDevice?) -> [MsgPackValue]) throws -> (ODRHelloInfo, [(String, MsgPackValue?)]) {
        let client = ODRLightGuide(configuration: .init(socketPath: socketPath, timeout: timeout))
        let sock = try UnixSocket.connect(path: socketPath, timeout: timeout)
        defer { sock.close() }
        var decoder = ODRFrameDecoder()
        try sock.writeAll(ODRProtocol.preamble(client.clientID))
        try sock.writeAll(ODRFrame.encode(ODRProtocol.hello(clientID: client.clientID, appVersion: client.configuration.appVersion)))
        let info = try ODRProtocol.parseHelloReply(try client.awaitReply(id: 0, on: sock, decoder: &decoder))
        var results: [(String, MsgPackValue?)] = []
        for (offset, name) in methods.enumerated() {
            guard let index = info.symbolNames.firstIndex(of: name), name.hasPrefix("get_") else {
                results.append((name, nil)); continue
            }
            let id = 100 + offset
            let body = MsgPack.encode(.array([.uint(0), .uint(UInt64(id)), .uint(UInt64(index)), .array(params(client.clientID, info.preferredKontrolMK3))]))
            try sock.writeAll(ODRFrame.encode(body))
            results.append((name, try? client.awaitReply(id: id, on: sock, decoder: &decoder)))
        }
        return (info, results)
    }

    /// Wait until queued work has been processed (tests and CLI).
    public func sync() { queue.sync {} }

    // MARK: - Queue-confined

    private func setStatus(_ status: LightGuideStatus) {
        guard status != lastStatus else { return }
        lastStatus = status
        log("light guide: \(status)")
        statusHandler?(status)
    }

    private func keepAlive() {
        guard socket == nil else { return flush() }
        if let failed = lastConnectFailure, Date().timeIntervalSince(failed) < configuration.retryInterval { return }
        connectIfNeeded()
    }

    private func flush() {
        guard let socket, let device, let symbols = helloInfo?.symbols else { return }
        do {
            // Focus lapses after idle and is dropped silently, so ask again before every write.
            try socket.writeAll(ODRFrame.encode(ODRProtocol.requestFocus(clientID: clientID, serial: device.serial, symbols: symbols)))
            try socket.writeAll(ODRFrame.encode(ODRProtocol.setLEDs(clientID: clientID, serial: device.serial, colours: desired, symbols: symbols)))
            if desired != lastLoggedFrame {
                lastLoggedFrame = desired
                let lit = desired.enumerated().filter { $0.element != 0 }.map { "\($0.offset)=0x\(String($0.element, radix: 16))" }
                log("light guide: wrote frame\(desiredSequence.map { " seq=\($0)" } ?? ""), \(lit.count) lit [\(lit.joined(separator: " "))]")
            }
        } catch {
            dropConnection(reason: "\(error)")
        }
    }

    private func dropConnection(reason: String) {
        guard socket != nil else { return }
        log("light guide: dropping connection (\(reason))")
        socket?.close()
        socket = nil
        device = nil
        lastLoggedFrame = [] // log the frame re-sent after reconnecting
        if running { setStatus(.unavailable(reason)) }
    }

    private func connectIfNeeded() {
        guard running, socket == nil else { return }
        if case .unavailable = lastStatus {} else { setStatus(.connecting) }
        do {
            let (sock, info, dev) = try handshake()
            socket = sock
            helloInfo = info
            device = dev
            lastConnectFailure = nil
            startDraining(sock)
            setStatus(.connected("\(dev.model?.displayName ?? dev.product) (service \(info.agentVersion.split(separator: ",").first.map(String.init) ?? info.agentVersion))"))
            flush() // overwrite whatever the previous client left lit
        } catch {
            lastConnectFailure = Date()
            setStatus(.unavailable("\(error)"))
        }
    }

    private func handshake() throws -> (UnixSocket, ODRHelloInfo, ODRDevice) {
        let sock = try UnixSocket.connect(path: configuration.socketPath, timeout: configuration.timeout)
        var decoder = ODRFrameDecoder()
        do {
            try sock.writeAll(ODRProtocol.preamble(clientID))
            try sock.writeAll(ODRFrame.encode(ODRProtocol.hello(clientID: clientID, appVersion: configuration.appVersion)))
            let info = try ODRProtocol.parseHelloReply(try awaitReply(id: 0, on: sock, decoder: &decoder))
            let candidates = info.devices.filter { $0.model != nil }
            let chosen = configuration.serial.flatMap { s in candidates.first { $0.serial == s } } ?? info.preferredKontrolMK3
            guard let device = chosen else { throw ODRError.noKontrolMK3 }
            try sock.writeAll(ODRFrame.encode(ODRProtocol.connectDevice(id: 1, clientID: clientID, serial: device.serial, symbols: info.symbols)))
            guard ODRProtocol.isSuccessfulReply(try awaitReply(id: 1, on: sock, decoder: &decoder), id: 1) else {
                throw ODRError.connectRejected(serial: device.serial)
            }
            return (sock, info, device)
        } catch {
            sock.close()
            throw error
        }
    }

    private func awaitReply(id: Int, on sock: UnixSocket, decoder: inout ODRFrameDecoder) throws -> MsgPackValue {
        let deadline = Date().addingTimeInterval(configuration.timeout)
        while Date() < deadline {
            let bytes = try sock.readSome()
            if bytes.isEmpty { throw ODRError.io("service closed the connection") }
            for message in try decoder.feed(bytes) where message[0]?.intValue == 1 && message[1]?.intValue == id {
                return message
            }
        }
        throw ODRError.timeout
    }

    /// The service streams notifications to every client; read them so its send buffer never fills.
    private func startDraining(_ sock: UnixSocket) {
        let names = helloInfo?.symbolNames ?? []
        let log = self.log
        let thread = Thread { [weak self] in
            sock.setTimeout(0.5)
            var decoder = ODRFrameDecoder()
            while true {
                do {
                    let bytes = try sock.readSome()
                    if bytes.isEmpty { break }
                    // Diagnostics: name what the service announces (e.g. octave / key-mapping changes).
                    for message in (try? decoder.feed(bytes)) ?? [] where message[0]?.intValue == 2 {
                        let id = message[1]?.intValue ?? -1
                        let name = names.indices.contains(id) ? names[id] : "#\(id)"
                        log("service notify \(name): \(String(String(describing: message[2] ?? .nil).prefix(400)))")
                    }
                } catch ODRError.timeout {
                    guard let self else { return }
                    if self.queue.sync(execute: { self.socket !== sock }) { return }
                } catch {
                    break
                }
            }
            self?.queue.async {
                guard let self, self.socket === sock else { return }
                self.dropConnection(reason: "service closed the connection")
            }
        }
        thread.name = "kontrol.odr-drain"
        thread.start()
    }
}
