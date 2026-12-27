import SwiftUI
import UserNotifications

struct LiveTransfer: Identifiable {
    let id: Int
    let upload: Bool
    let bytes: Int64
    let total: Int64
    init?(_ file: TDClient.JSON) {
        guard let number = file["id"] as? Int,
              let local = file["local"] as? TDClient.JSON, let remote = file["remote"] as? TDClient.JSON else { return nil }
        id = number
        upload = remote["is_uploading_active"] as? Bool == true
        guard upload || local["is_downloading_active"] as? Bool == true else { return nil }
        bytes = ((upload ? remote["uploaded_size"] : local["downloaded_size"]) as? NSNumber)?.int64Value ?? 0
        total = max((file["size"] as? NSNumber)?.int64Value ?? 0,(file["expected_size"] as? NSNumber)?.int64Value ?? 0)
    }
}

@MainActor final class Transfers: ObservableObject {
    @Published var active = [Int:LiveTransfer]()
    @Published var connection = "Подключение"
    func receive(_ update: TDClient.JSON) {
        if let file = update["file"] as? TDClient.JSON, let id = file["id"] as? Int {
            if let transfer = LiveTransfer(file) { active[id] = transfer }
            else if active[id] != nil { active.removeValue(forKey:id) }
        }
        if let state = update["state"] as? TDClient.JSON {
            switch state["@type"] as? String {
            case "connectionStateReady": connection = "Подключено"
            case "connectionStateWaitingForNetwork": connection = "Ожидание сети"
            case "connectionStateUpdating": connection = "Обновление"
            case "connectionStateConnectingToProxy": connection = "Соединение с прокси"
            default: connection = "Подключение"
            }
        }
    }
}

struct TransferCenter: View {
    @ObservedObject var client: TDClient
    @ObservedObject var transfers: Transfers
    @ObservedObject var backup: AlbumBackup
    @State private var error = ""
    var body: some View {
        List {
            Section("Синхронизация") {
                Text(backup.status)
                if backup.running { Button("Приостановить") { backup.stop() } }
                NavigationLink("Настроить") { BackupSettings(model:backup,client:client) }
            }
            Section("Telegram") {
                LabeledContent("Сеть",value:transfers.connection)
                if !client.partProgress.isEmpty { Text(client.partProgress) }
                if transfers.active.isEmpty { Text("Нет активных передач").foregroundStyle(.secondary) }
                ForEach(transfers.active.values.sorted { $0.id < $1.id }) { row in
                    VStack(alignment:.leading,spacing:8) {
                        Label((row.upload ? "Отправка" : "Скачивание") + " №\(row.id)",systemImage:row.upload ? "arrow.up.circle" : "arrow.down.circle")
                        if row.total > 0 {
                            ProgressView(value:min(1,Double(row.bytes)/Double(row.total)))
                        }
                        Text(ByteCountFormatter.string(fromByteCount:row.bytes,countStyle:.file))
                        if !row.upload {
                            Button("Отменить скачивание",role:.destructive) {
                                Task {
                                    do { _ = try await client.call(["@type":"cancelDownloadFile","file_id":row.id,"only_if_pending":false]) }
                                    catch { self.error = error.localizedDescription }
                                }
                            }.buttonStyle(.borderless)
                        }
                    }
                }
                if !error.isEmpty { Text(error).foregroundStyle(.red) }
            }
        }.navigationTitle("Передачи")
    }
}

struct TelegramNetwork: View {
    let client: TDClient
    @State private var proxies = [TDClient.JSON]()
    @State private var server = ""
    @State private var port = ""
    @State private var kind = "proxyTypeSocks5"
    @State private var login = ""
    @State private var password = ""
    @State private var status = ""
    @State private var busy = false
    @State private var bytes: Int64 = 0
    @State private var clean = false

    var body: some View {
        Form {
            Section("Подключение Telegram") {
                if busy { ProgressView() }
                if !status.isEmpty { Text(status) }
                Button("Без прокси") { send(["@type":"disableProxy"]) }
                ForEach(proxies.indices,id:\.self) { i in
                    let row = proxies[i]
                    if let id = row["id"] as? Int, let proxy = row["proxy"] as? TDClient.JSON {
                        let host = proxy["server"] as? String ?? ""
                        let active = row["is_enabled"] as? Bool == true
                        Menu {
                            if !active { Button("Подключить") { send(["@type":"enableProxy","proxy_id":id]) } }
                            Button("Проверить") { send(["@type":"pingProxy","proxy":proxy]) }
                            if !active { Button("Удалить",role:.destructive) { send(["@type":"removeProxy","proxy_id":id]) } }
                        } label: { Label(host + " · \(proxy["port"] as? Int ?? 0)",systemImage:active ? "checkmark.circle.fill" : "network") }
                    }
                }
            }
            Section("Новый прокси") {
                Picker("Протокол",selection:$kind) {
                    Text("SOCKS5").tag("proxyTypeSocks5")
                    Text("HTTP").tag("proxyTypeHttp")
                    Text("MTProto").tag("proxyTypeMtproto")
                }.onChange(of:kind) { _,_ in login = ""; password = "" }
                TextField("Сервер",text:$server).keyboardType(.URL)
                TextField("Порт",text:$port).keyboardType(.numberPad)
                if kind != "proxyTypeMtproto" { TextField("Имя пользователя",text:$login) }
                SecureField(kind == "proxyTypeMtproto" ? "Секрет" : "Пароль",text:$password)
                Button("Добавить и подключить") {
                    guard let number = Int(port), (1...65535).contains(number), !server.isEmpty,
                          !server.contains("/"), !server.contains("@"), !server.contains(" ")
                    else { status = "Проверьте сервер и порт."; return }
                    var type: TDClient.JSON = ["@type":kind]
                    if kind == "proxyTypeMtproto" { type["secret"] = password }
                    else {
                        type["username"] = login
                        type["password"] = password
                        if kind == "proxyTypeHttp" { type["http_only"] = false }
                    }
                    let proxy: TDClient.JSON = ["@type":"proxy","server":server,"port":number,"type":type]
                    send(["@type":"addProxy","proxy":proxy,"enable":true,"comment":""])
                }
            }.textInputAutocapitalization(.never).autocorrectionDisabled()
            Section("Кэш Telegram") {
                LabeledContent("Файлы",value:ByteCountFormatter.string(fromByteCount:bytes,countStyle:.file))
                Button("Очистить кэш",role:.destructive) { clean = true }
            }
        }.disabled(busy)
        .navigationTitle("Сеть и кэш")
        .task { send(nil) }
        .confirmationDialog("Удалить скачанные временные файлы? Личные копии в «Офлайн» останутся.",isPresented:$clean,titleVisibility:.visible) {
            Button("Очистить",role:.destructive) {
                guard client.transfers.active.isEmpty else { status = "Дождитесь завершения передач."; return }
                send(["@type":"optimizeStorage","size":0,"ttl":0,"count":0,"immunity_delay":60,
                      "file_types":[],"chat_ids":[],"exclude_chat_ids":[],"return_deleted_file_statistics":false,"chat_limit":0])
            }
        }
    }
    private func send(_ request: TDClient.JSON?) {
        guard !busy else { return }
        busy = true
        status = ""
        Task { @MainActor in
            defer { busy = false }
            do {
                if let request {
                    let result = try await client.call(request)
                    if let delay = result["seconds"] as? Double { status = "\(Int(delay * 1000)) мс" }
                    if request["@type"] as? String == "addProxy" { server = ""; port = ""; login = ""; password = "" }
                }
                let list = try await client.call(["@type":"getProxies"])
                proxies = list["proxies"] as? [TDClient.JSON] ?? []
                let info = try await client.call(["@type":"getStorageStatisticsFast"])
                bytes = (info["files_size"] as? NSNumber)?.int64Value ?? 0
            } catch { status = error.localizedDescription }
        }
    }
}

struct SyncPreferences: View {
    @AppStorage("sync.notify") private var notify = false
    @AppStorage("sync.power") private var power = false
    @State private var denied = false
    var body: some View {
        Section("Синхронизация") {
            Toggle("Фоновые задачи только на зарядке",isOn:$power)
            Toggle("Уведомления о результате",isOn:Binding(get:{ notify },set:{ value in
                if !value { notify = false; return }
                Task { @MainActor in
                    notify = (try? await UNUserNotificationCenter.current().requestAuthorization(options:[.alert,.sound])) == true
                    denied = !notify
                }
            }))
            if denied { Text("Разрешите уведомления в настройках iPhone.") }
        }
    }
    static func report(success:Bool) {
        guard UserDefaults.standard.bool(forKey:"sync.notify") else { return }
        let content = UNMutableNotificationContent()
        content.title = "GramDrive"
        content.body = success ? "Синхронизация завершена." : "Не удалось завершить синхронизацию. Проверьте раздел «Передачи»."
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier:"sync.result",content:content,trigger:nil),withCompletionHandler:nil)
    }
}
