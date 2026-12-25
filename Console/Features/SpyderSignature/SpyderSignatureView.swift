import SwiftUI

/// Approved Spyder Signature visual reference v1, 2026-12-25.
/// A static, scalable design component. Does not encode or verify information.
/// Canonical reference: SpyderSignature-v1.svg.
/// Requires iOS 15+ / macOS 12+ (SwiftUI Canvas).
public struct SpyderSignatureView: View {
    public init() {}

    private let ink = Color.white
    private let background = Color(red: 16.0 / 255.0, green: 16.0 / 255.0, blue: 16.0 / 255.0)

    public var body: some View {
        Canvas { originalContext, size in
            guard size.width > 0, size.height > 0 else { return }
            var context = originalContext
            let scale = min(size.width / 300, size.height / 280)
            context.translateBy(x: (size.width - 300 * scale) / 2,
                                y: (size.height - 280 * scale) / 2)
            context.scaleBy(x: scale, y: scale)
            draw(in: context)
        }
        .aspectRatio(300.0 / 280.0, contentMode: .fit)
        .background(background)
        .accessibilityLabel("Spyder Signature — visual reference")
    }

    private func draw(in context: GraphicsContext) {
        let center = CGPoint(x: 150, y: 140)
        let layers: [Double] = [30, 43, 56, 70, 84, 99, 114]

        for (j, radius) in layers.enumerated() {
            let count = 16 + j * 6
            for i in 0..<count where (i * 11 + j * 7 + i * j) % 13 > 1 {
                let angle = Double(i) * 2 * .pi / Double(count) + Double(j) * 0.13
                let dotRadius = 2.2 + Double((i * 5 + j * 3) % 7) * 0.36
                let p = CGPoint(x: CGFloat(150 + radius * cos(angle)), y: CGFloat(140 + radius * sin(angle)))
                context.fill(disk(at: p, radius: CGFloat(dotRadius)), with: .color(ink))
            }
        }

        for (j, radius) in [43.0, 70.0, 99.0, 114.0].enumerated() {
            let rotation = Double(j * 19) * .pi / 180
            var ring = Path()
            ring.addRelativeArc(center: center, radius: CGFloat(radius),
                                startAngle: .radians(rotation), delta: .degrees(360))
            ring.closeSubpath()
            context.stroke(ring, with: .color(ink),
                           style: StrokeStyle(lineWidth: j % 2 == 0 ? 1.3 : 2,
                                              lineCap: .butt,
                                              dash: [CGFloat(12 + j * 8), CGFloat(7 + j * 2), 8, 6]))
        }

        for i in 0..<8 {
            var spoke = context
            spoke.translateBy(x: center.x, y: center.y)
            spoke.rotate(by: .degrees(Double(i * 45)))
            spoke.translateBy(x: -center.x, y: -center.y)

            var ray = Path()
            ray.move(to: CGPoint(x: 150, y: 119))
            ray.addLine(to: CGPoint(x: 150, y: 26))
            spoke.stroke(ray, with: .color(ink), lineWidth: 1.2)

            var connections = Path()
            connections.move(to: CGPoint(x: 150, y: 56))
            connections.addQuadCurve(to: CGPoint(x: 209.4, y: 80.6),
                                     control: CGPoint(x: 181, y: 63))
            connections.move(to: CGPoint(x: 150, y: 84))
            connections.addQuadCurve(to: CGPoint(x: 189.6, y: 100.4),
                                     control: CGPoint(x: 171, y: 90))
            spoke.stroke(connections, with: .color(ink), lineWidth: 1)
            spoke.fill(disk(at: CGPoint(x: 150, y: 26), radius: 4.5), with: .color(ink))
        }

        context.fill(disk(at: center, radius: 20), with: .color(ink))
        var legs = Path()
        for side in [-1, 1] {
            for i in 0..<4 {
                legs.move(to: CGPoint(x: CGFloat(150 + side * 4), y: CGFloat(134 + i * 4)))
                legs.addLine(to: CGPoint(x: CGFloat(150 + side * 9), y: CGFloat(127 + i * 8)))
                legs.addLine(to: CGPoint(x: CGFloat(150 + side * 13), y: CGFloat(125 + i * 9)))
            }
        }
        context.stroke(legs, with: .color(background),
                       style: StrokeStyle(lineWidth: 1.8, lineCap: .round))
        context.fill(Path(ellipseIn: CGRect(x: 145.5, y: 136, width: 9, height: 12)),
                     with: .color(background))
        context.fill(disk(at: CGPoint(x: 150, y: 134), radius: 3.4), with: .color(background))
    }

    private func disk(at center: CGPoint, radius: CGFloat) -> Path {
        Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius,
                              width: radius * 2, height: radius * 2))
    }
}
