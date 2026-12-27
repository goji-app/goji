import SwiftUI
import LocalAuthentication

@main @MainActor struct GramDriveApp: App {
    @StateObject private var client: TDClient
    private let sync: BackgroundSync
    @AppStorage("backup.auto") private var automatic = false
    @AppStorage("backup.backgroundConsent") private var consent = false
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
                            Section("РћС„РѕСЂРјР»РµРЅРёРµ") {
                                Picker("РўРµРјР°", selection: $appearance) {
                                    Text("РЎРёСЃС‚РµРјРЅР°СЏ").tag(0)
                                    Text("РЎРІРµС‚Р»Р°СЏ").tag(1)
                                    Text("РўС‘РјРЅР°СЏ").tag(2)
                                }
                            }
                            Section("РљРѕРЅС„РёРґРµРЅС†РёР°Р»СЊРЅРѕСЃС‚СЊ") {
                                NavigationLink("РЁРёС„СЂРѕРІР°РЅРёРµ РґРёСЃРєР°") { CryptoPanel(client: client) }
                                Toggle("Р‘Р»РѕРєРёСЂРѕРІРєР° РїСЂРёР»РѕР¶РµРЅРёСЏ", isOn: Binding(get: { protect }, set: { enabled in
                                    if enabled { unlock(enable: true) } else { protect = false }
                                }))
                                if !authError.isEmpty { Text(authError).foregroundStyle(.red) }
                            }
                            LabeledContent("GramDrive", value: "1.9.3")
                        }.navigationTitle("РќР°СЃС‚СЂРѕР№РєРё")
                ))
                }
                if protect && (!unlocked || phase != .active) {
                    Color(uiColor: .systemBackground).ignoresSafeArea()
                    Button("Р Р°Р·Р±Р»РѕРєРёСЂРѕРІР°С‚СЊ", systemImage: "lock.fill") { unlock(enable: false) }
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
                let success = try await LAContext().evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "Р”РѕСЃС‚СѓРї Рє GramDrive")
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
        ["PhoneNumber":"РќРѕРјРµСЂ С‚РµР»РµС„РѕРЅР° СЃ РєРѕРґРѕРј СЃС‚СЂР°РЅС‹", "Password":"РџР°СЂРѕР»СЊ РґРІСѓС…СЌС‚Р°РїРЅРѕР№ РїСЂРѕРІРµСЂРєРё",
         "EmailAddress":"РџРѕС‡С‚Р°", "EmailCode":"РљРѕРґ РёР· РїРёСЃСЊРјР°", "Code":"РљРѕРґ Telegram"]
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Horizon()
                Text("GramDrive").font(.largeTitle.bold())
                Text("РџРѕРґРєР»СЋС‡РёС‚Рµ Telegram РґР»СЏ РґРѕСЃС‚СѓРїР° Рє РґРёСЃРєР°Рј. РњРµРґРёР° Рё С„Р°Р№Р»С‹ iPhone РґРѕСЃС‚СѓРїРЅС‹ Р±РµР· РІС…РѕРґР°.")
                    .foregroundStyle(.secondary)
                Group {
                    if step == "TdlibParameters" {
                        Link("РџРѕР»СѓС‡РёС‚СЊ API ID Рё API Hash", destination: URL(string:"https://my.telegram.org/apps")!)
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
                        Text("Р—Р°РІРµСЂС€РёС‚Рµ СЂРµРіРёСЃС‚СЂР°С†РёСЋ РІ РѕС„РёС†РёР°Р»СЊРЅРѕРј РїСЂРёР»РѕР¶РµРЅРёРё Telegram.")
                    }
                }.textFieldStyle(.roundedBorder).textInputAutocapitalization(.never).autocorrectionDisabled()
                if !client.errorMessage.isEmpty { Text(client.errorMessage).foregroundStyle(.red) }
                if prompts[step] != nil || step == "TdlibParameters" {
                    Button { Task { await submit() } } label: {
                        Text(busy ? "РџРѕРґРєР»СЋС‡РµРЅРёРµвЂ¦" : "РџСЂРѕРґРѕР»Р¶РёС‚СЊ").frame(maxWidth: .infinity)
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
