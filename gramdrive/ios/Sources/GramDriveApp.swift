import SwiftUI
import LocalAuthentication

@main struct GramDriveApp: App {
    @StateObject private var client = TDClient()
    @AppStorage("appearance") private var appearance = 0
    @AppStorage("protect") private var protect = false
    @Environment(\.scenePhase) private var phase
    @State private var unlocked = false
    @State private var tab = 0
    @State private var authError = ""

    var body: some Scene {
        WindowGroup {
            ZStack {
                TabView(selection: $tab) {
                    NavigationStack {
                        if client.state == "authorizationStateReady" {
                            Drives(client: client)
                        } else { SignIn(client: client) }
                    }.tag(0).tabItem { Label("Диски", systemImage: "externaldrive.fill") }
                    NavigationStack {
                        DeviceGallery(sendToTelegram: { url, album in
                            guard client.state == "authorizationStateReady" else {
                                throw NSError(domain:"GramDrive", code:1, userInfo:[NSLocalizedDescriptionKey:"Сначала войдите в Telegram на вкладке «Диски»"])
                            }
                            try await client.uploadPhoto(url, album: album)
                        })
                    }.tag(1).tabItem { Label("Медиа", systemImage: "photo.stack.fill") }
                    NavigationStack { LocalFiles() }
                        .tag(2).tabItem { Label("Файлы", systemImage: "folder.fill") }
                    NavigationStack {
                        Form {
                            Section("Оформление") {
                                Picker("Тема", selection: $appearance) {
                                    Text("Системная").tag(0)
                                    Text("Светлая").tag(1)
                                    Text("Тёмная").tag(2)
                                }
                            }
                            Section("Конфиденциальность") {
                                Toggle("Блокировка приложения", isOn: Binding(get: { protect }, set: { enabled in
                                    if enabled { unlock(enable: true) } else { protect = false }
                                }))
                                if !authError.isEmpty { Text(authError).foregroundStyle(.red) }
                            }
                            Section("Telegram") {
                                Button(client.state == "authorizationStateReady" ? "Открыть диски" : "Подключить аккаунт") { tab = 0 }
                            }
                            LabeledContent("GramDrive", value: "1.9.0")
                        }.navigationTitle("Настройки")
                    }.tag(3).tabItem { Label("Настройки", systemImage: "gearshape.fill") }
                }
                .disabled(protect && !unlocked)
                .accessibilityHidden(protect && !unlocked)
                if protect && (!unlocked || phase != .active) {
                    Color(uiColor: .systemBackground).ignoresSafeArea()
                    Button("Разблокировать", systemImage: "lock.fill") { unlock(enable: false) }
                        .buttonStyle(.borderedProminent)
                }
            }
            .onChange(of: phase) { _, value in if value == .background { unlocked = false } }
            .preferredColorScheme(appearance == 0 ? nil : appearance == 1 ? .light : .dark)
            .tint(Color(red: 0.81, green: 0.27, blue: 0.2))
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

private struct SignIn: View {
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
                ZStack(alignment: .bottomLeading) {
                    LinearGradient(colors: [.orange, .pink, .indigo], startPoint: .topTrailing, endPoint: .bottomLeading)
                    Image("GramMark").resizable().scaledToFit().frame(width: 94).padding(20)
                }.frame(height: 190).clipShape(RoundedRectangle(cornerRadius: 32))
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
                    } else if client.state == "starting" {
                        ProgressView()
                    } else {
                        Text("Завершите регистрацию в официальном приложении Telegram.")
                    }
                }.textFieldStyle(.roundedBorder).textInputAutocapitalization(.never).autocorrectionDisabled()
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
