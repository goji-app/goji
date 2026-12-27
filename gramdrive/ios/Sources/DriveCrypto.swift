import SwiftUI
import CryptoKit
import Security
import UniformTypeIdentifiers

enum DriveCrypto {
    private static let service = "app.goji.gramdrive.file-key"
    static let previews = FileManager.default.temporaryDirectory.appendingPathComponent("DriveCryptoPreviews")
    fileprivate static func preference(_ chat: Int64) -> String { "GramDrive.encryption.\(chat)" }

    private static func query(_ chat: Int64, own: Bool) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: service,
         kSecAttrAccount: own ? "drive-\(chat)" : "shared"]
    }

    fileprivate static func key(_ chat: Int64, own: Bool) throws -> SymmetricKey {
        var q = query(chat, own: own)
        q[kSecReturnData] = true
        var item: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data, data.count == 32 else {
            throw CryptoFailure("Ключ недоступен. Разблокируйте iPhone или восстановите резервную копию ключа.")
        }
        return SymmetricKey(data: data)
    }

    fileprivate static func store(_ key: SymmetricKey, chat: Int64, own: Bool) throws {
        var q = query(chat, own: own)
        q[kSecAttrAccessible] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        q[kSecValueData] = key.withUnsafeBytes { Data($0) }
        let status = SecItemAdd(q as CFDictionary, nil)
        if status == errSecDuplicateItem {
            guard try self.key(chat, own: own) == key else {
                throw CryptoFailure("На iPhone уже сохранён другой ключ. Он оставлен без изменений.")
            }
        } else if status != errSecSuccess { throw CryptoFailure("Не удалось сохранить ключ в связке ключей.") }
        UserDefaults.standard.set(own ? "tdk1:" : "tde1:", forKey: preference(chat))
    }

    static func decode(_ caption: String, chat: Int64) throws -> [String: Any] {
        let data: Data
        if caption.hasPrefix("td1:") {
            data = Data(caption.dropFirst(4).utf8)
        } else if caption.hasPrefix("tdk1:") || caption.hasPrefix("tde1:") {
            let k = try key(chat, own: caption.hasPrefix("tdk1:"))
            data = try DriveFormat.decodePayload(String(caption.dropFirst(5)), key: k)
        } else { throw CryptoFailure() }
        guard let result = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw CryptoFailure() }
        return result
    }

    static func encode(_ manifest: [String: Any], like caption: String, chat: Int64) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: manifest, options: [.withoutEscapingSlashes])
        if caption.hasPrefix("td1:") { return "td1:" + String(decoding: data, as: UTF8.self) }
        let own = caption.hasPrefix("tdk1:")
        guard own || caption.hasPrefix("tde1:") else { throw CryptoFailure() }
        let encoded = try DriveFormat.encodePayload(data, key: key(chat, own: own))
        return (own ? "tdk1:" : "tde1:") + encoded
    }

    static func mode(_ chat: Int64) -> String {
        UserDefaults.standard.string(forKey: preference(chat)) ?? "td1:"
    }

    static func prepare(_ source: URL, manifest: [String: Any], chat: Int64) async throws -> (url: URL, caption: String) {
        let prefix = UserDefaults.standard.string(forKey: preference(chat)) ?? "td1:"
        var metadata = manifest
        let encrypted = prefix != "td1:"
        metadata["e"] = encrypted
        let caption = try encode(metadata, like: prefix, chat: chat)
        guard encrypted else { return (source, caption) }
        let k = try key(chat, own: prefix == "tdk1:")
        let target = source.deletingLastPathComponent().appendingPathComponent(UUID().uuidString + ".bin")
        try await process(source, target, key: k, encrypt: true)
        return (target, caption)
    }

    private static func process(_ source: URL, _ destination: URL, key: SymmetricKey, encrypt: Bool) async throws {
        let work = Task.detached(priority: .userInitiated) {
            try DriveFormat.transform(source, to: destination, key: key, encrypt: encrypt)
        }
        try await withTaskCancellationHandler(operation: { try await work.value }, onCancel: { work.cancel() })
    }

    static func open(_ source: URL, name: String, caption: String, chat: Int64) async throws -> URL {
        guard caption.hasPrefix("tdk1:") || caption.hasPrefix("tde1:") else { return source }
        let k = try key(chat, own: caption.hasPrefix("tdk1:"))
        let dir = previews.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let leaf = (name as NSString).lastPathComponent
        guard !["", "/", ".", ".."].contains(leaf), !leaf.utf8.contains(0) else { throw CryptoFailure() }
        let target = dir.appendingPathComponent(leaf)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        do {
            try await process(source, target, key: k, encrypt: false)
            return target
        } catch {
            cleanup(target)
            throw error
        }
    }

    static func cleanup(_ url: URL) {
        let dir = url.standardizedFileURL.deletingLastPathComponent()
        guard UUID(uuidString: dir.lastPathComponent) != nil,
              dir.deletingLastPathComponent().path == previews.standardizedFileURL.path else { return }
        try? FileManager.default.removeItem(at: dir)
    }
}

private struct KeyDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.data] }
    let bytes: Data
    init(_ data: Data) { bytes = data }
    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw CryptoFailure() }
        bytes = data
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: bytes)
    }
}

struct DriveCryptoSettings: View {
    let chat: Int64
    var backup: (() async throws -> URL)? = nil
    var allowCreation = false
    @State private var newPassword = ""
    @State private var repeated = ""
    @State private var exporting = false
    @State private var newKey: SymmetricKey?
    @State private var document: KeyDocument?
    @State private var exportName = ""
    @State private var imported: DriveFormat.Backup?
    @State private var importing = false
    @State private var password = ""
    @State private var message = ""
    @State private var busy = false
    @State private var mode = ""
    @State private var disable = false

    var body: some View {
        Form {
            Section("Новые загрузки") {
                Text(mode == "tdk1:" ? "Ключ этого диска" : mode == "tde1:" ? "Общий ключ" : "Без дополнительного шифрования")
                if mode != "td1:" {
                    Button("Выключить шифрование", role: .destructive) { disable = true }
                }
                if mode != "tdk1:", (try? DriveCrypto.key(chat, own: true)) != nil {
                    Button("Использовать ключ диска") { setMode("tdk1:") }
                }
                if mode != "tde1:", (try? DriveCrypto.key(chat, own: false)) != nil {
                    Button("Использовать общий ключ") { setMode("tde1:") }
                }
            }
            Section {
                if let backup {
                    Button("Получить копию из Telegram") {
                        Task { await load { try await backup() } }
                    }
                }
                Button("Выбрать файл teledrive.keybackup") { importing = true }
            } header: { Text("Восстановление из Android") } footer: { Text("Восстановление включает шифрование новых файлов на этом диске. Ранее загруженные файлы не изменятся.") }
            if let imported {
                Section {
                    Text(imported.own ? "Ключ одного диска" : "Общий ключ дисков")
                    if !imported.hint.isEmpty { Text("Подсказка из файла — " + imported.hint) }
                    SecureField("Пароль резервной копии", text: $password)
                        .textContentType(.password)
                    Button("Восстановить и включить") { Task { await restore(imported) } }
                        .disabled(password.isEmpty)
                } footer: {
                    Text("Используйте копию из доверенного источника. Ключ сохранится в связке ключей этого iPhone.")
                }
            }
            if allowCreation && imported == nil && mode == "td1:" && (try? DriveCrypto.key(chat, own: true)) == nil {
                Section {
                    SecureField("Не менее 12 символов", text: $newPassword)
                        .textContentType(.newPassword)
                    SecureField("Повторите пароль", text: $repeated)
                        .textContentType(.newPassword)
                    Button("Создать и сохранить копию") { Task { await create() } }
                        .disabled(newPassword.count < 12 || newPassword != repeated)
                } header: { Text("Новый ключ диска") } footer: {
                    Text("Сохраните файл в надёжном месте, а пароль отдельно. Без них восстановить доступ на другом устройстве не получится. Шифрование включится после сохранения копии.")
                }
            }
            if busy { ProgressView() }
            if !message.isEmpty { Text(message).font(.callout) }
        }
        .navigationTitle("Шифрование")
        .disabled(busy)
        .onAppear { mode = UserDefaults.standard.string(forKey: DriveCrypto.preference(chat)) ?? "td1:" }
        .onDisappear { password = ""; newPassword = ""; repeated = "" }
        .fileExporter(isPresented: $exporting, document: document, contentType: .data, defaultFilename: exportName) { result in
            defer { newKey = nil; document = nil }
            do {
                _ = try result.get()
                guard allowCreation, let key = newKey else { throw CryptoFailure("Создание ключа отменено.") }
                try DriveCrypto.store(key, chat: chat, own: true)
                mode = "tdk1:"
                message = "Копия сохранена. Шифрование новых файлов включено."
            } catch { message = error.localizedDescription }
        }
        .confirmationDialog("Новые файлы будут доступны в Telegram без дополнительного шифрования.", isPresented: $disable, titleVisibility: .visible) {
            Button("Выключить", role: .destructive) { setMode("td1:") }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.data]) { result in
            Task { await load { try result.get() } }
        }
    }

    @MainActor private func create() async {
        guard allowCreation, newPassword.count >= 12, repeated == newPassword, !busy,
              (try? DriveCrypto.key(chat, own: true)) == nil else { return }
        let secret = newPassword
        newPassword = ""
        repeated = ""
        message = ""
        busy = true
        defer { busy = false }
        do {
            let fresh = SymmetricKey(size: .bits256)
            let data = try await Task.detached(priority: .userInitiated) {
                try DriveFormat.Backup.exportOwn(fresh, password: secret)
            }.value
            newKey = fresh
            document = KeyDocument(data)
            exportName = "GramDrive-\(UUID().uuidString).keybackup"
            exporting = true
        } catch { message = error.localizedDescription }
    }

    private func setMode(_ prefix: String) {
        UserDefaults.standard.set(prefix, forKey: DriveCrypto.preference(chat))
        mode = prefix
        message = ""
    }

    @MainActor private func load(_ get: () async throws -> URL) async {
        busy = true
        imported = nil
        password = ""
        message = ""
        defer { busy = false }
        do {
            let url = try await get()
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let file = try FileHandle(forReadingFrom: url)
            defer { try? file.close() }
            let data = try file.read(upToCount: 601) ?? Data()
            imported = try DriveFormat.Backup(data)
        } catch { message = error.localizedDescription }
    }

    @MainActor private func restore(_ item: DriveFormat.Backup) async {
        let secret = password
        password = ""
        busy = true
        message = ""
        defer { busy = false }
        do {
            let key = try await Task.detached(priority: .userInitiated) { try item.recover(secret) }.value
            try DriveCrypto.store(key, chat: chat, own: item.own)
            mode = item.own ? "tdk1:" : "tde1:"
            imported = nil
            message = "Ключ восстановлен. Обновите список файлов."
        } catch { message = error.localizedDescription }
    }
}
