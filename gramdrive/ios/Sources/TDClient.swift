import Foundation
import Security
import UIKit

@MainActor final class TDClient: ObservableObject {
    typealias JSON = [String: Any]
    let transfers = Transfers()
    @Published var state = "starting"
    @Published var errorMessage = ""
    @Published var hint = ""
    @Published var partProgress = ""
    var checkedProtection = Set<Int64>()
    private let id = td_create_client_id()
    private var waiting: [String: CheckedContinuation<JSON, Error>] = [:]
    private var resumeAfter = UserDefaults.standard.object(forKey: "telegram.resumeAfter") as? Date ?? .distantPast
    private var credentials: JSON?

    init() {
        _ = td_execute(#"{"@type":"setLogVerbosityLevel","new_verbosity_level":0}"#)
        var result: CFTypeRef?
        var query = keychain
        query[kSecReturnData as String] = true
        if SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
           let data = result as? Data {
            credentials = (try? JSONSerialization.jsonObject(with: data)) as? JSON
        }
        DispatchQueue.global(qos: .utility).async { [weak self] in
            while self != nil {
                guard let raw = td_receive(1) else { continue }
                let data = Data(bytes: raw, count: strlen(raw))
                DispatchQueue.main.async { self?.receive(data) }
            }
        }
        td_send(id, #"{"@type":"getAuthorizationState"}"#)
    }

    private var keychain: JSON {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "app.goji.gramdrive.telegram",
         kSecAttrAccount as String: "credentials"]
    }

    func call(_ request: JSON) async throws -> JSON {
        if state == "authorizationStateReady", resumeAfter > Date() {
            throw NSError(domain: "Telegram", code: 429, userInfo: [NSLocalizedDescriptionKey:
                "Telegram ограничил запросы до " + resumeAfter.formatted()])
        }
        var request = request
        let key = UUID().uuidString
        request["@extra"] = key
        let data = try JSONSerialization.data(withJSONObject: request)
        let json = String(decoding: data, as: UTF8.self)
        return try await withCheckedThrowingContinuation { continuation in
            waiting[key] = continuation
            td_send(id, json)
            DispatchQueue.main.asyncAfter(deadline: .now() + (request["@type"] as? String == "downloadFile" ? 7200 : 180)) { [weak self] in
                self?.waiting.removeValue(forKey: key)?.resume(throwing: URLError(.timedOut))
            }
        }
    }

    private func receive(_ data: Data) {
        guard let value = (try? JSONSerialization.jsonObject(with: data)) as? JSON else { return }
        let kind = value["@type"] as? String ?? ""
        if let key = value["@extra"] as? String, let continuation = waiting.removeValue(forKey: key) {
            if kind == "error" {
                if value["code"] as? Int == 429 {
                    let text = value["message"] as? String ?? ""
                    let delay = text.split(whereSeparator: { !$0.isNumber }).last.flatMap { Double($0) } ?? 60
                    resumeAfter = Date().addingTimeInterval(max(delay, 1))
                    UserDefaults.standard.set(resumeAfter, forKey: "telegram.resumeAfter")
                }
                continuation.resume(throwing: NSError(domain: "Telegram", code: value["code"] as? Int ?? 0,
                    userInfo: [NSLocalizedDescriptionKey: value["message"] as? String ?? "Ошибка Telegram"]))
            } else { continuation.resume(returning: value) }
            return
        }
        if kind == "updateFile" || kind == "updateConnectionState" { transfers.receive(value) }
        if kind.hasPrefix("update") { driveUpdate(value) }
        let auth = value["authorization_state"] as? JSON ?? value
        guard let next = auth["@type"] as? String, next.hasPrefix("authorizationState"), (next != state || next == "authorizationStateWaitOtherDeviceConfirmation") else { return }
        state = next
        hint = auth["password_hint"] as? String ?? auth["link"] as? String ?? ""
        errorMessage = ""
        if next == "authorizationStateWaitTdlibParameters", let credentials {
            Task { await configure(credentials) }
        }
    }

    func save(apiID: String, hash: String) async {
        guard let number = Int32(apiID), number > 0, hash.count == 32, hash.allSatisfy({ $0.isHexDigit }) else {
            errorMessage = "Проверьте API ID и API Hash"; return
        }
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            errorMessage = "Не удалось создать ключ"; return
        }
        let info: JSON = ["api_id": number, "api_hash": hash,
                          "database_encryption_key": credentials?["database_encryption_key"] as? String ?? Data(bytes).base64EncodedString()]
        guard let data = try? JSONSerialization.data(withJSONObject: info) else { return }
        let fields: JSON = [kSecValueData as String: data,
                            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        let status = SecItemUpdate(keychain as CFDictionary, fields as CFDictionary)
        guard status == errSecSuccess || (status == errSecItemNotFound &&
            SecItemAdd(keychain.merging(fields) { _, b in b } as CFDictionary, nil) == errSecSuccess) else {
            errorMessage = "Не удалось сохранить данные в Связке ключей"; return
        }
        credentials = info
        await configure(info)
    }

    private func configure(_ info: JSON) async {
        do {
            var dir = URL.applicationSupportDirectory.appending(path: "Telegram", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            var flags = URLResourceValues()
            flags.isExcludedFromBackup = true
            try dir.setResourceValues(flags)
            var request: JSON = ["@type":"setTdlibParameters", "database_directory":dir.path,
                "files_directory":dir.appending(path:"media").path, "use_file_database":true,
                "use_chat_info_database":true, "use_message_database":true, "use_secret_chats":false,
                "use_test_dc":false, "system_language_code":"ru", "device_model":"iPhone",
                "system_version":UIDevice.current.systemVersion, "application_version":"1.9.4"]
            request.merge(info) { _, b in b }
            _ = try await call(request)
        } catch { errorMessage = error.localizedDescription }
    }
}
