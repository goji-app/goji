import SwiftUI
import LocalAuthentication
import CoreImage.CIFilterBuiltins

@main @MainActor struct GramDriveApp: App {
    @StateObject private var client: TDClient
    private let sync: BackgroundSync
    @AppStorage("backup.auto") private var automatic = false
    @AppStorage("backup.backgroundConsent") private var consent = false
    @AppStorage("sync.power") private var charging = false
    @AppStorage("player.auto") private var autoplay = false
    @AppStorage("player.mute") private var mute = false
    @AppStorage("appearance") private var appearance = 0
    @AppStorage("protect") private var protect = false
    @Environment(\.scenePhase) private var phase
    @State private var unlocked = false
    init() {
        installBrand()
        let client = TDClient()
        _client = StateObject(wrappedValue: client)
        sync = BackgroundSync(client: client)
    }
    @State private var authError = ""

    var body: some Scene {
        WindowGroup {
            ZStack {
                if !protect || unlocked { Home(client: client, backup: sync.backup, settings: AnyView(
                        Form {
                            SyncPreferences()
                            Section("Видео на iPhone") {
                                Toggle("Автовоспроизведение",isOn:$autoplay)
                                Toggle("Начинать без звука",isOn:$mute)
                            }
                            Button("Разрешения iPhone") {
                                if let url = URL(string:UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                            }
                            if client.state != "authorizationStateWaitTdlibParameters" && client.state != "starting" {
                                NavigationLink("Сеть и кэш") { TelegramNetwork(client:client) }
                            }
                            Section("Оформление") {
                                Picker("Тема", selection: $appearance) {
                                    Text("Системная").tag(0)
                                    Text("Светлая").tag(1)
                                    Text("Тёмная").tag(2)
                                }
                            }
                            Section("Конфиденциальность") {
                                NavigationLink("Шифрование диска") { CryptoPanel(client: client) }
                                Toggle("Блокировка приложения", isOn: Binding(get: { protect }, set: { enabled in
                                    if enabled { unlock(enable: true) } else { protect = false }
                                }))
                                if !authError.isEmpty { Text(authError).foregroundStyle(.red) }
                            }
                            LabeledContent("GramDrive", value: "1.9.4")
                        }.navigationTitle("Настройки")
                ))
                }
                if protect && (!unlocked || phase != .active) {
                    Color(uiColor: .systemBackground).ignoresSafeArea()
                    Button("Разблокировать", systemImage: "lock.fill") { unlock(enable: false) }
                        .buttonStyle(.borderedProminent)
                }
            }
            .onChange(of: phase, initial: true) { _, value in
                if value == .background { unlocked = false }
                sync.sceneChanged(value, accessible: !protect || unlocked)
            }
            .onChange(of: !protect || unlocked) { _, accessible in
                sync.sceneChanged(phase, accessible: accessible)
            }
            .onChange(of: charging) { _,_ in sync.preferencesChanged() }
            .onChange(of: consent) { _, _ in sync.preferencesChanged() }
            .onChange(of: automatic) { _, _ in sync.preferencesChanged() }
            .onChange(of: client.state) { _, state in
                if state == "authorizationStateReady" { sync.telegramReady() }
            }
            .preferredColorScheme(appearance == 0 ? nil : appearance == 1 ? .light : .dark)
            .tint(Color.coral)
        }
    }

    private func unlock(enable: Bool) {
        Task { @MainActor in
            do {
                let success = try await LAContext().evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "Доступ к GramDrive")
                unlocked = success
                if enable && success { protect = true }
                authError = ""
            } catch { authError = error.localizedDescription }
        }
    }
}

struct SignIn: View {
    @ObservedObject var client: TDClient
    @State private var value = ""
    @State private var apiID = ""
    @State private var busy = false
    private var step: String { String(client.state.dropFirst("authorizationStateWait".count)) }
    private var prompts: [String:String] {
        ["PhoneNumber":"Номер телефона с кодом страны", "Password":"Пароль двухэтапной проверки",
         "EmailAddress":"Почта", "EmailCode":"Код из письма", "Code":"Код Telegram"]
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Horizon()
                Text("GramDrive").font(.largeTitle.bold())
                Text("Подключите Telegram для доступа к дискам. Медиа и файлы iPhone доступны без входа.")
                    .foregroundStyle(.secondary)
                Group {
                    if step == "TdlibParameters" {
                        Link("Получить API ID и API Hash", destination: URL(string:"https://my.telegram.org/apps")!)
                        TextField("API ID", text: $apiID).keyboardType(.numberPad)
                        SecureField("API Hash", text: $value)
                    } else if let title = prompts[step] {
                        if step == "Password" {
                            SecureField(title, text: $value)
                            Text(client.hint).font(.footnote)
                        } else {
                            TextField(title, text: $value)
                                .keyboardType(step == "PhoneNumber" ? .phonePad : step == "EmailAddress" ? .emailAddress : .default)
                        }
                    } else if step == "OtherDeviceConfirmation" {
                        TelegramQR(link:client.hint)
                    } else if client.state == "starting" {
                        ProgressView()
                    } else {
                        Text("Завершите регистрацию в официальном приложении Telegram.")
                    }
                }.textFieldStyle(.roundedBorder).textInputAutocapitalization(.never).autocorrectionDisabled()
                if step == "PhoneNumber" {
                    Button("Войти по QR-коду",systemImage:"qrcode") {
                        Task {
                            busy = true
                            defer { busy = false }
                            do { _ = try await client.call(["@type":"requestQrCodeAuthentication","other_user_ids":[Int64]()]) }
                            catch { client.errorMessage = error.localizedDescription }
                        }
                    }.disabled(busy)
                }
                if !client.errorMessage.isEmpty { Text(client.errorMessage).foregroundStyle(.red) }
                if prompts[step] != nil || step == "TdlibParameters" {
                    Button { Task { await submit() } } label: {
                        Text(busy ? "Подключение…" : "Продолжить").frame(maxWidth: .infinity)
                    }.buttonStyle(.borderedProminent).controlSize(.large).disabled(busy || value.isEmpty)
                }
            }.padding(24)
        }.onChange(of: client.state) { _, _ in value = "" }
    }

    @MainActor private func submit() async {
        busy = true
        defer { busy = false }
        client.errorMessage = ""
        let request: [String:Any]
        switch step {
        case "TdlibParameters": await client.save(apiID: apiID, hash: value); return
        case "PhoneNumber": request = ["@type":"setAuthenticationPhoneNumber","phone_number":value]
        case "EmailAddress": request = ["@type":"setAuthenticationEmailAddress","email_address":value]
        case "EmailCode": request = ["@type":"checkAuthenticationEmailCode","code":["@type":"emailAddressAuthenticationCode","code":value]]
        case "Password": request = ["@type":"checkAuthenticationPassword","password":value]
        case "Code": request = ["@type":"checkAuthenticationCode","code":value]
        default: return
        }
        do { _ = try await client.call(request) } catch { client.errorMessage = error.localizedDescription }
    }
}

private struct TelegramQR: View {
    let link: String
    private var code: CGImage? {
        guard link.hasPrefix("tg://login?") else { return nil }
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(link.utf8)
        guard let output = filter.outputImage else { return nil }
        return CIContext().createCGImage(output,from:output.extent)
    }
    var body: some View {
        VStack {
            if let code {
                Image(decorative:code,scale:1).interpolation(.none).resizable().scaledToFit()
                    .frame(maxWidth:250).padding(24).background(Color.white)
            } else { ProgressView() }
            Text("На другом устройстве откройте Telegram → Настройки → Устройства и отсканируйте код. Не передавайте код другим людям.")
        }.frame(maxWidth:.infinity).privacySensitive()
    }
}
