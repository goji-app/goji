import SwiftUI

struct PolarisSky: View {
    let moving: Bool
    let salvo: Date?
    let wide: Bool

    private static let wideLights: [Double] = [0.0514,0.1254,0.049,0.2338,0.0556,0.4431,0.0269,0.0956,0.0508,0.475,0.0502,0.2657,0.0227,0.3401,0.0461,0.6291,0.0132,0.5898,0.0568,0.2922,0.1154,0.492,0.07,0.6472,0.0957,0.813,0.7225,0.729,0.8248,0.78,0.9091,0.6281,0.5897,0.7651,0.9593,0.6854,0.7416,0.6419,0.8451,0.7056,0.8451,0.7418,0.6543,0.7492,0.7709,0.7545,0.8158,0.6738,0.8654,0.7343,0.6651,0.7715,0.8654,0.7768,0.7584,0.7194,0.5538,0.7439,0.9474,0.6472,0.6406,0.7705,0.8858,0.7821,0.7584,0.796,0.7028,0.7407,0.6304,0.7503,0.6705,0.7194,0.692,0.7843,0.5766,0.7237,0.8882,0.7365,0.6202,0.7131,0.7243,0.7821,0.5664,0.7641,0.9001,0.7673,0.6956,0.7131,0.9312,0.6238,0.6077,0.7503,0.9821,0.593,0.8989,0.6514,0.936,0.8087,0.6202,0.7683,0.6944,0.6748]
    private static let phoneLights: [Double] = [0.0297,0.1314,0.0187,0.3733,0.0143,0.283,0.0297,0.5417,0.0275,0.4323,0.0505,0.092,0.0352,0.5041,0.0451,0.1829,0.0209,0.1748,0.0791,0.5341,0.0099,0.4757,0.0615,0.1545,0.0066,0.4236,0.8055,0.6186,0.8813,0.6111,0.9593,0.5752,0.7703,0.7338,0.7626,0.6209,0.7967,0.6372,0.6692,0.64,0.8813,0.5816,0.8769,0.647,0.6165,0.6817,0.7725,0.7089,0.7462,0.7147,0.6176,0.636,0.7198,0.6615,0.8989,0.6273,0.5637,0.6771,0.5637,0.6296,0.7626,0.5764,0.9308,0.6262,0.8538,0.6424,0.9176,0.6644,0.6791,0.6181,0.7637,0.6545,0.7099,0.7205,0.6637,0.6904,0.9396,0.5822,0.8253,0.6464,0.5989,0.6273,0.6451,0.6377,0.8659,0.7431,0.7418,0.5648,0.9033,0.6476,0.9747,0.6591,0.7033,0.6111,0.8352,0.5793,0.7407,0.6447,0.9154,0.5637,0.8473,0.6626]

    private func illuminate(_ ctx: inout GraphicsContext, _ width: Double, _ height: Double, _ t: Double) {
        let coords = wide ? Self.wideLights : Self.phoneLights
        let r = min(width, height) * 0.014
        for j in stride(from: 0, to: coords.count, by: 2) {
            let p = CGPoint(x: width*coords[j], y: height*coords[j+1])
            let speed = coords[j] < 0.2 ? 2.4 : 0.82
            let a = 0.48 + 0.45*sin(Double(j)*2.7 + speed*t)
            let bulb = Path(ellipseIn: CGRect(x:p.x-r, y:p.y-r, width:2*r,height:2*r))
            ctx.fill(bulb, with: .radialGradient(Gradient(colors:[.yellow.opacity(a),.orange.opacity(a*0.42),.clear]), center:p, startRadius:0, endRadius:r))
        }
        for band in 0..<2 {
            var curve = Path()
            curve.move(to:.zero)
            for n in 0...64 {
                let x = Double(n)/64
                let base = (wide ? 0.45 : 0.48) - 0.26*pow(2*x-1,2)
                let y = base + 0.038*sin(10*x+t*0.55+Double(band)) + 0.013*sin(24*x-t*0.86)
                curve.addLine(to:CGPoint(x:x*width,y:y*height))
            }
            curve.addLine(to:CGPoint(x:width,y:0))
            curve.closeSubpath()
            let hue: Color = band == 0 ? .mint : .indigo
            ctx.fill(curve, with: .linearGradient(Gradient(colors:[.clear,hue.opacity(0.16)]), startPoint:.zero, endPoint:CGPoint(x:0,y:height*0.5)))
        }
    }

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
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !moving)) { tick in
            Canvas { ctx, size in
                let t = moving ? tick.date.timeIntervalSinceReferenceDate : 0
                let width = Double(size.width), height = Double(size.height)
                illuminate(&ctx,width,height,t)
                for n in 0..<62 {
                    let k = Double(n)
                    let radius = 0.5 + Double(n % 4) * 0.28
                    let x = width * (k * 0.618034).truncatingRemainder(dividingBy: 1) + 6 * sin(t + k)
                    let speed = 0.014 + Double(n % 5) * 0.004
                    let y = height * (k * 0.317 + t * speed).truncatingRemainder(dividingBy: 1)
                    let box = CGRect(x: x, y: y, width: radius * 2, height: radius * 2)
                    ctx.fill(Path(ellipseIn: box), with: .color(.white.opacity(0.5)))
                }
                guard let start = salvo else { return }
                drawFireworks(&ctx, width, height, tick.date.timeIntervalSince(start))
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
