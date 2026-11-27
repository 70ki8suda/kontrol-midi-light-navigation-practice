import CoreMIDI
import Foundation
import Testing
@testable import KontrolHardware

final class MessageRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var _items: [MIDIMessage] = []
    var items: [MIDIMessage] { lock.lock(); defer { lock.unlock() }; return _items }
    func add(_ m: MIDIMessage) { lock.lock(); _items.append(m); lock.unlock() }
}

/// A virtual CoreMIDI source standing in for the keyboard.
final class VirtualKeyboard {
    var client = MIDIClientRef()
    var source = MIDIEndpointRef()
    let name: String

    init(name: String) throws {
        self.name = name
        guard MIDIClientCreateWithBlock("VirtualKeyboard" as CFString, &client, nil) == noErr,
              MIDISourceCreateWithProtocol(client, name as CFString, ._1_0, &source) == noErr else {
            throw MIDIError.osStatus("virtual source", -1)
        }
    }

    func send(_ words: [UInt32]) {
        var list = MIDIEventList()
        let packet = MIDIEventListInit(&list, ._1_0)
        var w = words
        MIDIEventListAdd(&list, MemoryLayout<MIDIEventList>.size, packet, 0, w.count, &w)
        MIDIReceivedEventList(source, &list)
    }

    func unplug() {
        MIDIEndpointDispose(source)
        source = 0
    }

    deinit {
        if source != 0 { MIDIEndpointDispose(source) }
        MIDIClientDispose(client)
    }
}

private func eventually(_ timeout: TimeInterval = 3, _ condition: () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if condition() { return true }
        RunLoop.current.run(until: Date().addingTimeInterval(0.02))
    }
    return condition()
}

// CoreMIDI delivers setup notifications on the run loop that was current when the process first
// created a MIDI client. Run on the main actor so that is the run loop `eventually` spins
// (the app and the probe also create their clients on the main thread).
@MainActor
@Suite(.serialized) struct MIDIInputTests {
    @Test func receivesNotesFromSelectedVirtualSourceInOrder() throws {
        let name = "Test KONTROL S61 MK3 Main \(UUID().uuidString.prefix(4))"
        let keyboard = try VirtualKeyboard(name: name)
        let input = try MIDIInput(clientName: "test")
        let recorder = MessageRecorder()
        input.onMessage = { m, _ in recorder.add(m) }
        #expect(eventually { MIDIInput.availableSources().contains { $0.name == name } })
        let info = try #require(MIDIInput.availableSources().first { $0.name == name })
        input.selection = .source(uniqueID: info.uniqueID, name: name)
        #expect(input.connectedSources.map(\.name) == [name])

        // A fast chord: three note-ons in one packet list, then releases.
        keyboard.send([0x2090_3C64, 0x2090_4064, 0x2090_4364])
        keyboard.send([0x2080_3C00, 0x2090_4000, 0x20B0_407F])
        #expect(eventually { recorder.items.count == 6 })
        #expect(recorder.items == [
            .noteOn(channel: 0, pitch: 60, velocity: 100), .noteOn(channel: 0, pitch: 64, velocity: 100), .noteOn(channel: 0, pitch: 67, velocity: 100),
            .noteOff(channel: 0, pitch: 60), .noteOff(channel: 0, pitch: 64), .controlChange(channel: 0, controller: 64, value: 127),
        ])
    }

    @Test func reconnectsWhenSourceReappearsWithSameName() throws {
        let name = "Replug KONTROL \(UUID().uuidString.prefix(4))"
        var keyboard: VirtualKeyboard? = try VirtualKeyboard(name: name)
        let input = try MIDIInput(clientName: "test2")
        let recorder = MessageRecorder()
        input.onMessage = { m, _ in recorder.add(m) }
        #expect(eventually { MIDIInput.availableSources().contains { $0.name == name } })
        let info = try #require(MIDIInput.availableSources().first { $0.name == name })
        input.selection = .source(uniqueID: info.uniqueID, name: name)

        keyboard?.unplug()
        keyboard = nil
        #expect(eventually { input.connectedSources.isEmpty })

        let replugged = try VirtualKeyboard(name: name)
        #expect(eventually { input.connectedSources.map(\.name) == [name] })
        replugged.send([0x2090_3E50])
        #expect(eventually { recorder.items == [.noteOn(channel: 0, pitch: 62, velocity: 80)] })
    }
}
