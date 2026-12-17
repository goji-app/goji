import CryptoKit
import Network
import SwiftUI

struct TVPairing: View {
    @State private var scan = false
    @State private var invitation: String?
    @State private var status = ""
    @State private var busy = false

    var body: some View {
        VStack(alignment: .leading) {
            Button { scan = true } label: {
                RowLabel(icon: "tv", title: "Подключить ТВ", subtitle: "Сканировать QR на Android TV в той же сети")
            }.buttonStyle(.plain).disabled(busy)
            if !status.isEmpty { Text(status).font(GojiFont.caption()) }
        }
        .orbitSheet(isPresented: $scan) {
            QRScannerSheet { code in
                scan = false
                invitation = code
            }
        }
        .alert("Подключить свой телевизор?", isPresented: Binding(get: { invitation != nil && !scan },
                set: { if !$0 { invitation = nil } }), presenting: invitation) { code in
            Button("Отмена", role: .cancel) {}
            Button("Продолжить") {
                busy = true
                status = "Подключение…"
                Task { @MainActor in
                    defer { busy = false }
                    do {
                        guard let link = await AuthService.shared.transferURI() else { throw URLError(.userAuthenticationRequired) }
                        let email = try AuthService.transferEmail(link)
                        let ok = try await TVDelivery.send(code: code, email: email)
                        status = ok ? "Продолжите вход на ТВ" : "Проверьте Wi-Fi и обновите QR на ТВ"
                    } catch { status = "Не удалось подключить ТВ. Проверьте сеть и обновите QR-код." }
                }
            }
        } message: { _ in
            Text("Передадим на ТВ адрес почты. Введите код из письма на телевизоре.")
        }
    }
}

private enum TVDelivery {
    static func send(code: String, email: String) async throws -> Bool {
        let fields = code.components(separatedBy: ":")
        guard fields.count == 5, fields[0] == "goji-tv", fields[1] == "1",
              let ip = IPv4Address(fields[2]), let port = UInt16(fields[3]), port >= 1024,
              let endpoint = NWEndpoint.Port(rawValue: port), fields[4].count == 43 else { throw URLError(.badURL) }
        let bytes = [UInt8](ip.rawValue)
        guard bytes[0] == 10 || (bytes[0] == 172 && (16...31).contains(bytes[1])) ||
              (bytes[0] == 192 && bytes[1] == 168) else { throw URLError(.badURL) }
        let base64 = fields[4].replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        guard let key = Data(base64Encoded: base64 + "="), key.count == 32,
              let box = try AES.GCM.seal(Data(email.utf8), using: SymmetricKey(data: key)).combined,
              (31...400).contains(box.count) else { throw URLError(.badURL) }
        let payload = Data([UInt8(box.count >> 8), UInt8(box.count & 255)]) + box
        let connection = NWConnection(host: .ipv4(ip), port: endpoint, using: .tcp)
        let queue = DispatchQueue(label: "goji.tv.invitation")
        return await withCheckedContinuation { continuation in
            let once = DeliveryResult(continuation, connection)
            queue.asyncAfter(deadline: .now() + 10) { once.finish(false) }
            connection.start(queue: queue)
            connection.send(content: payload, completion: .contentProcessed { error in
                guard error == nil else { once.finish(false); return }
                connection.receive(minimumIncompleteLength: 1, maximumLength: 1) { data, _, _, _ in
                    once.finish(data?.first == 1)
                }
            })
        }
    }
}

// Both the timeout and NWConnection callbacks run on the same serial queue.
private final class DeliveryResult {
    private var continuation: CheckedContinuation<Bool, Never>?
    private let connection: NWConnection
    init(_ continuation: CheckedContinuation<Bool, Never>, _ connection: NWConnection) {
        self.continuation = continuation
        self.connection = connection
    }
    func finish(_ delivered: Bool) {
        guard let value = continuation else { return }
        continuation = nil
        connection.cancel()
        value.resume(returning: delivered)
    }
}
