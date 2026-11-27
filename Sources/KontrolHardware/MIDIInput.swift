import CoreMIDI
import Foundation

/// Listens to CoreMIDI sources, follows hot-plugging and reconnects the chosen source automatically.
///
/// `onMessage` is called on CoreMIDI's high-priority thread in arrival order; hop to the main
/// thread yourself (preserving order) before touching UI state.
public final class MIDIInput: @unchecked Sendable {
    public var onMessage: (@Sendable (MIDIMessage, MIDISourceInfo) -> Void)?
    public var onSourcesChanged: (@Sendable ([MIDISourceInfo], [MIDISourceInfo]) -> Void)?

    private var client = MIDIClientRef()
    private var port = MIDIPortRef()
    private let lock = NSLock()
    /// Serialises whole refresh passes (CoreMIDI notifications and selection changes can overlap).
    private let refreshLock = NSLock()
    private var connected: [MIDIEndpointRef: MIDISourceInfo] = [:]
    private var _selection: MIDISourceSelection = .auto
    private var refCons: [UnsafeMutablePointer<Int32>] = []

    public init(clientName: String = "Kontrol Practice") throws {
        var status = MIDIClientCreateWithBlock(clientName as CFString, &client) { [weak self] notification in
            let id = notification.pointee.messageID
            if id == .msgSetupChanged || id == .msgObjectAdded || id == .msgObjectRemoved {
                self?.refreshConnections()
            }
        }
        guard status == noErr else { throw MIDIError.osStatus("MIDIClientCreate", status) }
        status = MIDIInputPortCreateWithProtocol(client, "Input" as CFString, ._1_0, &port) { [weak self] list, srcRefCon in
            guard let self, let srcRefCon else { return }
            let uid = srcRefCon.assumingMemoryBound(to: Int32.self).pointee
            self.lock.lock()
            let info = self.connected.values.first { $0.uniqueID == uid } ?? MIDISourceInfo(uniqueID: uid, name: "?")
            self.lock.unlock()
            for packet in list.unsafeSequence() {
                // Packets are variable length inside the list: read only `wordCount` words in place.
                let count = min(Int(packet.pointee.wordCount), 64)
                let offset = MemoryLayout<MIDIEventPacket>.offset(of: \MIDIEventPacket.words) ?? 12
                let start = UnsafeRawPointer(packet).advanced(by: offset).assumingMemoryBound(to: UInt32.self)
                let words = Array(UnsafeBufferPointer(start: start, count: count))
                for message in UMPParser.messages(from: words) { self.onMessage?(message, info) }
            }
        }
        guard status == noErr else { throw MIDIError.osStatus("MIDIInputPortCreate", status) }
    }

    deinit {
        MIDIPortDispose(port)
        MIDIClientDispose(client)
        refCons.forEach { $0.deallocate() }
    }

    public var selection: MIDISourceSelection {
        get { lock.lock(); defer { lock.unlock() }; return _selection }
        set {
            lock.lock(); _selection = newValue; lock.unlock()
            refreshConnections()
        }
    }

    public var connectedSources: [MIDISourceInfo] {
        lock.lock(); defer { lock.unlock() }
        return Array(connected.values).sorted { $0.name < $1.name }
    }

    public static func availableSources() -> [MIDISourceInfo] {
        (0..<MIDIGetNumberOfSources()).compactMap { i in
            let src = MIDIGetSource(i)
            guard src != 0 else { return nil }
            return MIDISourceInfo(uniqueID: Self.uniqueID(src), name: Self.displayName(src))
        }
    }

    public func refreshConnections() {
        refreshLock.lock()
        defer { refreshLock.unlock() }
        var endpoints: [Int32: MIDIEndpointRef] = [:]
        for i in 0..<MIDIGetNumberOfSources() {
            let src = MIDIGetSource(i)
            if src != 0 { endpoints[Self.uniqueID(src)] = src }
        }
        let all = Self.availableSources()
        // Decide under the lock, but call CoreMIDI outside it: the read callback takes the same lock.
        lock.lock()
        let wanted = Set(_selection.resolve(in: all).map(\.uniqueID))
        let current = connected
        lock.unlock()

        for (endpoint, info) in current where !wanted.contains(info.uniqueID) || endpoints[info.uniqueID] != endpoint {
            MIDIPortDisconnectSource(port, endpoint)
            lock.lock(); connected[endpoint] = nil; lock.unlock()
        }
        for uid in wanted {
            guard let endpoint = endpoints[uid], current[endpoint] == nil, let info = all.first(where: { $0.uniqueID == uid }) else { continue }
            // Freed only in deinit so an in-flight callback never sees a dangling refCon.
            let refCon = UnsafeMutablePointer<Int32>.allocate(capacity: 1)
            refCon.initialize(to: uid)
            refCons.append(refCon)
            if MIDIPortConnectSource(port, endpoint, refCon) == noErr {
                lock.lock(); connected[endpoint] = info; lock.unlock()
            }
        }
        lock.lock()
        let now = Array(connected.values).sorted { $0.name < $1.name }
        lock.unlock()
        onSourcesChanged?(all, now)
    }

    static func uniqueID(_ obj: MIDIObjectRef) -> Int32 {
        var v: Int32 = 0
        MIDIObjectGetIntegerProperty(obj, kMIDIPropertyUniqueID, &v)
        return v
    }

    static func displayName(_ obj: MIDIObjectRef) -> String {
        var name: Unmanaged<CFString>?
        if MIDIObjectGetStringProperty(obj, kMIDIPropertyDisplayName, &name) == noErr, let s = name?.takeRetainedValue() {
            return s as String
        }
        return "MIDI \(uniqueID(obj))"
    }
}

public enum MIDIError: Error, CustomStringConvertible {
    case osStatus(String, OSStatus)
    public var description: String {
        switch self {
        case .osStatus(let call, let s): return "\(call) failed (OSStatus \(s))"
        }
    }
}

/// Sends notes to a CoreMIDI destination (e.g. a DAW via the IAC bus, or a hardware synth).
public final class MIDIOutput: @unchecked Sendable {
    private var client = MIDIClientRef()
    private var port = MIDIPortRef()
    private let lock = NSLock()
    private var destination: MIDIEndpointRef = 0

    public init(clientName: String = "Kontrol Practice Out") throws {
        var status = MIDIClientCreateWithBlock(clientName as CFString, &client, nil)
        guard status == noErr else { throw MIDIError.osStatus("MIDIClientCreate", status) }
        status = MIDIOutputPortCreate(client, "Output" as CFString, &port)
        guard status == noErr else { throw MIDIError.osStatus("MIDIOutputPortCreate", status) }
    }

    deinit {
        MIDIPortDispose(port)
        MIDIClientDispose(client)
    }

    public static func availableDestinations() -> [MIDISourceInfo] {
        (0..<MIDIGetNumberOfDestinations()).compactMap { i in
            let d = MIDIGetDestination(i)
            guard d != 0 else { return nil }
            return MIDISourceInfo(uniqueID: MIDIInput.uniqueID(d), name: MIDIInput.displayName(d))
        }
    }

    public func setDestination(uniqueID: Int32?) {
        var found: MIDIEndpointRef = 0
        if let uniqueID {
            for i in 0..<MIDIGetNumberOfDestinations() where MIDIInput.uniqueID(MIDIGetDestination(i)) == uniqueID {
                found = MIDIGetDestination(i)
            }
        }
        lock.lock(); destination = found; lock.unlock()
    }

    public func send(_ message: MIDIMessage, channel: UInt8 = 0) {
        let word: UInt32
        switch message {
        case .noteOn(_, let p, let v): word = 0x2090_0000 | UInt32(channel & 0xF) << 16 | UInt32(p) << 8 | UInt32(v)
        case .noteOff(_, let p): word = 0x2080_0000 | UInt32(channel & 0xF) << 16 | UInt32(p) << 8
        case .controlChange(_, let c, let v): word = 0x20B0_0000 | UInt32(channel & 0xF) << 16 | UInt32(c) << 8 | UInt32(v)
        case .other: return
        }
        lock.lock(); let dest = destination; lock.unlock()
        guard dest != 0 else { return }
        var list = MIDIEventList()
        let packet = MIDIEventListInit(&list, ._1_0)
        var w = word
        MIDIEventListAdd(&list, MemoryLayout<MIDIEventList>.size, packet, 0, 1, &w)
        MIDISendEventList(port, dest, &list)
    }
}
