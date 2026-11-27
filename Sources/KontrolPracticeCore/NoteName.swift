import Foundation
/// Scientific pitch notation with C4 = MIDI 60 (as used by Native Instruments and most DAWs).
public enum NoteName {
    private static let names = ["C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"]

    public static func name(_ pitch: UInt8) -> String {
        "\(names[Int(pitch) % 12])\(Int(pitch) / 12 - 1)"
    }

    /// Parses "C4", "f#3", "Bb2", "c-1" or a plain MIDI number ("60").
    public static func parse(_ text: String) -> UInt8? {
        let t = text.trimmingCharacters(in: .whitespaces)
        if let n = Int(t) { return (0...127).contains(n) ? UInt8(n) : nil }
        guard let first = t.first?.uppercased(), let base = ["C": 0, "D": 2, "E": 4, "F": 5, "G": 7, "A": 9, "B": 11][first] else { return nil }
        var rest = t.dropFirst()
        var semitone = base
        if rest.first == "#" { semitone += 1; rest = rest.dropFirst() }
        else if rest.first == "b" { semitone -= 1; rest = rest.dropFirst() }
        guard let octave = Int(rest) else { return nil }
        let value = (octave + 1) * 12 + semitone
        return (0...127).contains(value) ? UInt8(value) : nil
    }
}
