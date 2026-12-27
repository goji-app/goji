import SwiftUI
import CryptoKit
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
    let thumbnail: Int64
    let mini: Data?

    let originalCaption: String
    let chatID: Int64
    let partCount: Int64
    let fileKey: String
    let hidden: Bool
    let archived: Bool
    let favorite: Bool
    let trashed: Int64

    init?(_ message: TDObject, trash: Bool = false, section: String = "") {
        let content = message.obj("content")
        guard message.flag("can_be_saved"), !content.flag("is_secret"),
              message.obj("sending_state").isEmpty, message.obj("self_destruct_type").isEmpty else { return nil }
        let caption = content.obj("caption").str("text")
        originalCaption = caption
        chatID = message.num("chat_id")
        var manifest = TDObject()
        if ["td1:", "tde1:", "tdk1:"].contains(where: { caption.hasPrefix($0) }) {
            guard let metadata = try? DriveCrypto.decode(caption, chat: chatID),
                  metadata.num("pi") == 0 else { return nil }
            manifest = metadata
        }
        partCount = manifest.num("pc")
        fileKey = manifest.str("id")
        hidden = manifest.flag("hd")
        archived = manifest.flag("ar")
        favorite = manifest.flag("fv")
        trashed = manifest.num("tr")
        guard CollectionRules.visible(hidden:hidden, archived:archived, trashed:trashed > 0,
            favorite:favorite, section:trash ? "trash" : section) else { return nil }
        id = message.num("id")
        let file: TDObject
        switch content.str("@type") {
        case "messageDocument", "messageVideo", "messageAudio":
            let key = content.str("@type").dropFirst(7).lowercased()
            let media = content.obj(key)
            file = media.obj(key)
            let title = manifest.str("n").isEmpty ? media.str("file_name") : manifest.str("n")
            guard !["teledrive.folders.json", "teledrive.keybackup"].contains(title) else { return nil }
            name = title.isEmpty ? "Файл №\(message.num("id"))" : title
            let mime = manifest.str("m").isEmpty ? media.str("mime_type") : manifest.str("m")
            let type = UTType(filenameExtension: (title as NSString).pathExtension)
            if key == "video" || mime.hasPrefix("video/") || type?.conforms(to: .movie) == true {
                symbol = "film"
            } else if mime.hasPrefix("image/") || type?.conforms(to: .image) == true {
                symbol = "photo"
            } else {
                symbol = key == "audio" ? "music.note" : "doc"
            }
            thumbnail = media.obj("thumbnail").obj("file").num("id")
            mini = Data(base64Encoded: media.obj("minithumbnail").str("data"))
        case "messagePhoto":
            let photo = content.obj("photo")
            let sizes = photo.items("sizes").sorted { $0.num("width") < $1.num("width") }
            guard let size = sizes.last else { return nil }
            file = size.obj("photo")
            thumbnail = sizes.last(where: { $0.num("width") <= 640 })?.obj("photo").num("id") ?? 0
            mini = Data(base64Encoded: photo.obj("minithumbnail").str("data"))
            name = "Фото №\(message.num("id")).jpg"
            symbol = "photo"
        default: return nil
        }
        fileID = file.num("id")
        bytes = manifest.num("s") > 0 ? manifest.num("s") : max(file.num("size"), file.num("expected_size"))
        guard fileID != 0 else { return nil }
    }
}

// TDLib returns a temporary message before the upload finishes. Keep the staged input until
// the matching terminal update, including when that update arrives before sendMessage returns.
@MainActor private final class DriveTransfer {
    static let shared = DriveTransfer()
    var chat: Int64?
    var outcomes: [Int64: Result<Int64, Error>] = [:]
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
            ? .success(update.obj("message").num("id")) : .failure(DriveFailure("Отправка не удалась. " + update.obj("error").str("message")))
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

    @discardableResult func ensureAlbum(_ album: String, chat: Int64) async throws -> (id: Int64, created: Bool) {
        let transfer = DriveTransfer.shared
        guard transfer.chat == nil else { throw DriveFailure("Сейчас выполняется загрузка.") }
        transfer.chat = chat
        defer { transfer.reset(); partProgress = "" }
        guard try await driveInfo(chat, writing: true) != nil else { throw DriveFailure("Диск не найден.") }
        let name = albumTopic(album)
        let existing = try await driveTopics(chat)
        if let match = existing.first(where: { $0.name == name }) { return (match.id, false) }
        let created = try await addTopic(chat, name)
        return (created.id, true)
    }

    private func albumTopic(_ album: String) -> String {
        let label = album.trimmingCharacters(in: .whitespacesAndNewlines)
        if label.isEmpty { return "Фото" }
        let full = "📁 " + label
        if full.utf16.count <= 128 { return full }
        let hash = label.utf16.reduce(UInt32(0)) { ($0 &* 31) &+ UInt32($1) }
        let suffix = String(format: " · %08x", hash)
        var tail = String(label.suffix(128))
        while tail.utf16.count > 124 - suffix.utf16.count { tail.removeFirst() }
        return "📁 …" + tail + suffix
    }

    fileprivate func downloadDriveFile(_ id: Int64, priority: Int = 16) async throws -> URL {
        let file = try await call(["@type": "downloadFile", "file_id": id, "priority": priority,
                                   "offset": 0, "limit": 0, "synchronous": true])
        let local = file.obj("local")
        let path = local.str("path")
        guard local.flag("is_downloading_completed"), !path.isEmpty, FileManager.default.fileExists(atPath: path)
        else { throw DriveFailure("Не удалось скачать файл.") }
        return URL(fileURLWithPath: path)
    }

    func uploadPhoto(_ url: URL, album: String) async throws {
        let chat = Int64(UserDefaults.standard.integer(forKey: driveKey))
        guard chat != 0 else { throw DriveFailure("Сначала выберите диск в «Коллекциях».") }
        let video = UTType(filenameExtension: url.pathExtension)?.conforms(to: .movie) == true
        let target = album.isEmpty && video ? "Видео" : albumTopic(album)
        try await sendDriveFile(url, chat: chat, album: target)
    }

    @discardableResult fileprivate func sendDriveFile(_ url: URL, chat: Int64, topic: DriveTopic? = nil,
                                                      album: String = "", owner: String? = nil) async throws -> Int64 {
        let transfer = DriveTransfer.shared
        guard transfer.chat == nil else { throw DriveFailure("Дождитесь окончания предыдущей загрузки.") }
        transfer.chat = chat
        defer { transfer.reset(); partProgress = "" }
        guard try await driveInfo(chat, writing: true) != nil else { throw DriveFailure("Диск не найден.") }
        try await checkUploadProtection(chat)
        let target: DriveTopic
        if let topic { target = topic }
        else if let match = try await driveTopics(chat).first(where: { $0.name == album }) { target = match }
        else { target = try await addTopic(chat, album) }
        guard target.id > 0, !target.closed else { throw DriveFailure("Эта тема закрыта.") }

        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let size = Int64(try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
        let prefix = DriveCrypto.mode(chat)
        let encrypted = prefix != "td1:"
        var split = FileParts.split(size, premium:false, encrypted:encrypted)
        if split {
            let premium = (try? await call(["@type":"getMe"]))?.flag("is_premium") ?? false
            split = FileParts.split(size, premium:premium, encrypted:encrypted)
        }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let copy = dir.appendingPathComponent(url.lastPathComponent)
        transfer.staged = copy
        let single = !split
        try await Task.detached(priority: .userInitiated) {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
            if single { try FileManager.default.copyItem(at: url, to: copy) }
        }.value
        try Task.checkCancellation()
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        let path = target.name.hasPrefix("📁 ") ? String(target.name.dropFirst(2)).replacingOccurrences(of: "/", with: "_") : ""
        let manifest: TDObject = [
            "id": owner ?? UUID().uuidString.lowercased(), "n": copy.lastPathComponent, "p": path,
            "m": UTType(filenameExtension: copy.pathExtension)?.preferredMIMEType ?? "application/octet-stream",
            "s": size, "ct": now, "mt": now
        ]
        if split {
            return try await sendParts(url, directory:dir, chat:chat, target:target, size:size,
                                       metadata:manifest, owner:owner, prefix:prefix)
        }
        return try await sendDocument(copy, metadata:manifest, chat:chat, target:target, prefix:prefix)
    }

    private func sendDocument(_ copy: URL, metadata: TDObject, chat: Int64, target: DriveTopic, prefix: String) async throws -> Int64 {
        let transfer = DriveTransfer.shared
        transfer.temporaryID = nil
        transfer.outcomes.removeAll()
        guard DriveCrypto.mode(chat) == prefix else { throw DriveFailure("Способ шифрования изменился.") }
        let prepared = try await DriveCrypto.prepare(copy, manifest: metadata, chat: chat)
        defer { if prepared.url != copy && transfer.staged != nil { try? FileManager.default.removeItem(at:prepared.url) } }
        try Task.checkCancellation()
        let input: TDObject = ["@type": "inputFileLocal", "path": prepared.url.path]
        let document: TDObject = ["@type": "inputDocument", "document": input, "disable_content_type_detection": true]
        let caption: TDObject = ["@type": "formattedText", "text": prepared.caption]
        let content: TDObject = ["@type": "inputMessageDocument", "document": document, "caption": caption]
        let destination: TDObject = ["@type": "messageTopicForum", "forum_topic_id": target.id]
        let message = try await call(["@type": "sendMessage", "chat_id": chat, "topic_id": destination,
                                      "input_message_content": content])
        let state = message.obj("sending_state")
        if state.isEmpty { return message.num("id") }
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
    @State private var renaming: Drive?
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
                        .contextMenu {
                            if !drive.legacy {
                                Button("Переименовать диск",systemImage:"pencil") { label = drive.name; renaming = drive }
                            }
                        }
                    }
                } header: { Text("В Telegram") }
            }
        }
        .navigationTitle("Диски")
        .task { if drives.isEmpty { await reload() } }
        .refreshable { await reload() }
        .alert("Переименовать группу Telegram",isPresented:Binding(get:{ renaming != nil },set:{ if !$0 { renaming = nil } }),presenting:renaming) { drive in
            TextField("Название",text:$label)
            Button("Сохранить") {
                let name = label.trimmingCharacters(in:.whitespacesAndNewlines)
                Task {
                    do {
                        guard !name.isEmpty, name.utf16.count <= 110,
                              try await client.driveInfo(drive.id,writing:true)?.name == drive.name
                        else { throw DriveFailure("Проверьте название и обновите список дисков.") }
                        _ = try await client.call(["@type":"setChatTitle","chat_id":drive.id,"title":"GramDrive " + name])
                        await reload()
                    } catch { self.error = error.localizedDescription }
                }
            }
            Button("Отмена",role:.cancel) {}
        }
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
    @State private var addingAlbum = false
    @State private var albumName = ""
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
            NavigationLink {
                CloudBrowser(client: client, media: false, initial: drive)
            } label: { Label("Поиск по диску", systemImage: "magnifyingglass") }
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
        .toolbar {
            Button("Новый альбом",systemImage:"folder.badge.plus") { albumName = ""; addingAlbum = true }
                .disabled(busy || drive.legacy)
        }
        .alert("Новый альбом",isPresented:$addingAlbum) {
            TextField("Название",text:$albumName)
            Button("Создать") {
                Task {
                    do {
                        _ = try await client.ensureAlbum(albumName,chat:drive.id)
                        await load()
                    } catch { self.error = error.localizedDescription }
                }
            }.disabled(albumName.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
            Button("Отмена",role:.cancel) {}
        }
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
    @State private var editing: DriveEntry?
    @State private var preview: URL?
    @AppStorage("cloud.sort") private var sort = 0
    @State private var stopBatch = false
    @State private var batch = false
    @State private var importing = false

    var body: some View {
        List {
            if !operation.isEmpty { TransferProgressLabel(client: client, fallback: operation) }
            if !error.isEmpty { Text(error).foregroundStyle(.red) }
            if batch { Button("Остановить после файла") { stopBatch = true }.disabled(stopBatch) }
            if files.isEmpty && operation.isEmpty && error.isEmpty {
                ContentUnavailableView("Файлов пока нет", systemImage: "folder")
            }
            ForEach(CloudOrder.sorted(files,by:sort)) { file in
                Button { Task { await open(file) } } label: {
                    HStack(spacing: 14) {
                        Image(systemName: file.symbol).font(.title2).frame(width: 32)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(file.name).lineLimit(2).foregroundStyle(.primary)
                            if file.partCount > 1 { Text("Частей: \(file.partCount)").font(.caption).foregroundStyle(.secondary) }
                            Text(ByteCountFormatter.string(fromByteCount: file.bytes, countStyle: .file))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: "arrow.down.circle")
                    }.padding(.vertical, 5)
                }
                .disabled(!operation.isEmpty)
                .contextMenu {
                    if !drive.legacy {
                        CloudActions(editing:$editing, client:client, chat:drive.id, file:file, error:$error) { await load() }
                    }
                }
            }
            if cursor != 0 {
                Button("Показать ещё") { Task { await load(older: true) } }.disabled(!operation.isEmpty)
            }
        }
        .navigationTitle(topic?.name ?? drive.name)
        .toolbar {
            CloudOrder(sort:$sort)
            if let topic, !topic.closed {
                Button("Загрузить", systemImage: "square.and.arrow.up") { importing = true }
                    .disabled(!operation.isEmpty)
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.data], allowsMultipleSelection:true) { result in
            guard let topic else { return }
            switch result {
            case .success(let url): Task { await upload(url, to: topic) }
            case .failure(let failure): error = failure.localizedDescription
            }
        }
        .sheet(item:$editing) { file in
            CloudDetails(client:client,file:file) { await load() }
        }
        .quickLookPreview($preview)
        .onChange(of: preview) { old, new in
            if let old, old != new { DriveCrypto.cleanup(old) }
        }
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
            let page = messages.compactMap { DriveEntry($0) }.filter { ids.insert($0.id).inserted }
            files = older ? files + page : page
        } catch { self.error = error.localizedDescription }
    }

    @MainActor private func upload(_ urls: [URL], to topic: DriveTopic) async {
        guard operation.isEmpty else { return }
        batch = urls.count > 1
        stopBatch = false
        error = ""
        var sent = 0
        var issue = ""
        for url in urls {
            if stopBatch { break }
            operation = "Отправка \(sent+1) из \(urls.count)"
            do {
                try await client.sendDriveFile(url, chat:drive.id, topic:topic)
                sent += 1
            } catch {
                issue = url.lastPathComponent + " — " + error.localizedDescription
                break
            }
        }
        operation = ""
        batch = false
        if sent > 0 { await load() }
        if sent < urls.count { error = "Отправлено \(sent) из \(urls.count). " + issue }
    }

    @MainActor private func open(_ item: DriveEntry) async {
        guard operation.isEmpty else { return }
        operation = "Скачиваем файл"
        error = ""
        defer { operation = "" }
        do {
            preview = try await client.openDriveFile(item)
        } catch { self.error = error.localizedDescription }
    }
}

struct CloudMedia: View {
    let client: TDClient
    var body: some View { CloudBrowser(client: client, media: true) }
}

struct DriveSearch: View {
    let client: TDClient
    var body: some View { CloudBrowser(client: client, media: false) }
}

struct CloudCollection: View {
    let client: TDClient
    let section: String
    @State private var remote = false
    var body: some View {
        VStack(spacing: 0) {
            Picker("Хранилище", selection: $remote) {
                Text("На iPhone").tag(false)
                Text("Telegram").tag(true)
            }.pickerStyle(.segmented).padding(.horizontal)
            if remote { CloudBrowser(client:client, media:false, section:section) }
            else { LocalFiles(start:section) }
        }
    }
}

struct CloudShelf: View {
    let client: TDClient
    let section: String
    var body: some View { CloudBrowser(client:client, media:false, section:section) }
}

private struct CloudBrowser: View {
    let client: TDClient
    let media: Bool
    var initial: Drive? = nil
    var section: String = ""
    @AppStorage(driveKey) private var selected = 0
    @State private var choices: [Drive] = []
    @State private var chat: Int64 = 0
    @State private var query = ""
    @State private var category = "Все"
    @State private var entries: [DriveEntry] = []
    @State private var cursor: Int64 = 0
    @State private var busy = false
    @State private var downloading = false
    @State private var error = ""
    @State private var editing: DriveEntry?
    @State private var preview: URL?
    @State private var erase: DriveEntry?
    @State private var generation = UUID()

    @AppStorage("cloud.sort") private var sort = 0
    private var visible: [DriveEntry] {
        let entries = CloudOrder.sorted(self.entries, by:sort)
        switch category {
        case "Фото": return entries.filter { $0.symbol == "photo" }
        case "Видео": return entries.filter { $0.symbol == "film" }
        default: return entries
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 15) {
                if !choices.isEmpty {
                    Picker("Диск", selection: $chat) {
                        ForEach(choices) { drive in Text(drive.name).tag(drive.id) }
                    }.pickerStyle(.menu)
                }
                if media {
                    Picker("Тип", selection: $category) {
                        ForEach(["Все", "Фото", "Видео"], id: \.self) { Text($0) }
                    }.pickerStyle(.segmented)
                }
                if !error.isEmpty { Text(error).font(.callout).foregroundStyle(.red) }
                if downloading { TransferProgressLabel(client: client, fallback: "Получаем оригинал") }
                if !busy && visible.isEmpty && error.isEmpty {
                    ContentUnavailableView(chat == 0 ? "Нет дисков" : "Ничего не найдено",
                        systemImage: media ? "photo.stack" : "magnifyingglass",
                        description: Text(chat == 0 ? "Откройте «Диски» для подключения." :
                            "Для зашифрованных файлов восстановите ключ в настройках. Скрытые файлы здесь не показываются."))
                }
                results.disabled(downloading)
                if busy { ProgressView().frame(maxWidth: .infinity) }
                else if cursor != 0 {
                    Button("Показать ещё") { Task { await load(older: true) } }
                        .buttonStyle(.bordered).frame(maxWidth: .infinity)
                }
            }.padding()
        }
        .navigationTitle(section == "hidden" ? "Скрытые" : section == "archived" ? "Архив" : section == "trash" ? "Корзина" : section == "favorites" ? "Избранное" : media ? "В облаке" : "Поиск")
        .confirmationDialog("Удалить навсегда из Telegram?",isPresented:Binding(
            get:{ erase != nil },set:{ if !$0 { erase = nil } }),titleVisibility:.visible,presenting:erase) { file in
            Button("Удалить навсегда",role:.destructive) {
                Task {
                    do { try await client.eraseTrashed(file); await load() }
                    catch { self.error = error.localizedDescription }
                }
            }
        } message: { file in Text(file.name + " и все его части будут удалены без возможности восстановления.") }
        .toolbar { CloudOrder(sort:$sort) }
        .searchable(text: $query, prompt: "Поиск по диску")
        .sheet(item:$editing) { file in
            CloudDetails(client:client,file:file) { await load() }
        }
        .quickLookPreview($preview)
        .onChange(of: preview) { old, new in
            if let old, old != new { DriveCrypto.cleanup(old) }
        }
        .task(id: selected) { await discover() }
        .task(id: "\(chat):\(query)") {
            guard chat != 0 else { return }
            if !query.isEmpty { try? await Task.sleep(for: .milliseconds(500)) }
            guard !Task.isCancelled else { return }
            await load()
        }
        .refreshable { await discover() }
    }

    @ViewBuilder private var results: some View {
        if media {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 104), spacing: 5)], spacing: 5) {
                ForEach(visible) { file in
                    Button { Task { await open(file) } } label: {
                        CloudTile(client: client, file: file)
                    }.buttonStyle(.plain).accessibilityLabel(file.name)
                    .contextMenu { actions(file) }
                }
            }
        } else {
            LazyVStack(alignment: .leading, spacing: 14) {
                ForEach(visible) { file in
                    Button { Task { await open(file) } } label: {
                        HStack(spacing: 13) {
                            Image(systemName: file.symbol).frame(width: 32)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(file.name).lineLimit(2).foregroundStyle(.primary)
                            if file.partCount > 1 { Text("Частей: \(file.partCount)").font(.caption).foregroundStyle(.secondary) }
                                Text(ByteCountFormatter.string(fromByteCount: file.bytes, countStyle: .file))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "arrow.down.circle")
                        }
                    }.contextMenu { actions(file) }
                    if file.trashed > 0 {
                        let expiry = Date(timeIntervalSince1970: Double(file.trashed) / 1000 + 30 * 86400)
                        Text("До истечения 30 дней: " + String(max(0,Int(ceil(expiry.timeIntervalSinceNow / 86400)))))
                            .font(.caption).foregroundStyle(.secondary)
                        actions(file)
                        if !file.fileKey.isEmpty && choices.first(where:{ $0.id == chat })?.legacy == false {
                            Button("Удалить навсегда",systemImage:"trash.slash",role:.destructive) { erase = file }
                        }
                    }
                    Divider()
                }
            }
        }
    }

    @ViewBuilder private func actions(_ file: DriveEntry) -> some View {
        if choices.first(where: { $0.id == chat })?.legacy == false {
            CloudActions(editing:$editing, client: client, chat: chat, file: file, error: $error) { await load() }
        }
    }

    @MainActor private func discover() async {
        busy = true
        error = ""
        do {
            let drives: [Drive]
            if let initial { drives = [initial] } else { drives = try await client.findDrives() }
            guard !Task.isCancelled else { return }
            choices = drives
            let next = drives.first(where: { $0.id == Int64(selected) })?.id ?? drives.first?.id ?? 0
            if next == chat && next != 0 { await load() }
            else {
                entries = []
                cursor = 0
                chat = next
                busy = false
            }
        } catch { self.error = error.localizedDescription; busy = false }
    }

    @MainActor private func load(older: Bool = false) async {
        let token = UUID()
        generation = token
        let source = chat
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        busy = true
        error = ""
        if !older { cursor = 0; entries = [] }
        defer { if token == generation { busy = false } }
        do {
            // Android sends the original photos and videos as documents. A Telegram
            // photo-only filter would quietly omit those originals.
            // Telegram cannot search inside sealed captions. Match the names locally.
            let request: TDObject = ["@type": "getChatHistory",
                                     "chat_id": source, "from_message_id": cursor, "offset": 0, "limit": 75]
            let result = try await client.call(request)
            guard !Task.isCancelled, token == generation, source == chat else { return }
            let page = result.items("messages")
            let next = page.last?.num("id") ?? 0
            cursor = next == cursor ? 0 : next
            var seen = Set(entries.map(\.id))
            for file in page.compactMap({ DriveEntry($0, trash: section == "trash", section:section) }) {
                if !text.isEmpty && !file.name.localizedCaseInsensitiveContains(text) { continue }
                if media && !["photo", "film"].contains(file.symbol) { continue }
                if seen.insert(file.id).inserted { entries.append(file) }
            }
        } catch { if token == generation { self.error = error.localizedDescription } }
    }

    @MainActor private func open(_ file: DriveEntry) async {
        guard !downloading else { return }
        let source = chat
        downloading = true
        defer { downloading = false }
        do {
            let url = try await client.openDriveFile(file)
            if source == chat { preview = url }
        } catch { self.error = error.localizedDescription }
    }
}

private struct CloudTile: View {
    let client: TDClient
    let file: DriveEntry
    @State private var image: UIImage?

    var body: some View {
        RoundedRectangle(cornerRadius: 12).fill(.quaternary)
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if let image { Image(uiImage: image).resizable().scaledToFill() }
                else { Image(systemName: file.symbol).font(.title2).foregroundStyle(.secondary) }
            }
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .overlay(alignment: .bottomLeading) {
                if file.symbol == "film" {
                    Image(systemName: "play.fill").font(.caption).foregroundStyle(.white)
                        .padding(7).background(.black.opacity(0.55), in: Circle()).padding(6)
                }
            }
            .task(id: file.fileID) {
                image = file.mini.flatMap { UIImage(data: $0) }
                guard file.thumbnail != 0,
                      let url = try? await client.downloadDriveFile(file.thumbnail, priority: 2),
                      !Task.isCancelled, let thumbnail = UIImage(contentsOfFile: url.path) else { return }
                image = thumbnail
            }
    }
}

private struct CloudOrder: View {
    @Binding var sort: Int
    var body: some View {
        Menu {
            Picker("Сортировка", selection:$sort) {
                Text("Сначала новые").tag(0)
                Text("Сначала старые").tag(1)
                Text("По имени").tag(2)
                Text("Сначала большие").tag(3)
                Text("Сначала маленькие").tag(4)
            }
        } label: { Label("Сортировка",systemImage:"arrow.up.arrow.down") }
    }
    static func sorted(_ files:[DriveEntry], by sort:Int) -> [DriveEntry] {
        files.sorted { a,b in
            switch sort {
            case 1: return a.id < b.id
            case 2: return a.name.localizedStandardCompare(b.name) == .orderedAscending
            case 3: return a.bytes > b.bytes
            case 4: return a.bytes < b.bytes
            default: return a.id > b.id
            }
        }
    }
}

private struct CloudActions: View {
    @Binding var editing: DriveEntry?
    let client: TDClient
    let chat: Int64
    let file: DriveEntry
    @Binding var error: String
    let refresh: @MainActor () async -> Void

    var body: some View {
        if file.trashed == 0 {
            Button("Сведения и копия офлайн",systemImage:"info.circle") { editing = file }
        }
        if !file.fileKey.isEmpty {
            if file.trashed > 0 {
                Button("Восстановить", systemImage: "arrow.uturn.backward") { update("tr") }
            } else {
                Button("Переименовать",systemImage:"pencil") { editing = file }
                Button(file.hidden ? "Показать" : "Скрыть", systemImage:"eye.slash") { update("hd") }
                if !file.hidden {
                    Button(file.archived ? "Извлечь из архива" : "В архив",systemImage:"archivebox") { update("ar") }
                }
                Button(file.favorite ? "Убрать из избранного" : "В избранное", systemImage:"star") { update("fv") }
                Button("В корзину", systemImage:"trash", role:.destructive) { update("tr") }
            }
        }
    }

    private func update(_ field: String) {
        Task { @MainActor in
            do {
                try await client.editEntry(file, field:field)
                await refresh()
            } catch { self.error = error.localizedDescription }
        }
    }
}

@MainActor extension TDClient {
    private func checkUploadProtection(_ chat: Int64) async throws {
        if UserDefaults.standard.string(forKey:"GramDrive.encryption.\(chat)") != nil { return }
        guard !checkedProtection.contains(chat) else { return }
        let history = try await call(["@type":"getChatHistory","chat_id":chat,
            "from_message_id":0,"offset":0,"limit":100,"only_local":false])
        let encrypted = history.items("messages").contains { message in
            let content = message.obj("content")
            let caption = content.obj("caption").str("text")
            return caption.hasPrefix("tde1:") || caption.hasPrefix("tdk1:") ||
                caption.hasPrefix("#teledrive-keybackup") || content.obj("document").str("file_name") == "teledrive.keybackup"
        }
        guard !encrypted else {
            throw DriveFailure("На диске обнаружено шифрование. Восстановите ключ в настройках перед отправкой.")
        }
        checkedProtection.insert(chat)
    }

    fileprivate func openDriveFile(_ entry: DriveEntry) async throws -> URL {
        if entry.partCount > 1 { return try await joinParts(entry) }
        let local = try await downloadDriveFile(entry.fileID)
        guard entry.originalCaption.hasPrefix("tde1:") || entry.originalCaption.hasPrefix("tdk1:")
        else { return local }
        return try await DriveCrypto.open(local, name: entry.name, caption: entry.originalCaption, chat: entry.chatID)
    }

    fileprivate func canCreateDriveKey(_ chat: Int64) async throws -> Bool {
        guard try await driveInfo(chat, writing: true) != nil else { return false }
        let history = try await call(["@type":"getChatHistory","chat_id":chat,
            "from_message_id":0,"offset":0,"limit":100,"only_local":false])
        let page = history.items("messages")
        // Require an uninterrupted look back to the creation of this group.
        return page.contains { ["messageChatUpgradeFrom","messageSupergroupChatCreate"].contains($0.obj("content").str("@type")) }
            && !page.contains { $0.obj("content").str("@type") == "messageDocument" }
    }

    fileprivate func keyBackup(_ chat: Int64) async throws -> URL {
        guard try await driveInfo(chat) != nil else { throw DriveFailure("Нет доступа к диску.") }
        for query in ["teledrive.keybackup", "#teledrive-keybackup"] {
            let result = try await call(["@type":"searchChatMessages","query":query,"chat_id":chat,
                "limit":50,"from_message_id":0,"offset":0,"filter":["@type":"searchMessagesFilterDocument"]])
            for message in result.items("messages") {
                let content = message.obj("content")
                let document = content.obj("document")
                guard document.str("file_name") == "teledrive.keybackup" ||
                        content.obj("caption").str("text").hasPrefix("#teledrive-keybackup") else { continue }
                let file = document.obj("document")
                guard file.num("id") > 0, (1...1048576).contains(file.num("size")) else { continue }
                return try await downloadDriveFile(file.num("id"))
            }
        }
        throw DriveFailure("Резервная копия ключа не найдена на выбранном диске.")
    }

    func uploadBackup(_ url: URL, chat: Int64, topic: Int64, owner: String, retry: Bool = false) async throws -> Int64 {
        guard !owner.isEmpty, topic > 0 else { throw DriveFailure("Не определена тема резервной копии.") }
        let result = try await call(["@type":"getForumTopic","chat_id":chat,"forum_topic_id":topic])
        let target = DriveTopic(result.obj("info"))
        guard target.id == topic, !target.closed else { throw DriveFailure("Тема недоступна.") }
        if retry {
            // A background task can expire after Telegram accepted the file but before the receipt was persisted.
            let page = try await call(["@type":"getForumTopicHistory", "chat_id":chat,
                "forum_topic_id":topic, "from_message_id":0, "offset":0, "limit":50])
            for message in page.items("messages") where message.flag("is_outgoing") && message.obj("sending_state").isEmpty {
                let text = message.obj("content").obj("caption").str("text")
                if let manifest = try? DriveCrypto.decode(text, chat: chat),
                   manifest.str("id") == owner && manifest.num("pi") == 0 && message.num("id") > 0 { return message.num("id") }
            }
        }
        let id = try await sendDriveFile(url, chat:chat, topic:target, owner:owner)
        guard id > 0 else { throw DriveFailure("Telegram не подтвердил отправку.") }
        return id
    }

    func removeBackup(chat: Int64, topic: Int64, message: Int64, owner: String) async throws {
        guard message > 0, topic > 0, !owner.isEmpty, try await driveInfo(chat, writing:true) != nil
        else { throw DriveFailure("Проверьте доступ к альбому.") }
        let msg: TDObject
        do {
            msg = try await call(["@type":"getMessage","chat_id":chat,"message_id":message])
        } catch let error as NSError where error.code == 404 { return }
        let content = msg.obj("content")
        guard msg.num("chat_id") == chat, msg.num("id") == message, msg.flag("is_outgoing"),
              msg.obj("topic_id").num("forum_topic_id") == topic,
              content.str("@type") == "messageDocument" else {
            throw DriveFailure("Не удалось подтвердить принадлежность копии.")
        }
        let caption = content.obj("caption").str("text")
        var data = try DriveCrypto.decode(caption, chat:chat)
        guard data.str("id") == owner, data.num("pi") == 0 else {
            throw DriveFailure("Копия была заменена. Файл сохранён.")
        }
        if data.num("tr") > 0 { return }
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        data["tr"] = now
        data["mt"] = now
        let text = try DriveCrypto.encode(data, like:caption, chat:chat)
        try Task.checkCancellation()
        _ = try await call(["@type":"editMessageCaption","chat_id":chat,"message_id":message,
            "caption":["@type":"formattedText","text":text],"show_caption_above_media":false])
    }

    func removeEmptyAlbum(chat: Int64, topic: Int64) async throws -> Bool {
        guard topic > 1, try await driveInfo(chat, writing:true) != nil else { return false }
        do {
            let page = try await call(["@type":"getForumTopicHistory", "chat_id":chat,
                "forum_topic_id":topic, "from_message_id":0, "offset":0, "limit":2])
            // Never remove a topic holding even a single recoverable trash item.
            guard page.items("messages").allSatisfy({ $0.obj("content").str("@type") == "messageForumTopicCreated" })
            else { return false }
            let result = try await call(["@type":"getForumTopic","chat_id":chat,"forum_topic_id":topic])
            let info = result.obj("info")
            guard info.num("forum_topic_id") == topic, !info.flag("is_general"),
                  info.str("name").hasPrefix("📁 "), result["draft_message"] == nil,
                  result.obj("last_message").obj("content").str("@type") == "messageForumTopicCreated" else { return false }
            try Task.checkCancellation()
            _ = try await call(["@type":"deleteForumTopic","chat_id":chat,"forum_topic_id":topic])
            return true
        } catch let error as NSError where error.code == 404 { return true }
    }
}

struct CryptoPanel: View {
    @State private var allowedDrive: Int64?
    @ObservedObject var client: TDClient
    @AppStorage(driveKey) private var selected = 0

    var body: some View {
        if selected == 0 || client.state != "authorizationStateReady" {
            ContentUnavailableView("Выберите диск", systemImage:"lock.icloud",
                description:Text("Войдите в Telegram и выберите диск в «Коллекциях»."))
        } else {
            let id = Int64(selected)
            DriveCryptoSettings(chat:id, backup: { try await client.keyBackup(id) }, allowCreation: allowedDrive == id)
                .id(id).task(id:id) {
                    allowedDrive = nil
                    if (try? await client.canCreateDriveKey(id)) == true { allowedDrive = id }
                }
        }
    }
}

private struct RemotePiece {
    let message: Int64
    let file: Int64
    let caption: String
}

@MainActor extension TDClient {
    private func sendParts(_ source: URL, directory: URL, chat: Int64, target: DriveTopic,
                           size: Int64, metadata: TDObject, owner: String?, prefix: String) async throws -> Int64 {
        let layout = try FileParts(size:size)
        let digest = try await Task.detached(priority:.utility) { try FileParts.hash(source) }.value
        let identity = [String(chat),String(target.id),source.lastPathComponent,digest,prefix,owner ?? ""]
        let key = "multipart." + SHA256.hash(data:try JSONEncoder().encode(identity)).map { String(format:"%02x",$0) }.joined()
        let defaults = UserDefaults.standard
        var sent = defaults.dictionary(forKey:key) ?? [:]
        let fileKey = owner ?? (sent["key"] as? String) ?? metadata.str("id")
        sent["key"] = fileKey
        var valid = Set<Int>()
        for i in 0..<layout.count {
            guard let mid = (sent[String(i)] as? NSNumber)?.int64Value else { continue }
            do {
                let message = try await call(["@type":"getMessage","chat_id":chat,"message_id":mid])
                let caption = message.obj("content").obj("caption").str("text")
                let m = try DriveCrypto.decode(caption, chat:chat)
                guard caption.hasPrefix(prefix), m.str("id") == fileKey, m.str("h") == digest,
                      message.obj("topic_id").num("forum_topic_id") == target.id,
                      try layout.index(m) == i else { throw DriveFailure("Сохранённая часть изменилась в Telegram.") }
                valid.insert(i)
            } catch let error as NSError where error.code == 404 { sent.removeValue(forKey:String(i)) }
        }
        // Publish the leading metadata last, so an interrupted upload is not listed as a complete file.
        for i in Array(1..<layout.count) + [0] where !valid.contains(i) {
            try Task.checkCancellation()
            let order = i == 0 ? layout.count : i
            partProgress = "Отправка · \(order) из \(layout.count)"
            let suffix = String(format:".%03d",i+1)
            let base = prefix == "td1:" && source.lastPathComponent.utf8.count + suffix.utf8.count <= 255
                ? source.lastPathComponent : fileKey
            let piece = directory.appendingPathComponent(base + suffix)
            try await Task.detached(priority:.utility) {
                try layout.copy(i, from:source, to:piece, joining:false)
            }.value
            defer { if DriveTransfer.shared.staged != nil { try? FileManager.default.removeItem(at:piece) } }
            var m = metadata
            m["id"] = fileKey
            m["h"] = digest
            for (field,value) in layout.fields(i) { m[field] = value }
            let mid = try await sendDocument(piece, metadata:m, chat:chat, target:target, prefix:prefix)
            guard mid > 0 else { throw DriveFailure("Не подтверждена часть \(i+1).") }
            sent[String(i)] = mid
            defaults.set(sent,forKey:key)
        }
        guard let first = (sent["0"] as? NSNumber)?.int64Value else { throw DriveFailure("Отсутствует первая часть.") }
        defaults.removeObject(forKey:key)
        return first
    }

    private func locateParts(_ entry: DriveEntry) async throws -> [Int:RemotePiece] {
        let layout = try FileParts(size:entry.bytes)
        let head = try DriveCrypto.decode(entry.originalCaption, chat:entry.chatID)
        guard !entry.fileKey.isEmpty, try layout.index(head) == 0 else { throw DriveFailure("Повреждена первая часть.") }
        let prefix = String(entry.originalCaption.prefix(while: { $0 != ":" })) + ":"
        var parts = [0: RemotePiece(message:entry.id,file:entry.fileID,caption:entry.originalCaption)]
        var cursor: Int64 = 0
        partProgress = "Поиск частей…"
        defer { partProgress = "" }
        repeat {
            try Task.checkCancellation()
            let page = try await call(["@type":"getChatHistory","chat_id":entry.chatID,
                                      "from_message_id":cursor,"offset":0,"limit":100,"only_local":false])
            let messages = page.items("messages")
            for msg in messages {
                guard msg.flag("can_be_saved"), msg.obj("sending_state").isEmpty,
                      msg.obj("self_destruct_type").isEmpty, msg.num("chat_id") == entry.chatID else { continue }
                let content = msg.obj("content")
                let caption = content.obj("caption").str("text")
                guard content.str("@type") == "messageDocument", caption.hasPrefix(prefix),
                      let m = try? DriveCrypto.decode(caption,chat:entry.chatID), m.str("id") == entry.fileKey,
                      let i = try? layout.index(m), i > 0, parts[i] == nil else { continue }
                let id = content.obj("document").obj("document").num("id")
                if id > 0 { parts[i] = RemotePiece(message:msg.num("id"),file:id,caption:caption) }
            }
            let next = messages.last?.num("id") ?? 0
            if next <= 0 || (cursor > 0 && next >= cursor) { break }
            cursor = next
            if parts.count < layout.count { try await Task.sleep(for:.milliseconds(200)) }
        } while parts.count < layout.count
        guard parts.count == layout.count else {
            throw DriveFailure("Найдено частей: \(parts.count) из \(layout.count). Проверьте диск и повторите.")
        }
        return parts
    }

    fileprivate func eraseTrashed(_ entry: DriveEntry) async throws {
        let chat = entry.chatID
        guard entry.trashed > 0, !entry.fileKey.isEmpty, try await driveInfo(chat,writing:true) != nil
        else { throw DriveFailure("Нет доступа к корзине.") }
        var ids = [entry.id]
        if entry.partCount > 1 {
            let pieces = try await locateParts(entry)
            ids = pieces.keys.sorted(by:>).compactMap { pieces[$0]?.message }
        }
        guard ids.count <= 100, Set(ids).count == ids.count, ids.allSatisfy({ $0 > 0 }) else {
            throw DriveFailure("Не удалось безопасно удалить комплект частей.")
        }
        let current = try await call(["@type":"getMessage","chat_id":chat,"message_id":entry.id])
        guard let fresh = DriveEntry(current,trash:true), fresh.originalCaption == entry.originalCaption else {
            throw DriveFailure("Содержимое корзины изменилось. Обновите список.")
        }
        _ = try await call(["@type":"deleteMessages","chat_id":chat,"message_ids":ids,"revoke":true])
    }

    private func joinParts(_ entry: DriveEntry) async throws -> URL {
        let layout = try FileParts(size:entry.bytes)
        let head = try DriveCrypto.decode(entry.originalCaption,chat:entry.chatID)
        let parts = try await locateParts(entry)
        defer { partProgress = "" }
        let leaf = (entry.name as NSString).lastPathComponent
        guard !["",".","..","/"].contains(leaf), !leaf.utf8.contains(0) else { throw DriveFailure("Недопустимое имя.") }
        let folder = DriveCrypto.previews.appendingPathComponent(UUID().uuidString,isDirectory:true)
        let out = folder.appendingPathComponent(leaf)
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        do {
            for i in 0..<layout.count {
                try Task.checkCancellation()
                guard let part = parts[i] else { throw DriveFailure("Отсутствует часть \(i+1).") }
                partProgress = "Скачивание · \(i+1) из \(layout.count)"
                let raw = try await downloadDriveFile(part.file)
                let plain = try await DriveCrypto.open(raw,name:"piece",caption:part.caption,chat:entry.chatID)
                defer { if plain != raw { DriveCrypto.cleanup(plain) } }
                try await Task.detached(priority:.utility) {
                    try layout.copy(i,from:plain,to:out,joining:true)
                }.value
            }
            let expected = head.str("h")
            if !expected.isEmpty {
                partProgress = "Проверка SHA-256…"
                let actual = try await Task.detached(priority:.utility) { try FileParts.hash(out) }.value
                guard actual == expected.lowercased() else { throw DriveFailure("Контрольная сумма файла не совпала.") }
            }
            return out
        } catch { DriveCrypto.cleanup(out); throw error }
    }
}

private struct TransferProgressLabel: View {
    @ObservedObject var client: TDClient
    let fallback: String
    var body: some View { ProgressView(client.partProgress.isEmpty ? fallback : client.partProgress) }
}

@MainActor extension TDClient {
    fileprivate func editEntry(_ file: DriveEntry, field: String, name: String = "") async throws {
        let chat = file.chatID
        guard try await driveInfo(chat, writing:true) != nil else { throw DriveFailure("Нет доступа к диску.") }
        let msg = try await call(["@type":"getMessage", "chat_id":chat, "message_id":file.id])
        let content = msg.obj("content")
        let caption = content.obj("caption")
        guard let fresh = DriveEntry(msg, trash:file.trashed > 0, section:file.hidden ? "hidden" : file.archived ? "archived" : ""), fresh.fileKey == file.fileKey,
              fresh.originalCaption == file.originalCaption, fresh.favorite == file.favorite,
              var data = try? DriveCrypto.decode(caption.str("text"), chat: chat)
        else { throw DriveFailure("Файл изменился. Обновите список.") }
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        if field == "n" {
            guard CollectionRules.validName(name) else { throw DriveFailure("Недопустимое имя.") }
            data["n"] = name
        }
        else if field == "hd" { data["hd"] = !file.hidden }
        else if field == "ar" { data["ar"] = !file.archived }
        else if field == "fv" { data["fv"] = !file.favorite }
        else if file.trashed > 0 { data.removeValue(forKey:"tr") }
        else { data["tr"] = now }
        data["mt"] = now
        let text = try DriveCrypto.encode(data, like: caption.str("text"), chat: chat)
        _ = try await call(["@type":"editMessageCaption","chat_id":chat,"message_id":file.id,
            "caption":["@type":"formattedText","text":text],
            "show_caption_above_media":content.flag("show_caption_above_media")])
    }
}

private struct CloudDetails: View {
    let client: TDClient
    let file: DriveEntry
    let refresh: @MainActor () async -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var status = ""
    @State private var busy = false
    @State private var confirm = false
    var body: some View {
        NavigationStack {
            Form {
                Section("Файл") {
                    TextField("Название",text:$name).disabled(file.fileKey.isEmpty || busy)
                    LabeledContent("Размер",value:ByteCountFormatter.string(fromByteCount:file.bytes,countStyle:.file))
                    LabeledContent("Частей",value:String(max(1,file.partCount)))
                    if !file.fileKey.isEmpty {
                        Button("Сохранить имя") { run(true) }.disabled(busy || name == file.name)
                    }
                }
                Button("Сохранить офлайн",systemImage:"arrow.down.circle") { confirm = true }.disabled(busy)
                if busy { TransferProgressLabel(client:client,fallback:"Обработка файла") }
                if !status.isEmpty { Text(status) }
            }
            .navigationTitle("Сведения")
            .toolbar { Button("Готово") { dismiss() }.disabled(busy) }
            .onAppear { name = file.name }
            .alert("Сохранить локальную копию?",isPresented:$confirm) {
                Button("Сохранить") { run(false) }
                Button("Отмена",role:.cancel) {}
            } message: { Text("В разделе «Офлайн» останется независимая расшифрованная копия, даже после удаления из Telegram или выхода из аккаунта.") }
        }.interactiveDismissDisabled(busy)
    }
    private func run(_ rename: Bool) {
        busy = true
        status = ""
        Task { @MainActor in
            defer { busy = false }
            do {
                if rename {
                    try await client.editEntry(file,field:"n",name:name.trimmingCharacters(in:.whitespacesAndNewlines))
                    await refresh()
                    dismiss()
                } else {
                    let url = try await client.openDriveFile(file)
                    defer { DriveCrypto.cleanup(url) }
                    try await saveOfflineCopy(url,name:file.name)
                    status = "Сохранено в «Офлайн»"
                }
            } catch { status = error.localizedDescription }
        }
    }
}
