import Foundation
import KontrolPracticeCore

public enum LightGuideStatus: Sendable, Equatable, CustomStringConvertible {
    case stopped
    case connecting
    case connected(String)
    case unavailable(String)

    public var description: String {
        switch self {
        case .stopped: return "stopped"
        case .connecting: return "connecting…"
        case .connected(let s): return "connected: \(s)"
        case .unavailable(let s): return "unavailable: \(s)"
        }
    }

    public var isConnected: Bool {
        if case .connected = self { return true }
        return false
    }
}

/// Something that can light keys. Implementations must be safe to call from any thread.
public protocol LightGuideOutput: AnyObject, Sendable {
    var displayName: String { get }
    func setStatusHandler(_ handler: @escaping @Sendable (LightGuideStatus) -> Void)
    func start()
    func show(_ frame: LightGuideFrame)
    /// Same as `show(_:)`, tagging the frame so logs can match it with what the screen drew.
    func show(_ frame: LightGuideFrame, sequence: Int)
    /// Forget the current connection and try again (e.g. after the keyboard was re-plugged).
    func reconnect()
    /// Turn every LED off and release the connection. Blocks briefly so it is safe at app exit.
    func shutdown()
}

public extension LightGuideOutput {
    func show(_ frame: LightGuideFrame, sequence: Int) { show(frame) }
}

/// No hardware: keeps the last frame so the UI or a test can display it.
public final class SimulatedLightGuide: LightGuideOutput, @unchecked Sendable {
    public let displayName = "Simulated (on-screen only)"
    private let lock = NSLock()
    private var frame = LightGuideFrame.off
    private var handler: (@Sendable (LightGuideStatus) -> Void)?

    public init() {}

    public var currentFrame: LightGuideFrame {
        lock.lock(); defer { lock.unlock() }
        return frame
    }

    public func setStatusHandler(_ handler: @escaping @Sendable (LightGuideStatus) -> Void) {
        lock.lock(); self.handler = handler; lock.unlock()
    }

    public func start() {
        lock.lock(); let h = handler; lock.unlock()
        h?(.connected("simulation"))
    }

    public func show(_ frame: LightGuideFrame) {
        lock.lock(); self.frame = frame; lock.unlock()
    }

    public func reconnect() { start() }

    public func shutdown() {
        lock.lock(); frame = .off; let h = handler; lock.unlock()
        h?(.stopped)
    }
}

/// NI ODR palette: high 6 bits select the colour, low 2 bits the intensity.
/// The colour id (`byte >> 2`) must be one of the service's `NI::NHL2::LEDColor` values
/// (NIHardwareConnectionService 2.1.5 R14 binary: 0 Black, 1 Red, 2 Orange, 3 LightOrange, 4 WarmYellow,
/// 5 Yellow, 6 Lime, 7 Green, 8 Mint, 9 Cyan, 10 Turquoise, 11 Blue, 12 Plum, 13 Violet, 14 Purple,
/// 15 Magenta, 16 Fuchsia, 30 Grey, 31 White). Any other id makes the service reject the whole frame
/// ("Arguments cannot be parsed"), so the keyboard silently keeps the previous one.
/// The dim variant (`| 0x01`) is accepted by the service; how it renders is unverified on hardware.
public enum ODRColour {
    public static func base(_ hue: GuideColor.Hue) -> UInt8 {
        switch hue {
        case .red: return 0x04
        case .orange: return 0x08
        case .yellow: return 0x10
        case .green: return 0x1C
        case .blue: return 0x2C
        case .purple: return 0x34
        case .pink: return 0x38
        case .white: return 0x7C // LEDColor 31; 0x44 (id 17) does not exist and is rejected
        }
    }

    public static func byte(for color: GuideColor?) -> UInt8 {
        guard let color else { return 0 }
        return color.bright ? base(color.hue) : base(color.hue) | 0x01
    }

    public static func bytes(for frame: LightGuideFrame) -> [UInt8] {
        frame.colors.map(byte(for:))
    }
}
