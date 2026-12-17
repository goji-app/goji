import SwiftUI
import AVFoundation

struct SeasonBackdrop: View {
    let wide: Bool
    let moving: Bool
    @Environment(\.scenePhase) private var phase
    @State private var date = Date()

    var body: some View {
        let month = Calendar(identifier: .gregorian).component(.month, from: date)
        let season = ["winter", "spring", "summer", "autumn"][(month % 12) / 3]
        let name = "orbit_" + season + (wide ? "_desktop" : "_phone")
        ZStack {
            if season == "winter" {
                Image(wide ? "PolarisDesktop" : "PolarisPhone").resizable()
            } else {
                Image(name + ".jpg").resizable()
            }
            if moving && phase == .active, let url = Bundle.main.url(forResource: name, withExtension: "mp4") {
                LoopSurface(url: url).id(name)
            }
            if season == "winter" {
                WinterLights(wide: wide, moving: moving && phase == .active)
            }
        }
        .allowsHitTesting(false)
        .task(id: phase) {
            guard phase == .active else { return }
            while !Task.isCancelled {
                date = Date()
                do { try await Task.sleep(nanoseconds: 30_000_000_000) }
                catch { return }
            }
        }
    }
}

private struct LoopSurface: UIViewRepresentable {
    let url: URL

    final class Host: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        let queue = AVQueuePlayer()
        var loop: AVPlayerLooper?
    }

    func makeUIView(context: Context) -> Host {
        let view = Host()
        view.isOpaque = false
        let layer = view.layer as! AVPlayerLayer
        layer.videoGravity = .resize
        view.queue.isMuted = true
        view.queue.preventsDisplaySleepDuringVideoPlayback = false
        view.loop = AVPlayerLooper(player: view.queue, templateItem: AVPlayerItem(url: url))
        layer.player = view.queue
        view.queue.play()
        return view
    }

    func updateUIView(_ uiView: Host, context: Context) {}

    static func dismantleUIView(_ view: Host, coordinator: ()) {
        view.queue.pause()
        view.loop?.disableLooping()
        view.queue.removeAllItems()
        (view.layer as? AVPlayerLayer)?.player = nil
    }
}

private struct WinterLights: View {
    let wide: Bool
    let moving: Bool
    private static let wideBranches: [(Double, Double)] = [(86, 118), (82, 220), (93, 417), (45, 90), (85, 447), (84, 250), (38, 320), (77, 592), (22, 555), (95, 275), (193, 463), (117, 609), (160, 765)]
    private static let phoneBranches: [(Double, Double)] = [(27, 227), (17, 645), (13, 489), (27, 936), (25, 747), (46, 159), (32, 871), (41, 316), (19, 302), (72, 923), (9, 822), (56, 267), (6, 732)]
    private let colors: [Color] = [.orange, .pink, .yellow, .mint]

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 25, paused: !moving)) { tick in
            Canvas { context, size in
                let t = tick.date.timeIntervalSinceReferenceDate
                let width = wide ? 1672.0 : 910.0
                let top = wide ? 600.0 : 1005.0
                let center = wide ? 1141.0 : 628.0
                context.scaleBy(x: size.width / width, y: size.height / (wide ? 941 : 1728))
                var index = 0
                func dot(_ x: Double, _ y: Double, _ radius: Double, _ color: Color) {
                    let rect = CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2)
                    context.fill(Path(ellipseIn: rect), with: .color(color))
                }
                func bulb(_ x: Double, _ y: Double, _ color: Color, _ radius: Double) {
                    let light = moving ? 0.58 + 0.4 * sin(t * 2.3 + Double(index) * 1.37) : 1
                    index += 1
                    dot(x, y, radius * 3, color.opacity(light * 0.19))
                    dot(x, y, radius, color.opacity(light))
                    dot(x, y, radius * 0.45, .white)
                }
                for row in 0...5 {
                    let steps = row + 2
                    for j in 0...steps {
                        let u = 2 * Double(j) / Double(steps) - 1
                        let dx = u * (8 + 5.2 * Double(row))
                        let dy = Double(20 + row * 23) + Double(5 + row) * (1 - u * u) - u * 3
                        bulb(center + dx * (wide ? 1 : 0.84), top + dy * (wide ? 1 : 0.87),
                             colors[(row + j) % 4], 2.5)
                    }
                }
                bulb(center, top, .yellow, 4.5)
                let branches = wide ? Self.wideBranches : Self.phoneBranches
                for (n, point) in branches.enumerated() {
                    let light = moving ? 0.48 + 0.45 * sin(Double(n) * 5.4 + t * 2.4) : 0.7
                    let center = CGPoint(x: point.0, y: point.1)
                    let bounds = CGRect(x: point.0 - 13, y: point.1 - 13, width: 26, height: 26)
                    let glow = Gradient(colors: [.yellow.opacity(light), .orange.opacity(light * 0.42), .clear])
                    context.fill(Path(ellipseIn: bounds), with: .radialGradient(glow, center: center, startRadius: 0, endRadius: 13))
                }
                guard moving else { return }
                for n in 0..<156 {
                    let speed = 0.027 + 0.005 * Double(n % 4)
                    let progress = (t * speed + 0.618034 * Double(n)).truncatingRemainder(dividingBy: 1)
                    let x = Double(n * 347 % Int(width)) + 15 * sin(t * 0.45 + Double(n))
                    dot(x, progress * (wide ? 941 : 1728), 1 + 0.46 * Double(n % 4), .white.opacity(0.7 * sin(.pi * progress)))
                }
            }
        }
    }
}
