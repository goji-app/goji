import SwiftUI

struct PolarisSky: View {
    let moving: Bool
    let salvo: Date?
    // Keep in sync with PolarisView.DrawSky on Windows and PolarisHome on Android.
    private static let fireworkColors: [Color] = [
        Color(UIColor(argb: 0xFF7FFFD4)), Color(UIColor(argb: 0xFFF5DEB3)),
        Color(UIColor(argb: 0xFFDDA0DD)), .white
    ]

    private func drawFireworks(_ ctx: inout GraphicsContext, _ width: Double, _ height: Double, _ elapsed: Double) {
        // Use the short edge for the spread so side bursts fit portrait screens.
        let scale = min(width, height)
        for (burst, color) in Self.fireworkColors.enumerated() {
            let n = Double(burst)
            let age = moving ? elapsed - 0.46 * n : 1.12
            guard age >= 0, age < 2.59 else { continue }
            let x = width * (burst % 2 == 0 ? 0.68 + 0.04 * n : 0.12 + 0.043 * n)
            let y = height * (0.18 + 0.052 * n)
            // Windows alternates dots and trails, then adds a rocket. Every seventh element gets a white tip.
            let particles = 72
            let first = burst * (particles * 2 + 1)
            func tipColor(_ index: Int) -> Color {
                (first + index * 2) % 7 == 0 ? .white : color
            }
            if age < 0.69 {
                let remaining = 1 - age / 0.69
                let px = x + (width * 0.27 - x) * remaining
                let py = y + (height * 0.61 - y) * remaining * remaining
                let rocket = CGRect(x: px - 2.5, y: py - 2.5, width: 5, height: 5)
                ctx.fill(Path(ellipseIn: rocket), with: .color(tipColor(particles)))
                continue
            }

            let v = (age - 0.69) / 1.9
            let tail = max(0, v - 0.105)
            let headRadius = scale * (1 - exp(-3.2 * v))
            let tailRadius = scale * (1 - exp(-3.2 * tail))
            for particle in 0..<particles {
                let p = Double(particle)
                let angle = p * 2.39996 + n + 0.045 * sin(143.37 * p)
                let speed = 0.123 + 0.049 * sin(71.93 * p + n)
                let dx = speed * cos(angle)
                let dy = speed * sin(angle)
                func point(_ u: Double, _ radius: Double) -> CGPoint {
                    CGPoint(x: x + radius * dx + 12 * u, y: y + radius * dy + scale * 0.126 * u * u)
                }
                let head = point(v, headRadius)
                let alpha = (1 - v * v) * (0.81 + 0.18 * sin(p + v * 39))
                let dot = CGRect(x: head.x - 1.5, y: head.y - 1.5, width: 3, height: 3)
                ctx.fill(Path(ellipseIn: dot), with: .color(tipColor(particle).opacity(alpha)))
                var trail = Path()
                trail.move(to: head)
                trail.addLine(to: point(tail, tailRadius))
                ctx.stroke(trail, with: .color(color.opacity(alpha * 0.78)), lineWidth: 1.6)
            }
        }
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !moving || salvo == nil)) { tick in
            Canvas { ctx, size in
                let width = Double(size.width), height = Double(size.height)
                guard let start = salvo else { return }
                drawFireworks(&ctx, width, height, tick.date.timeIntervalSince(start))
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
