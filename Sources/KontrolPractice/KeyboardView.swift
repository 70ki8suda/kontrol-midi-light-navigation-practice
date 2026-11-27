import KontrolPracticeCore
import SwiftUI

extension GuideColor {
    var swiftUIColor: Color {
        let base: Color
        switch hue {
        case .red: base = Color(red: 0.95, green: 0.25, blue: 0.25)
        case .orange: base = Color(red: 1.0, green: 0.6, blue: 0.15)
        case .yellow: base = Color(red: 0.98, green: 0.85, blue: 0.2)
        case .green: base = Color(red: 0.2, green: 0.8, blue: 0.4)
        case .blue: base = Color(red: 0.2, green: 0.5, blue: 1.0)
        case .purple: base = Color(red: 0.6, green: 0.35, blue: 0.95)
        case .pink: base = Color(red: 1.0, green: 0.45, blue: 0.75)
        case .white: base = Color(white: 0.85)
        }
        return bright ? base : base.opacity(0.4)
    }
}

/// Key geometry for a contiguous MIDI range, shared by drawing and hit-testing.
struct KeyboardLayout {
    let range: ClosedRange<UInt8>
    let size: CGSize

    static func isBlack(_ p: UInt8) -> Bool { [1, 3, 6, 8, 10].contains(Int(p) % 12) }

    var whiteKeys: [UInt8] { range.filter { !Self.isBlack($0) } }
    var whiteWidth: CGFloat { size.width / CGFloat(max(1, whiteKeys.count)) }

    func rect(for pitch: UInt8) -> CGRect {
        if Self.isBlack(pitch) {
            let leftWhite = whiteKeys.firstIndex(of: pitch - 1) ?? 0
            let w = whiteWidth * 0.6
            return CGRect(x: CGFloat(leftWhite + 1) * whiteWidth - w / 2, y: 0, width: w, height: size.height * 0.62)
        }
        let i = whiteKeys.firstIndex(of: pitch) ?? 0
        return CGRect(x: CGFloat(i) * whiteWidth, y: 0, width: whiteWidth, height: size.height)
    }

    func pitch(at point: CGPoint) -> UInt8? {
        for p in range where Self.isBlack(p) && rect(for: p).contains(point) { return p }
        for p in whiteKeys where rect(for: p).contains(point) { return p }
        return nil
    }
}

struct KeyboardView: View {
    let range: ClosedRange<UInt8>
    let frame: LightGuideFrame
    let pressed: Set<UInt8>
    let onPress: (UInt8) -> Void
    let onRelease: (UInt8) -> Void

    @State private var mouseKey: UInt8?

    var body: some View {
        GeometryReader { geo in
            let layout = KeyboardLayout(range: range, size: geo.size)
            Canvas { ctx, _ in
                for p in layout.whiteKeys { drawKey(p, layout: layout, in: &ctx) }
                for p in range where KeyboardLayout.isBlack(p) { drawKey(p, layout: layout, in: &ctx) }
            }
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        let key = layout.pitch(at: value.location)
                        guard key != mouseKey else { return }
                        if let old = mouseKey { onRelease(old) }
                        if let key { onPress(key) }
                        mouseKey = key
                    }
                    .onEnded { _ in
                        if let old = mouseKey { onRelease(old) }
                        mouseKey = nil
                    }
            )
            .accessibilityElement()
            .accessibilityLabel("Keyboard \(NoteName.name(range.lowerBound)) to \(NoteName.name(range.upperBound))")
        }
    }

    private func drawKey(_ p: UInt8, layout: KeyboardLayout, in ctx: inout GraphicsContext) {
        let black = KeyboardLayout.isBlack(p)
        let rect = layout.rect(for: p).insetBy(dx: black ? 0 : 0.75, dy: 0)
        let shape = Path(roundedRect: rect, cornerSize: CGSize(width: 3, height: 3))
        ctx.fill(shape, with: .color(black ? Color(white: 0.12) : Color(white: 0.97)))

        // Light-guide strip, like the LED row above the physical keys, plus a key tint.
        if let color = frame[p] {
            ctx.fill(shape, with: .color(color.swiftUIColor.opacity(black ? 0.75 : 0.55)))
            let strip = CGRect(x: rect.minX + 2, y: rect.minY + 2, width: rect.width - 4, height: 6)
            ctx.fill(Path(roundedRect: strip, cornerSize: CGSize(width: 2, height: 2)), with: .color(color.swiftUIColor))
        }
        if pressed.contains(p) {
            ctx.fill(shape, with: .color(Color.black.opacity(black ? 0.0 : 0.15)))
            ctx.stroke(shape, with: .color(.orange), lineWidth: 2.5)
        } else {
            ctx.stroke(shape, with: .color(Color(white: 0.55)), lineWidth: 0.75)
        }
        if !black, p % 12 == 0 || frame[p] != nil {
            let label = Text(NoteName.name(p)).font(.system(size: max(7, min(11, rect.width * 0.4)))).foregroundColor(Color(white: 0.35))
            ctx.draw(label, at: CGPoint(x: rect.midX, y: rect.maxY - 10))
        }
    }
}
