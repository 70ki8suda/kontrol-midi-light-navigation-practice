import Foundation
import KontrolPracticeCore
import Testing
@testable import KontrolHardware

@Suite struct MsgPackTests {
    @Test func encodesScalarsWithSmallestForm() {
        #expect(MsgPack.encode(.nil) == [0xC0])
        #expect(MsgPack.encode(.bool(true)) == [0xC3])
        #expect(MsgPack.encode(.uint(5)) == [0x05])
        #expect(MsgPack.encode(.uint(200)) == [0xCC, 200])
        #expect(MsgPack.encode(.uint(437)) == [0xCD, 0x01, 0xB5])
        #expect(MsgPack.encode(.uint(70000)) == [0xCE, 0x00, 0x01, 0x11, 0x70])
        #expect(MsgPack.encode(.int(-1)) == [0xFF])
        #expect(MsgPack.encode(.int(-200)) == [0xD1, 0xFF, 0x38])
        #expect(MsgPack.encode(.string("ab")) == [0xA2, 0x61, 0x62])
        #expect(MsgPack.encode(.binary([1, 2])) == [0xC4, 0x02, 1, 2])
    }

    @Test func encodesArraysAndMaps() {
        #expect(MsgPack.encode(.array([.uint(1), .uint(2)])) == [0x92, 1, 2])
        let big = MsgPack.encode(.array(Array(repeating: .uint(0), count: 128)))
        #expect(Array(big.prefix(3)) == [0xDC, 0x00, 0x80])
        #expect(MsgPack.encode(.map([(.uint(252), .nil)])) == [0x81, 0xCC, 0xFC, 0xC0])
    }

    @Test func roundTripsNestedValues() throws {
        let value: MsgPackValue = .array([
            .uint(1), .uint(0), .nil,
            .map([(.string("agent_version"), .string("2.1.5")), (.string("list"), .array([.int(-3), .bool(false), .double(1.5)]))]),
        ])
        var decoder = MsgPackDecoder(MsgPack.encode(value))
        #expect(try decoder.decode() == value)
        #expect(decoder.isAtEnd)
    }

    @Test func decodesLongStringsAndArrays() throws {
        let s = String(repeating: "x", count: 300)
        var d = MsgPackDecoder(MsgPack.encode(.string(s)))
        #expect(try d.decode() == .string(s))
        let names: [MsgPackValue] = (0..<437).map { .string("sym\($0)") }
        var d2 = MsgPackDecoder(MsgPack.encode(.array(names)))
        #expect(try d2.decode() == .array(names))
    }

    @Test func deeplyNestedInputIsRejectedNotCrashing() {
        var d = MsgPackDecoder([UInt8](repeating: 0x91, count: 100_000) + [0xC0])
        #expect(throws: MsgPackError.tooDeep) { try d.decode() }
        var ok = MsgPackDecoder([UInt8](repeating: 0x91, count: 10) + [0xC0])
        #expect((try? ok.decode()) != nil)
    }

    @Test func truncatedInputThrows() {
        var d = MsgPackDecoder([0x92, 0x01])
        #expect(throws: MsgPackError.self) { try d.decode() }
    }
}

@Suite struct ODRFramingTests {
    @Test func framesAreLittleEndianLengthPrefixed() {
        let frame = ODRFrame.encode([0xAA, 0xBB, 0xCC])
        #expect(frame == [0x03, 0x00, 0x00, 0x00, 0xAA, 0xBB, 0xCC])
    }

    @Test func decoderReassemblesSplitAndCoalescedFrames() throws {
        var decoder = ODRFrameDecoder()
        let a = ODRFrame.encode(MsgPack.encode(.array([.uint(2), .string("x"), .array([])])))
        let b = ODRFrame.encode(MsgPack.encode(.array([.uint(1), .uint(0), .nil, .bool(true)])))
        let stream = a + b
        #expect(try decoder.feed(Array(stream[0..<2])).isEmpty)
        #expect(try decoder.feed(Array(stream[2..<(a.count + 3)])).count == 1)
        let rest = try decoder.feed(Array(stream[(a.count + 3)...]))
        #expect(rest == [.array([.uint(1), .uint(0), .nil, .bool(true)])])
    }

    @Test func absurdFrameLengthIsRejected() {
        var decoder = ODRFrameDecoder()
        #expect(throws: ODRError.self) { try decoder.feed([0xFF, 0xFF, 0xFF, 0x7F]) }
    }
}

@Suite struct ODRProtocolTests {
    let uuid = UUID(uuidString: "12345678-9ABC-DEF0-1234-56789ABCDEF0")!

    private func helloReply(registry: [String]?, devices: [(String, String, Int)]) -> MsgPackValue {
        var result: [(MsgPackValue, MsgPackValue)] = [
            (.string("agent_version"), .string("2.1.5")),
            (.string("ipc_protocol_version"), .string("2.2.0")),
            (.string("available_devices"), .array(devices.map { product, serial, pid in
                .map([
                    (.string("product"), .string(product)),
                    (.string("serialnumber"), .string(serial)),
                    (.string("vendorID"), .uint(0x17CC)),
                    (.string("productID"), .uint(UInt64(pid))),
                ])
            })),
        ]
        if let registry { result.append((.string("symbol_registry"), .array(registry.map { .string($0) }))) }
        return .array([.uint(1), .uint(0), .nil, .map(result)])
    }

    @Test func preambleIsRawUUIDBytes() {
        let p = ODRProtocol.preamble(uuid)
        #expect(p.count == 16)
        #expect(p.first == 0x12 && p.last == 0xF0)
    }

    @Test func helloRequestShape() throws {
        let msg = ODRProtocol.hello(clientID: uuid, appVersion: "0.1.0")
        var d = MsgPackDecoder(msg)
        let v = try d.decode()
        #expect(v[0] == .uint(0))
        #expect(v[1] == .uint(0))
        #expect(v[2] == .string("instance_hello"))
        #expect(v[3]?[0] == .string("12345678-9abc-def0-1234-56789abcdef0"))
        #expect(v[3]?[1]?["ipc_protocol_version"] == .string("2.1.0"))
        #expect(v[3]?[1]?["client_info"]?["type"] == .string("standalone"))
    }

    @Test func parsesRegistryAndPrefersS61() throws {
        var registry = (0..<437).map { "sym\($0)" }
        registry[11] = "connect_device"
        registry[22] = "client_request_focus"
        registry[33] = "client_lightguide_set_leds"
        registry[44] = "client_midi_addressing"
        let info = try ODRProtocol.parseHelloReply(helloReply(registry: registry, devices: [
            ("Maschine", "AAA", 0x1600),
            ("Komplete Kontrol S61 MK3", "S61SERIAL", 0x2110),
        ]))
        #expect(info.agentVersion == "2.1.5")
        #expect(info.symbols == ODRSymbols(connectDevice: 11, requestFocus: 22, setLEDs: 33, midiAddressing: 44))
        #expect(info.devices.count == 2)
        #expect(info.preferredKontrolMK3?.serial == "S61SERIAL")
        #expect(info.preferredKontrolMK3?.model == .s61)
    }

    @Test func legacyAgentWithoutRegistryUsesKnownNumbers() throws {
        let info = try ODRProtocol.parseHelloReply(helloReply(registry: nil, devices: [("S88", "X", 0x2120)]))
        #expect(info.symbols == .legacy207)
        #expect(info.preferredKontrolMK3?.model == .s88)
    }

    @Test func missingSymbolIsAnError() {
        #expect(throws: ODRError.self) {
            try ODRProtocol.parseHelloReply(helloReply(registry: ["connect_device"], devices: []))
        }
    }

    @Test func errorReplyIsSurfaced() {
        #expect(throws: ODRError.self) {
            try ODRProtocol.parseHelloReply(.array([.uint(1), .uint(0), .string("boom"), .nil]))
        }
    }

    @Test func setLEDsMessageHas128NoteColourPairsKeyedByFieldIndex() throws {
        let symbols = ODRSymbols(connectDevice: 1, requestFocus: 2, setLEDs: 300, midiAddressing: 252)
        var colours = [UInt8](repeating: 0, count: 128)
        colours[60] = 0x2C
        let bytes = ODRProtocol.setLEDs(clientID: uuid, serial: "S", colours: colours, symbols: symbols)
        var d = MsgPackDecoder(bytes)
        let v = try d.decode()
        #expect(v[0] == .uint(2))
        #expect(v[1] == .uint(300))
        let field = v[2]?[2]
        guard case .map(let pairs)? = field else { Issue.record("expected map"); return }
        #expect(pairs.count == 1)
        #expect(pairs[0].0 == .uint(252))
        guard case .array(let entries) = pairs[0].1 else { Issue.record("expected array"); return }
        #expect(entries.count == 128)
        #expect(entries[60] == .array([.uint(60), .uint(0x2C)]))
        #expect(entries[0] == .array([.uint(0), .uint(0)]))
        // The 128-entry array uses array16 like the reference captures.
        #expect(bytes.windowed(by: [0xDC, 0x00, 0x80]))
    }

    @Test func connectReplyInterpretation() {
        #expect(ODRProtocol.isSuccessfulReply(.array([.uint(1), .uint(7), .nil, .bool(true)]), id: 7))
        #expect(!ODRProtocol.isSuccessfulReply(.array([.uint(1), .uint(7), .nil, .bool(false)]), id: 7))
        #expect(!ODRProtocol.isSuccessfulReply(.array([.uint(1), .uint(7), .string("err"), .nil]), id: 7))
        #expect(!ODRProtocol.isSuccessfulReply(.array([.uint(1), .uint(8), .nil, .bool(true)]), id: 7))
    }
}

extension Array where Element == UInt8 {
    func windowed(by needle: [UInt8]) -> Bool {
        guard needle.count <= count else { return false }
        for i in 0...(count - needle.count) where Array(self[i..<i + needle.count]) == needle { return true }
        return false
    }
}



@Suite struct ODRColourTests {
    @Test func paletteBytesAreTheCommunityVerifiedValues() {
        #expect(ODRColour.byte(for: GuideColor(.blue)) == 0x2C)
        #expect(ODRColour.byte(for: GuideColor(.green)) == 0x1C)
        #expect(ODRColour.byte(for: GuideColor(.white)) == 0x7C)
        #expect(ODRColour.byte(for: GuideColor(.white, bright: false)) == 0x7D)
        #expect(ODRColour.byte(for: nil) == 0)
    }

    /// NIHardwareConnectionService 2.1.5 R14 converts each LED byte by looking `byte >> 2` up in its
    /// `NI::NHL2::LEDColor` table (read from the service binary: 0 Black … 16 Fuchsia, 30 Grey, 31 White).
    /// A byte outside that table makes the whole `client_lightguide_set_leds` call fail with
    /// "Arguments cannot be parsed", and the keyboard keeps showing the previous frame.
    static let serviceLEDColorIDs: Set<UInt8> = Set(0...16).union([30, 31])

    @Test func everyColourWeSendIsOneTheServiceAccepts() {
        for hue in GuideColor.Hue.allCases {
            for bright in [true, false] {
                let byte = ODRColour.byte(for: GuideColor(hue, bright: bright))
                #expect(Self.serviceLEDColorIDs.contains(byte >> 2), "\(hue) bright=\(bright) → 0x\(String(byte, radix: 16)) is rejected by the service")
                #expect(byte >> 2 != 0, "\(hue) must not be Black")
            }
        }
    }
}
