import SwiftUI
import LocalAuthentication

struct OrbitGate: View {
    @Environment(\.scenePhase) private var phase
    @AppStorage("orbit.lock") private var enabled = false
    @AppStorage("orbit.private") private var masked = false
    @State private var locked = UserDefaults.standard.bool(forKey: "orbit.lock")
    @State private var context: LAContext?
    @State private var error = ""

    var body: some View {
        Group {
            if enabled && locked {
                VStack(spacing: 20) {
                    Text("Goji Orbit").font(.title2.bold())
                    Button("Разблокировать") {
                        let prompt = LAContext()
                        context = prompt
                        Task { @MainActor in
                            let ok = try? await prompt.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "Открыть Goji Orbit")
                            guard context === prompt else { return }
                            context = nil
                            if ok == true { locked = false; error = "" }
                            else { error = "Подтвердите вход ещё раз" }
                        }
                    }.disabled(context != nil)
                    Text(error)
                }
            } else {
                RootView()
            }
        }
        .onChange(of: phase) { state in
            if state == .background {
                context?.invalidate()
                context = nil
                locked = enabled
            }
        }
        .overlay {
            if (masked || enabled) && phase != .active { Color.black.ignoresSafeArea() }
        }
    }
}

@MainActor
final class OrbitTrace: ObservableObject {
    static let shared = OrbitTrace()
    @Published var text = ""
    @Published var running = false
    private var task: Task<Void, Never>?
    private var generation = UUID()

    static func probe() async -> Int {
        let vpn = VPNController.shared
        guard vpn.phase == .connected else { return -2 }
        let since = vpn.connectedSince
        let result = await vpn.send(["type": TunnelMessage.status.rawValue, "checkVPN": true,
                                     "url": AppSettings.shared.pingURL])
        guard vpn.phase == .connected, vpn.connectedSince == since else { return -2 }
        return result?["ms"] as? Int ?? -1
    }

    static func check() async -> String {
        let ms = await probe()
        if ms == -2 { return "VPN не подключён" }
        return ms < 0 ? "Нет ответа через VPN" : "Ответ через VPN · \(ms) мс"
    }

    func toggle() {
        generation = UUID()
        task?.cancel()
        if running { running = false; return }
        let current = generation
        running = true
        text = "Goji iOS \(AppConstants.appVersion)\n"
        task = Task {
            let start = Date()
            while Date().timeIntervalSince(start) < 600 && !Task.isCancelled {
                let result = await Self.check()
                let elapsed = Date().timeIntervalSince(start)
                guard current == generation, !Task.isCancelled else { return }
                if elapsed >= 600 { break }
                text += "\(Int(elapsed)) с · \(result)\n"
                try? await Task.sleep(nanoseconds: UInt64(min(10, 600 - elapsed) * 1_000_000_000))
            }
            if current == generation { running = false }
        }
    }
}

struct OrbitToolsView: View {
    @AppStorage("orbit.lock") private var lock = false
    @AppStorage("orbit.private") private var masked = false
    @ObservedObject private var trace = OrbitTrace.shared
    @State private var message = ""
    @State private var waiting = false

    var body: some View {
        SubScreen(title: "Безопасность и диагностика") {
            GlassCard {
                VStack(alignment: .leading, spacing: 16) {
                    Toggle("Режим приватности", isOn: $masked)
                    Text("Скрывает IP, идентификаторы и журналы.").font(GojiFont.caption())
                    Button(lock ? "Отключить блокировку" : "Включить код устройства и биометрию") {
                        waiting = true
                        Task { @MainActor in
                            defer { waiting = false }
                            let context = LAContext()
                            do {
                                if try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "Изменить защиту Goji Orbit") {
                                    lock.toggle()
                                    message = lock ? "При возврате потребуется разблокировка" : ""
                                }
                            } catch { message = "Проверьте код устройства и повторите подтверждение" }
                        }
                    }.disabled(waiting)
                    Divider()
                    Button("Проверить связь через VPN") {
                        waiting = true
                        Task { @MainActor in message = await OrbitTrace.check(); waiting = false }
                    }.disabled(waiting)
                    if !message.isEmpty { Text(message).font(GojiFont.caption()) }
                    Button(trace.running ? "Остановить диагностику" : "Диагностика на 10 минут") { trace.toggle() }
                    Text("Во время работы приложения записываем статус и задержку каждые 10 секунд. Только на устройстве.")
                        .font(GojiFont.caption())
                    if !trace.text.isEmpty {
                        Button("Скопировать отчёт") { UIPasteboard.general.string = trace.text }
                        Text(trace.text).font(.caption.monospacedDigit()).textSelection(.enabled)
                    }
                }
            }
        }
    }
}
