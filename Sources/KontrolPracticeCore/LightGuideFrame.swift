/// Device-independent key colour. Backends translate it to their own palette.
public struct GuideColor: Sendable, Hashable {
    public enum Hue: String, Sendable, Hashable, CaseIterable {
        case red, orange, yellow, green, blue, purple, pink, white
    }

    public var hue: Hue
    public var bright: Bool

    public init(_ hue: Hue, bright: Bool = true) {
        self.hue = hue
        self.bright = bright
    }
}

public struct LightPalette: Sendable, Equatable {
    public var rightTarget = GuideColor(.blue)
    public var leftTarget = GuideColor(.green)
    public var satisfied = GuideColor(.white, bright: false)
    public var rightPreview = GuideColor(.blue, bright: false)
    public var leftPreview = GuideColor(.green, bright: false)
    public var wrongNote = GuideColor(.red)

    public init() {}

    public func color(for role: LightRole) -> GuideColor {
        switch role {
        case .target(.right): return rightTarget
        case .target(.left): return leftTarget
        case .satisfied: return satisfied
        case .preview(.right): return rightPreview
        case .preview(.left): return leftPreview
        }
    }
}

/// 128 entries indexed by MIDI note; `nil` = off.
public struct LightGuideFrame: Sendable, Equatable {
    public var colors: [GuideColor?]

    public static let off = LightGuideFrame(colors: Array(repeating: nil, count: 128))

    public init(colors: [GuideColor?]) {
        var c = Array(colors.prefix(128))
        if c.count < 128 { c += Array(repeating: nil, count: 128 - c.count) }
        self.colors = c
    }

    public init(lights: [UInt8: LightRole], palette: LightPalette = LightPalette(), flashes: [UInt8: GuideColor] = [:]) {
        var c = [GuideColor?](repeating: nil, count: 128)
        for (pitch, role) in lights where pitch < 128 { c[Int(pitch)] = palette.color(for: role) }
        for (pitch, color) in flashes where pitch < 128 && lights[pitch] == nil { c[Int(pitch)] = color }
        self.colors = c
    }

    public subscript(pitch: UInt8) -> GuideColor? { pitch < 128 ? colors[Int(pitch)] : nil }

    public var isDark: Bool { colors.allSatisfy { $0 == nil } }
}
