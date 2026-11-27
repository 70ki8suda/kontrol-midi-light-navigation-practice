import Foundation

// Unofficial client for Native Instruments' NIHardwareConnectionService ("ODR agent") IPC.
// Protocol knowledge comes from community reverse-engineering reports in
// https://github.com/tillt/KompleteSynthesia/discussions/29 — this is an independent implementation.
// Not affiliated with or endorsed by Native Instruments.

public enum ODRError: Error, Equatable, CustomStringConvertible {
    case socketUnavailable(String)
    case io(String)
    case protocolError(String)
    case remoteError(String)
    case missingSymbol(String)
    case noKontrolMK3
    case connectRejected(serial: String)
    case timeout

    public var description: String {
        switch self {
        case .socketUnavailable(let s): return "NI Hardware Connection Service socket unavailable: \(s)"
        case .io(let s): return "socket I/O error: \(s)"
        case .protocolError(let s): return "protocol error: \(s)"
        case .remoteError(let s): return "service returned error: \(s)"
        case .missingSymbol(let s): return "service did not announce method '\(s)' (unsupported service version?)"
        case .noKontrolMK3: return "no Kontrol S-Series MK3 reported by the service"
        case .connectRejected(let s): return "service refused connect_device for serial \(s)"
        case .timeout: return "timed out waiting for the service"
        }
    }
}

public enum KontrolModel: String, Sendable, CaseIterable {
    case s49, s61, s88

    public static let vendorID = 0x17CC

    public init?(productID: Int) {
        switch productID {
        case 0x2100: self = .s49
        case 0x2110: self = .s61
        case 0x2120: self = .s88
        default: return nil
        }
    }

    /// MIDI note of each physical key with no octave shift applied.
    public var keyRange: ClosedRange<UInt8> {
        switch self {
        case .s49: return 36...84
        case .s61: return 36...96
        case .s88: return 21...108
        }
    }

    public var displayName: String { "Kontrol \(rawValue.uppercased()) MK3" }
}

public struct ODRDevice: Sendable, Hashable {
    public var product: String
    public var serial: String
    public var vendorID: Int
    public var productID: Int
    public var model: KontrolModel? { vendorID == KontrolModel.vendorID ? KontrolModel(productID: productID) : nil }
}

/// Method / field numbers. The service publishes them per release in `symbol_registry`.
public struct ODRSymbols: Sendable, Equatable {
    public var connectDevice: Int
    public var requestFocus: Int
    public var setLEDs: Int
    public var midiAddressing: Int
    /// Numbers reported for agent 2.0.7 R15, which sends no registry.
    public static let legacy207 = ODRSymbols(connectDevice: 382, requestFocus: 373, setLEDs: 360, midiAddressing: 239)
}

public struct ODRHelloInfo: Sendable {
    public var agentVersion: String
    public var ipcProtocolVersion: String
    public var devices: [ODRDevice]
    public var symbols: ODRSymbols
    /// Full registry as announced by the service (empty for legacy agents).
    public var symbolNames: [String] = []

    public var preferredKontrolMK3: ODRDevice? {
        let mk3 = devices.filter { $0.model != nil }
        return mk3.first { $0.model == .s61 } ?? mk3.first
    }
}

public enum ODRFrame {
    public static let maxLength = 16 * 1024 * 1024

    public static func encode(_ body: [UInt8]) -> [UInt8] {
        let n = UInt32(body.count)
        return [UInt8(n & 0xFF), UInt8(n >> 8 & 0xFF), UInt8(n >> 16 & 0xFF), UInt8(n >> 24 & 0xFF)] + body
    }
}

/// Incremental decoder for the `uint32 LE length + msgpack body` stream.
public struct ODRFrameDecoder {
    private var buffer: [UInt8] = []

    public init() {}

    public mutating func feed(_ bytes: [UInt8]) throws -> [MsgPackValue] {
        buffer += bytes
        var values: [MsgPackValue] = []
        while buffer.count >= 4 {
            let length = Int(buffer[0]) | Int(buffer[1]) << 8 | Int(buffer[2]) << 16 | Int(buffer[3]) << 24
            guard length <= ODRFrame.maxLength else { throw ODRError.protocolError("frame length \(length) too large") }
            guard buffer.count >= 4 + length else { break }
            var decoder = MsgPackDecoder(Array(buffer[4..<4 + length]))
            buffer.removeFirst(4 + length)
            do { values.append(try decoder.decode()) } catch { throw ODRError.protocolError("bad msgpack body: \(error)") }
        }
        return values
    }
}

public enum ODRProtocol {
    public static let socketPath = "/Users/Shared/Native Instruments/com.native-instruments.odr_agent.kks"
    public static let announcedIPCVersion = "2.1.0"

    public static func preamble(_ id: UUID) -> [UInt8] {
        withUnsafeBytes(of: id.uuid) { Array($0) }
    }

    public static func hello(clientID: UUID, appVersion: String) -> [UInt8] {
        MsgPack.encode(.array([
            .uint(0), .uint(0), .string("instance_hello"),
            .array([
                .string(clientID.uuidString.lowercased()),
                .map([
                    (.string("client_info"), .map([
                        (.string("name"), .string("kontrol-midi-light-navigation-practice")),
                        (.string("version"), .string(appVersion)),
                        (.string("type"), .string("standalone")),
                    ])),
                    (.string("ipc_protocol_version"), .string(announcedIPCVersion)),
                ]),
            ]),
        ]))
    }

    public static func parseHelloReply(_ reply: MsgPackValue) throws -> ODRHelloInfo {
        guard reply[0]?.intValue == 1 else { throw ODRError.protocolError("expected reply, got \(reply)") }
        if let err = reply[2], err != .nil { throw ODRError.remoteError(err.description) }
        guard let result = reply[3] else { throw ODRError.protocolError("hello reply without result") }

        let devices: [ODRDevice] = (result["available_devices"]?.arrayValue ?? []).compactMap { d in
            guard let serial = d["serialnumber"]?.stringValue else { return nil }
            return ODRDevice(
                product: d["product"]?.stringValue ?? "",
                serial: serial,
                vendorID: d["vendorID"]?.intValue ?? 0,
                productID: d["productID"]?.intValue ?? 0
            )
        }

        let symbols: ODRSymbols
        var symbolNames: [String] = []
        if let registry = result["symbol_registry"]?.arrayValue {
            symbolNames = registry.map { $0.stringValue ?? "" }
            let names = registry.map { $0.stringValue ?? "" }
            func index(_ name: String) throws -> Int {
                guard let i = names.firstIndex(of: name) else { throw ODRError.missingSymbol(name) }
                return i
            }
            symbols = ODRSymbols(
                connectDevice: try index("connect_device"),
                requestFocus: try index("client_request_focus"),
                setLEDs: try index("client_lightguide_set_leds"),
                midiAddressing: try index("client_midi_addressing")
            )
        } else {
            symbols = .legacy207
        }
        return ODRHelloInfo(
            agentVersion: result["agent_version"]?.stringValue ?? "?",
            ipcProtocolVersion: result["ipc_protocol_version"]?.stringValue ?? "?",
            devices: devices,
            symbols: symbols,
            symbolNames: symbolNames
        )
    }

    public static func connectDevice(id: Int, clientID: UUID, serial: String, symbols: ODRSymbols) -> [UInt8] {
        MsgPack.encode(.array([.uint(0), .uint(UInt64(id)), .uint(UInt64(symbols.connectDevice)), .array([.string(clientID.uuidString.lowercased()), .string(serial)])]))
    }

    public static func requestFocus(clientID: UUID, serial: String, symbols: ODRSymbols) -> [UInt8] {
        MsgPack.encode(.array([.uint(2), .uint(UInt64(symbols.requestFocus)), .array([.string(clientID.uuidString.lowercased()), .string(serial)])]))
    }

    /// `colours` is indexed by MIDI note (0...127); missing entries are off.
    /// The service's `lightguide_mode` has two values: `keybed` (the keyboard draws its own lighting) and
    /// `client_midi_addressing` (the client supplies `(midi_note, led_value)` pairs). Only the latter lets
    /// us draw, so the map key is always `client_midi_addressing`.
    public static func setLEDs(clientID: UUID, serial: String, colours: [UInt8], symbols: ODRSymbols) -> [UInt8] {
        func colour(_ note: Int) -> UInt8 { colours.indices.contains(note) ? colours[note] : 0 }
        let field = symbols.midiAddressing
        let entries: [MsgPackValue] = (0..<128).map { note in .array([.uint(UInt64(note)), .uint(UInt64(colour(note)))]) }
        return MsgPack.encode(.array([
            .uint(2), .uint(UInt64(symbols.setLEDs)),
            .array([
                .string(clientID.uuidString.lowercased()),
                .string(serial),
                .map([(.uint(UInt64(field)), .array(entries))]),
            ]),
        ]))
    }

    public static func isSuccessfulReply(_ reply: MsgPackValue, id: Int) -> Bool {
        reply[0]?.intValue == 1 && reply[1]?.intValue == id && reply[2] == .nil && reply[3] == .bool(true)
    }
}
