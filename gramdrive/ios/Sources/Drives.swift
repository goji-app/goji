import SwiftUI
import QuickLook
import UniformTypeIdentifiers

private typealias TDObject = [String: Any]
private extension Dictionary where Key == String, Value == Any {
    func obj(_ key: String) -> TDObject { self[key] as? TDObject ?? [:] }
    func items(_ key: String) -> [TDObject] { self[key] as? [TDObject] ?? [] }
    func str(_ key: String) -> String { self[key] as? String ?? "" }
    func num(_ key: String) -> Int64 { (self[key] as? NSNumber)?.int64Value ?? Int64(str(key)) ?? 0 }
    func flag(_ key: String) -> Bool { self[key] as? Bool == true }
}

private struct DriveFailure: LocalizedError {
    let errorDescription: String?
    init(_ text: String) { errorDescription = text }
}

private let driveKey = "GramDrive.selectedForum"
private let marker = "#teledrive-storage"
private let sections = ["Фото", "Видео", "Файлы"]

private struct Drive: Identifiable {
    let id: Int64
    let name: String
    let legacy: Bool
}

private struct DriveTopic: Identifiable {
    let id: Int64
    let name: String
    let closed: Bool
    init(_ info: TDObject) {
        id = info.num("forum_topic_id")
        name = info.str("name")
        closed = info.flag("is_closed")
    }
    var symbol: String {
        switch name {
        case "Фото": return "photo.stack"
        case "Видео": return "video"
        case "Файлы": return "doc.on.doc"
        default: return "folder"
        }
    }
}

private struct DriveEntry: Identifiable {
    let id: Int64
    let fileID: Int64
    let name: String
    let bytes: Int64
    let symbol: String

    init?(_ message: TDObject) {
        let content = message.obj("content")
        guard message.flag("can_be_saved"), !content.flag("is_secret"),
              message.obj("sending_state").isEmpty, message.obj("self_destruct_type").isEmpty else { return nil }
        id = message.num("id")
        let file: TDObject
        switch content.str("@type") {
        case "messageDocument", "messageVideo", "messageAudio":
            let key = content.str("@type").dropFirst(7).lowercased()
            let media = content.obj(key)
            file = media.obj(key)
            let title = media.str("file_name")
            guard !["teledrive.folders.json", "teledrive.keybackup"].contains(title) else { return nil }
            name = title.isEmpty ? "Файл №\(message.num("id"))" : title
            symbol = key == "video" ? "film" : key == "audio" ? "music.note" :
                (media.str("mime_type").hasPrefix("image/") ? "photo" : "doc")
        case "messagePhoto":
            guard let size = content.obj("photo").items("sizes").max(by: {
                $0.num("width") * $0.num("height") < $1.num("width") * $1.num("height")
            }) else { return nil }
            file = size.obj("photo")
            name = "Фото №\(message.num("id")).jpg"
            symbol = "photo"
        default: return nil
        }
        fileID = file.num("id")
        bytes = max(file.num("size"), file.num("expected_size"))
        guard fileID != 0 else { return nil }
    }
}

// TDLib returns a temporary message before the upload finishes. Keep the staged input until
// the matching terminal update, including when that update arrives before sendMessage returns.
@MainActor private final class DriveTransfer {
    static let shared = DriveTransfer()
    var chat: Int64?
    var outcomes: [Int64: Result<Void, Error>] = [:]
    var temporaryID: Int64?
    var staged: URL?

    func reset() {
        if let staged { try? FileManager.default.removeItem(at: staged.deletingLastPathComponent()) }
        chat = nil
        staged = nil
        temporaryID = nil
        outcomes.removeAll()
    }
}

@MainActor extension TDClient {
    func driveUpdate(_ update: [String: Any]) {
        let transfer = DriveTransfer.shared
        guard let chat = transfer.chat else { return }
        let kind = update.str("@type")
        guard ["updateMessageSendFailed", "updateMessageSendSucceeded"].contains(kind),
              update.obj("message").num("chat_id") == chat else { return }
        let id = update.num("old_message_id")
        guard transfer.temporaryID == nil || transfer.temporaryID == id else { return }
        transfer.outcomes[id] = kind == "updateMessageSendSucceeded"
            ? .success(Void()) : .failure(DriveFailure("Отправка не удалась. " + update.obj("error").str("message")))
    }

    fileprivate func driveInfo(_ id: Int64, writing: Bool = false) async throws -> Drive? {
        let chat = try await call(["@type": "getChat", "chat_id": id])
        let type = chat.obj("type")
        let title = chat.str("title")
        guard type.str("@type") == "chatTypeSupergroup",
              let prefix = ["GramDrive", "TeleDrive"].first(where: { title == $0 || title.hasPrefix($0 + " ") })
        else { return nil }
        let group = type.num("supergroup_id")
        let data = try await call(["@type": "getSupergroup", "supergroup_id": group])
        let legacy = type.flag("is_channel")
        guard data.obj("status").str("@type") == "chatMemberStatusCreator",
              (data.obj("usernames")["active_usernames"] as? [String] ?? []).isEmpty,
              !data.flag("has_location"), (legacy || data.flag("is_forum")) else { return nil }
        let info = try await call(["@type": "getSupergroupFullInfo", "supergroup_id": group])
        guard info.str("description").contains(marker) else { return nil }
        if writing && (legacy || info.num("member_count") != 1) {
            throw DriveFailure("Для загрузки выберите личную группу без других участников.")
        }
        let label = title.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces)
        return Drive(id: id, name: label.isEmpty ? title : label, legacy: legacy)
    }

    fileprivate func findDrives() async throws -> [Drive] {
        var found: [Drive] = []
        var seen = Set<Int64>()
        for prefix in ["GramDrive", "TeleDrive"] {
            let page = try await call(["@type": "searchChatsOnServer", "query": prefix, "limit": 100])
            for number in page["chat_ids"] as? [NSNumber] ?? [] {
                let id = number.int64Value
                if seen.insert(id).inserted, let drive = try await driveInfo(id) { found.append(drive) }
            }
        }
        return found
    }

    fileprivate func createDrive(_ label: String) async throws -> Drive {
        let name = label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard name.utf16.count <= 110 else { throw DriveFailure("Сократите название до 110 символов.") }
        let title = name.isEmpty ? "GramDrive" : "GramDrive " + name

        let basic = try await call(["@type": "createNewBasicGroupChat", "title": title,
                                    "user_ids": [Int64](), "message_auto_delete_time": 0])
        let chat = try await call(["@type": "upgradeBasicGroupChatToSupergroupChat", "chat_id": basic.num("chat_id")])
        let id = chat.num("id")
        let group = chat.obj("type").num("supergroup_id")
        guard group > 0, !chat.obj("type").flag("is_channel") else { throw DriveFailure("Группа недоступна.") }
        _ = try await call(["@type": "toggleSupergroupIsForum", "supergroup_id": group, "is_forum": true,
                            "has_forum_tabs": true, "has_forum_sidebar": false])
        _ = try await call(["@type": "setChatDescription", "chat_id": id, "description": marker])
        guard let drive = try await driveInfo(id, writing: true) else {
            throw DriveFailure("Группа создана. Обновите список дисков для проверки.")
        }
        UserDefaults.standard.set(id, forKey: driveKey)
        for section in sections { _ = try await addTopic(id, section) }
        return drive
    }

    private func addTopic(_ chat: Int64, _ name: String) async throws -> DriveTopic {
        guard name.utf16.count <= 128 else { throw DriveFailure("Слишком длинное название альбома.") }
        let icon: TDObject = ["@type": "forumTopicIcon", "color": 0x6FB9F0, "custom_emoji_id": "0"]
        let result = try await call(["@type": "createForumTopic", "chat_id": chat, "name": name,
                                     "is_name_implicit": false, "icon": icon])
        return DriveTopic(result)
    }

    fileprivate func driveTopics(_ chat: Int64) async throws -> [DriveTopic] {
        var list: [DriveTopic] = []
        var ids = Set<Int64>()
        var request: TDObject = ["@type": "getForumTopics", "chat_id": chat, "query": "", "limit": 100]
        var offsets = Set<Int64>()
        while true {
            let page = try await call(request)
            for item in page.items("topics") {
                let info = item.obj("info")
                let topic = DriveTopic(info)
                if !info.flag("is_general"), topic.id > 0, ids.insert(topic.id).inserted { list.append(topic) }
            }
            let next = page.num("next_offset_forum_topic_id")
            guard next != 0, offsets.insert(next).inserted else { break }
            request["offset_forum_topic_id"] = next
            request["offset_message_id"] = page.num("next_offset_message_id")
            request["offset_date"] = page.num("next_offset_date")
        }
        return list
    }

    func uploadPhoto(_ url: URL, album: String) async throws {
        let chat = Int64(UserDefaults.standard.integer(forKey: driveKey))
        guard chat != 0 else { throw DriveFailure("Сначала выберите диск во вкладке «Диски».") }
        let label = album.trimmingCharacters(in: .whitespacesAndNewlines)
        try await sendDriveFile(url, chat: chat, album: label.isEmpty ? "Фото" : "📁 " + label)
    }

    fileprivate func sendDriveFile(_ url: URL, chat: Int64, topic: DriveTopic? = nil, album: String = "") async throws {
        let transfer = DriveTransfer.shared
        guard transfer.chat == nil else { throw DriveFailure("Дождитесь окончания предыдущей загрузки.") }
        transfer.chat = chat
        defer { transfer.reset() }
        guard try await driveInfo(chat, writing: true) != nil else { throw DriveFailure("Диск не найден.") }
        let target: DriveTopic
        if let topic { target = topic }
        else if let match = try await driveTopics(chat).first(where: { $0.name == album }) { target = match }
        else { target = try await addTopic(chat, album) }
        guard target.id > 0, !target.closed else { throw DriveFailure("Эта тема закрыта.") }

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let copy = dir.appendingPathComponent(url.lastPathComponent)
        transfer.staged = copy
        try await Task.detached(priority: .userInitiated) {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
            try FileManager.default.copyItem(at: url, to: copy)
        }.value
        try Task.checkCancellation()
        let input: TDObject = ["@type": "inputFileLocal", "path": copy.path]
        let document: TDObject = ["@type": "inputDocument", "document": input, "disable_content_type_detection": true]
        let content: TDObject = ["@type": "inputMessageDocument", "document": document]
        let destination: TDObject = ["@type": "messageTopicForum", "forum_topic_id": target.id]
        let message = try await call(["@type": "sendMessage", "chat_id": chat, "topic_id": destination,
                                      "input_message_content": content])
        let state = message.obj("sending_state")
        if state.isEmpty { return }
        guard state.str("@type") == "messageSendingStatePending" else { throw DriveFailure("Ошибка отправки.") }
        let id = message.num("id")
        transfer.temporaryID = id
        for _ in 0..<7200 {
            if let result = transfer.outcomes[id] { return try result.get() }
            do { try await Task.sleep(for: .milliseconds(250)) }
            catch { transfer.staged = nil; throw error }
        }
        transfer.staged = nil
        throw DriveFailure("Telegram ещё не подтвердил загрузку. Проверьте тему перед повторной отправкой.")
    }
}

struct Drives: View {
    let client: TDClient
    @AppStorage(driveKey) private var selected = 0
    @State private var drives: [Drive] = []
    @State private var busy = false
    @State private var adding = false
    @State private var label = ""
    @State private var error = ""

    var body: some View {
        List {
            Button { label = ""; adding = true } label: {
                HStack(spacing: 16) {
                    Image(systemName: "externaldrive.badge.plus")
                        .font(.largeTitle).symbolRenderingMode(.hierarchical)
                    VStack(alignment: .leading, spacing: 5) {
                        Text("Создать диск").font(.title3.bold())
                        Text("Личная группа в Telegram с темами для фото, видео и файлов.")
                            .font(.subheadline).opacity(0.85)
                    }
                    Spacer()
                }
                .foregroundStyle(.white).padding(20).frame(maxWidth: .infinity)
                .background(LinearGradient(colors: [.indigo, Color(red: 0.06, green: 0.39, blue: 0.51)],
                                           startPoint: .topLeading, endPoint: .bottomTrailing))
            }
            .listRowInsets(EdgeInsets()).disabled(busy)
            if busy { ProgressView("Обновление дисков") }
            if !error.isEmpty { Text(error).font(.callout).foregroundStyle(.red) }
            if drives.isEmpty && !busy {
                ContentUnavailableView("Диски не найдены", systemImage: "externaldrive",
                                       description: Text("Потяните вниз, чтобы снова проверить Telegram."))
            }
            if !drives.isEmpty {
                Section {
                    ForEach(drives) { drive in
                        NavigationLink {
                            if drive.legacy {
                                DriveFiles(client: client, drive: drive, topic: nil)
                            } else {
                                DriveAlbums(client: client, drive: drive)
                            }
                        } label: {
                            HStack(spacing: 13) {
                                Image(systemName: drive.legacy ? "archivebox" : "externaldrive.fill")
                                    .font(.title2).foregroundStyle(.tint)
                                VStack(alignment: .leading) {
                                    Text(drive.name).font(.headline)
                                    if drive.legacy {
                                        Text("Канал · Только чтение").font(.caption).foregroundStyle(.secondary)
                                    } else if selected == Int(drive.id) {
                                        Label("Для загрузки медиа", systemImage: "checkmark.circle.fill")
                                            .font(.caption).foregroundStyle(.teal)
                                    }
                                }
                            }.padding(.vertical, 6)
                        }
                    }
                } header: { Text("В Telegram") }
            }
        }
        .navigationTitle("Диски")
        .task { if drives.isEmpty { await reload() } }
        .refreshable { await reload() }
        .alert("Новый диск", isPresented: $adding) {
            TextField("Название", text: $label)
            Button("Отмена", role: .cancel) {}
            Button("Создать") { Task { await reload(create: label) } }
        } message: { Text("В Telegram появится закрытая группа GramDrive. Загруженные файлы будут доступны в ней без дополнительного шифрования.") }
    }

    @MainActor private func reload(create: String? = nil) async {
        guard !busy else { return }
        busy = true
        error = ""
        defer { busy = false }
        do {
            if let create {
                let drive = try await client.createDrive(create)
                drives.insert(drive, at: 0)
            } else {
                drives = try await client.findDrives()
            }
        } catch { self.error = error.localizedDescription }
    }
}

private struct DriveAlbums: View {
    let client: TDClient
    let drive: Drive
    @AppStorage(driveKey) private var selected = 0
    @State private var topics: [DriveTopic] = []
    @State private var busy = false
    @State private var error = ""

    var body: some View {
        List {
            if selected == Int(drive.id) {
                Label("Сюда отправляются фото из «Медиа»", systemImage: "checkmark.circle.fill")
                    .font(.subheadline).foregroundStyle(.teal)
            } else {
                Button { selected = Int(drive.id) } label: {
                    Label("Выбрать для загрузки медиа", systemImage: "photo.badge.checkmark")
                }
            }
            if busy { ProgressView() }
            if !error.isEmpty { Text(error).foregroundStyle(.red) }
            Section("Темы") {
                ForEach(topics) { item in
                    NavigationLink {
                        DriveFiles(client: client, drive: drive, topic: item)
                    } label: {
                        Label(item.name, systemImage: item.closed ? "lock" : item.symbol)
                            .padding(.vertical, 5)
                    }
                }
                if !busy && topics.isEmpty { Text("В группе пока нет тем.").foregroundStyle(.secondary) }
            }
        }
        .navigationTitle(drive.name)
        .task { await load() }
        .refreshable { await load() }
    }

    @MainActor private func load() async {
        guard !busy else { return }
        busy = true
        error = ""
        defer { busy = false }
        do { topics = try await client.driveTopics(drive.id) }
        catch { self.error = error.localizedDescription }
    }
}

private struct DriveFiles: View {
    let client: TDClient
    let drive: Drive
    let topic: DriveTopic?
    @State private var files: [DriveEntry] = []
    @State private var cursor: Int64 = 0
    @State private var operation = ""
    @State private var error = ""
    @State private var preview: URL?
    @State private var importing = false

    var body: some View {
        List {
            if !operation.isEmpty { ProgressView(operation) }
            if !error.isEmpty { Text(error).foregroundStyle(.red) }
            if files.isEmpty && operation.isEmpty && error.isEmpty {
                ContentUnavailableView("Файлов пока нет", systemImage: "folder")
            }
            ForEach(files) { file in
                Button { Task { await open(file) } } label: {
                    HStack(spacing: 14) {
                        Image(systemName: file.symbol).font(.title2).frame(width: 32)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(file.name).lineLimit(2).foregroundStyle(.primary)
                            Text(ByteCountFormatter.string(fromByteCount: file.bytes, countStyle: .file))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: "arrow.down.circle")
                    }.padding(.vertical, 5)
                }
                .disabled(!operation.isEmpty)
            }
            if cursor != 0 {
                Button("Показать ещё") { Task { await load(older: true) } }.disabled(!operation.isEmpty)
            }
        }
        .navigationTitle(topic?.name ?? drive.name)
        .toolbar {
            if let topic, !topic.closed {
                Button("Загрузить", systemImage: "square.and.arrow.up") { importing = true }
                    .disabled(!operation.isEmpty)
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.data]) { result in
            guard let topic else { return }
            switch result {
            case .success(let url): Task { await upload(url, to: topic) }
            case .failure(let failure): error = failure.localizedDescription
            }
        }
        .quickLookPreview($preview)
        .task { await load() }
        .refreshable { await load() }
    }

    @MainActor private func load(older: Bool = false) async {
        guard operation.isEmpty else { return }
        operation = "Читаем файлы"
        error = ""
        defer { operation = "" }
        do {
            let from = older ? cursor : 0
            var request: TDObject = ["@type": "getChatHistory", "chat_id": drive.id,
                                     "from_message_id": from, "offset": 0, "limit": 50]
            if let topic {
                request["@type"] = "getForumTopicHistory"
                request["forum_topic_id"] = topic.id
            }
            let messages = try await client.call(request).items("messages")
            let next = messages.last?.num("id") ?? 0
            cursor = next == from ? 0 : next
            var ids = older ? Set(files.map(\.id)) : Set<Int64>()
            let page = messages.compactMap(DriveEntry.init).filter { ids.insert($0.id).inserted }
            files = older ? files + page : page
        } catch { self.error = error.localizedDescription }
    }

    @MainActor private func upload(_ url: URL, to topic: DriveTopic) async {
        guard operation.isEmpty else { return }
        operation = "Отправляем в Telegram"
        error = ""
        do {
            try await client.sendDriveFile(url, chat: drive.id, topic: topic)
            operation = ""
            await load()
        } catch {
            operation = ""
            self.error = error.localizedDescription
        }
    }

    @MainActor private func open(_ item: DriveEntry) async {
        guard operation.isEmpty else { return }
        operation = "Скачиваем файл"
        error = ""
        defer { operation = "" }
        do {
            let file = try await client.call(["@type": "downloadFile", "file_id": item.fileID, "priority": 16,
                                              "offset": 0, "limit": 0, "synchronous": true])
            let local = file.obj("local")
            let path = local.str("path")
            guard local.flag("is_downloading_completed"), !path.isEmpty, FileManager.default.fileExists(atPath: path)
            else { throw DriveFailure("Не удалось скачать файл.") }
            preview = URL(fileURLWithPath: path)
        } catch { self.error = error.localizedDescription }
    }
}
