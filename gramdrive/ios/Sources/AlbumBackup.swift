import SwiftUI
import Photos
import CryptoKit
import UniformTypeIdentifiers

@MainActor final class AlbumBackup: ObservableObject {
    @Published var status = "Нет активных передач"
    @Published var running = false
    @Published var albums: [PHAssetCollection] = []
    @Published var selected = Set(UserDefaults.standard.stringArray(forKey: "backup.selected") ?? [])
    @Published var allAlbums = UserDefaults.standard.bool(forKey: "backup.all")
    @Published var includeNew = UserDefaults.standard.bool(forKey: "backup.new")
    @Published var mirror = UserDefaults.standard.bool(forKey: "backup.mirror")
    @Published var server = UserDefaults.standard.bool(forKey: "backup.server")
    @Published var automatic = UserDefaults.standard.bool(forKey: "backup.auto")
    private var task: Task<Bool, Never>?
    private var confirmation: Task<Void, Never>?
    private static var occupied = false
    private let defaults = UserDefaults.standard
    private var stopped = false

    init() {
        if !defaults.bool(forKey: "backup.backgroundConsent") { disable() }
    }

    func load() {
        var list = [PHAssetCollection]()
        PHAssetCollection.fetchAssetCollections(with: .album, subtype: .albumRegular, options: nil)
            .enumerateObjects { album, _, _ in list.append(album) }
        albums = list.sorted { ($0.localizedTitle ?? "") < ($1.localizedTitle ?? "") }
    }

    func resume(_ client: TDClient) { start(client, manual: false) }
    func begin(_ client: TDClient) { start(client, manual: true) }

    func backgroundSync(_ client: TDClient) async -> Bool {
        guard !Task.isCancelled, !Self.occupied, automatic else { return false }
        start(client, manual: false)
        guard let work = task else { return false }
        return await withTaskCancellationHandler(operation: { await work.value }, onCancel: { work.cancel() })
    }

    func disable() {
        confirmation?.cancel()
        automatic = false
        defaults.set(false, forKey: "backup.auto")
        if running { stop() }
    }

    func stop() {
        guard running else { return }
        stopped = true
        status = "Остановка после текущего файла…"
    }

    private func start(_ client: TDClient, manual: Bool) {
        guard !Self.occupied, !running else { return }
        let drive = defaults.integer(forKey: "GramDrive.selectedForum")
        if !manual {
            guard automatic, defaults.bool(forKey: "backup.auto"),
                  server == defaults.bool(forKey: "backup.server"),
                  mirror == defaults.bool(forKey: "backup.mirror"),
                  includeNew == defaults.bool(forKey: "backup.new"),
                  allAlbums == defaults.bool(forKey: "backup.all"),
                  selected == Set(defaults.stringArray(forKey: "backup.selected") ?? []) else { return }
        }
        guard server || (drive != 0 && client.state == "authorizationStateReady") else {
            status = "Сначала выберите диск в «Коллекциях»."; return
        }
        guard allAlbums || includeNew || !selected.isEmpty else { status = "Выберите альбомы."; return }
        let permission = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        guard permission == .authorized || permission == .limited else {
            status = "Нужен доступ к медиатеке iPhone."; return
        }
        guard !includeNew || allAlbums || permission == .authorized else {
            status = "Для автоматического выбора новых альбомов нужен полный доступ."; return
        }
        let login = StorageLogin.read()
        if server {
            do { _ = try login.endpoint() } catch { status = error.localizedDescription; return }
        }
        let target = digest(Data((server ? "https\n" + login.address + "\n" + login.token : "telegram\n\(drive)").utf8))
        guard manual || defaults.string(forKey: "backup.target") == target else {
            status = "Хранилище изменилось. Подтвердите его в резервных копиях."; return
        }
        load()
        let visible = Set(albums.map(\.localIdentifier))
        let known = Set(defaults.stringArray(forKey: "backup.known") ?? [])
        if includeNew && defaults.bool(forKey: "backup.new") && permission == .authorized && !allAlbums {
            selected.formUnion(visible.subtracting(known))
        }
        if permission == .authorized || manual && known.isEmpty {
            defaults.set(Array(known.union(visible)), forKey: "backup.known")
        }
        defaults.set(target, forKey: "backup.target")
        defaults.set(server, forKey: "backup.server")
        defaults.set(automatic, forKey: "backup.auto")
        defaults.set(true, forKey: "backup.backgroundConsent")
        defaults.set(drive, forKey: "backup.drive")
        defaults.set(allAlbums, forKey: "backup.all")
        defaults.set(includeNew, forKey: "backup.new")
        defaults.set(mirror, forKey: "backup.mirror")
        defaults.set(Array(selected), forKey: "backup.selected")
        let groups = albums.filter { allAlbums || selected.contains($0.localIdentifier) }
        let http = server
        let allowRemoval = mirror && permission == .authorized
        confirmation?.cancel()
        confirmation = nil
        stopped = false
        running = true
        Self.occupied = true
        status = "Проверка альбомов…"
        task = Task {
            defer { running = false; Self.occupied = false; task = nil }
            do {
                let read = Task.detached(priority: .utility) { try BackupLedger(destination: target) }
                var ledger = try await read.value
                let index = Dictionary(grouping: ledger.records.values, by: \.key)
                var live = Set<String>()
                var sent = 0
                var skipped = 0
                var deleted = 0
                var topics = Set<Int64>()
                @MainActor func validate(_ deleting: Bool = false) throws {
                    try Task.checkCancellation()
                    if stopped { throw CancellationError() }
                    let access = PHPhotoLibrary.authorizationStatus(for: .readWrite)
                    guard access == permission, !deleting || (access == .authorized && mirror && UIApplication.shared.isProtectedDataAvailable) else {
                        throw BackupIssue("Не удалось подтвердить полный доступ к медиатеке.")
                    }
                    let credentials = http ? StorageLogin.read() : login
                    let sameTarget = http
                        ? credentials.address == login.address && credentials.token == login.token
                        : drive == defaults.integer(forKey: "GramDrive.selectedForum") && client.state == "authorizationStateReady"
                    guard http == server && sameTarget else {
                        throw BackupIssue("Хранилище изменилось. Передача остановлена.")
                    }
                }
                for group in groups {
                    try validate()
                    let name = group.localizedTitle ?? "iPhone"
                    let album = group.localIdentifier
                    var topic: Int64 = 0
                    if !http {
                        let found = try await client.ensureAlbum(name, chat: Int64(drive))
                        topic = found.id
                        topics.insert(topic)
                        if found.created {
                            let receipt = Receipt(owner: UUID().uuidString, album: album, name: name,
                                                  asset: nil, stamp: "", topic: topic)
                            try ledger.write(receipt)
                        }
                    }
                    let assets = PHAsset.fetchAssets(in: group, options: nil)
                    for i in 0..<assets.count {
                        if i % 64 == 0 { await Task.yield(); try validate() }
                        let asset = assets.object(at: i)
                        guard asset.mediaType == .image || (!http && asset.mediaType == .video) else { continue }
                        let stamp = String(asset.modificationDate?.timeIntervalSince1970 ?? 0)
                        let key = [album, name, asset.localIdentifier, stamp, String(topic)]
                        if let previous = index[key]?.first(where: { $0.confirmed }) {
                            live.insert(previous.owner)
                            skipped += 1
                            continue
                        }
                        // Old markers have no server/message identity. Never adopt them for deletion.
                        let legacy = digest(Data([http ? login.address : String(drive), name, asset.localIdentifier].joined(separator: "\n").utf8))
                        if defaults.string(forKey: legacy) == stamp {
                            skipped += 1; continue
                        }
                        status = "\(name) · \(i+1) из \(assets.count)"
                        let url = try await Self.original(asset)
                        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
                        try validate()
                        var receipt = index[key]?.first ?? Receipt(owner: UUID().uuidString, album: album,
                            name: name, asset: asset.localIdentifier, stamp: stamp, topic: topic)
                        try ledger.write(receipt)
                        if http {
                            let data = try Data(contentsOf: url, options: .mappedIfSafe)
                            guard data.count <= 128*1024*1024 else { throw BackupIssue("Размер снимка превышает 128 МиБ.") }
                            let ext = url.pathExtension.lowercased()
                            let filename = receipt.owner + "." + ext
                            let fresh = try await login.upload(data, filename: filename,
                                mime: UTType(filenameExtension: ext)?.preferredMIMEType ?? "application/octet-stream", album: name)
                            guard fresh else {
                                try ledger.forget(receipt)
                                throw BackupIssue("Файл уже существует. Будет повтор с новым именем.")
                            }
                            receipt.filename = filename
                        } else {
                            receipt.message = try await client.uploadBackup(url, chat: Int64(drive), topic: topic, owner: receipt.owner, retry: index[key] != nil)
                        }
                        try ledger.write(receipt)
                        live.insert(receipt.owner)
                        sent += 1
                        try await Task.sleep(for: .milliseconds(500))
                    }
                }
                try validate()
                if allowRemoval {
                    // A locked, empty or limited library cannot establish that an album disappeared.
                    let probe = PHFetchOptions()
                    probe.fetchLimit = 1
                    try validate(true)
                    guard PHAsset.fetchAssets(with: probe).count > 0 else {
                        throw BackupIssue("Медиатека пуста или недоступна. Копии сохранены.")
                    }
                    let records = ledger.records.values.sorted { $0.asset != nil && $1.asset == nil }
                    for (position, stored) in records.enumerated() where stored.confirmed {
                        if position % 64 == 0 { await Task.yield(); try validate(true) }
                        var item = stored
                        let selectedHere = allAlbums || selected.contains(item.album)
                        let active = live.contains(item.owner) || (item.asset == nil && topics.contains(item.topic))
                        let missing = selectedHere && !active && Self.confirmMissing(item)
                        switch item.reconcile(selected: selectedHere, complete: allowRemoval, missing: missing, now: Date()) {
                        case .keep: continue
                        case .persist: try ledger.write(item); continue
                        case .remove: break
                        }
                        try validate(true)
                        guard Self.confirmMissing(item) else {
                            item.missingSince = nil
                            try ledger.write(item)
                            continue
                        }
                        try validate(true)
                        if let filename = item.filename, http {
                            guard filename.hasPrefix(item.owner + ".") else { throw BackupIssue("Чужая копия.") }
                            try await login.removeManaged(album: item.name, filename: filename)
                        } else if let message = item.message, !http {
                            try await client.removeBackup(chat: Int64(drive), topic: item.topic,
                                                          message: message, owner: item.owner)
                        } else if !http && item.asset == nil {
                            guard !ledger.records.values.contains(where: {
                                $0.topic == item.topic && $0.asset != nil && $0.confirmed
                            }) else { continue }
                            guard try await client.removeEmptyAlbum(chat: Int64(drive), topic: item.topic) else { continue }
                        } else { continue }
                        try ledger.forget(item)
                        deleted += 1
                        try await Task.sleep(for: .milliseconds(500))
                    }
                } else {
                    for var item in Array(ledger.records.values) where item.missingSince != nil {
                        item.missingSince = nil
                        try ledger.write(item)
                    }
                }
                status = "Отправлено \(sent) · Пропущено \(skipped) · Удалено \(deleted)"
                let pending = ledger.records.values.compactMap(\.missingSince).filter { Date().timeIntervalSince($0) < 60 }
                if let latest = pending.max() {
                    status += " · На повторной проверке: \(pending.count)"
                    if automatic && allowRemoval {
                        let delay = max(1, min(61, Int(61 + latest.timeIntervalSinceNow)))
                        confirmation = Task { @MainActor [weak self, weak client] in
                            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
                            guard let self, let client, !Task.isCancelled,
                                  UIApplication.shared.applicationState == .active else { return }
                            self.confirmation = nil
                            self.resume(client)
                        }
                    }
                }
                if mirror && !allowRemoval { status += " · Удаление недоступно при ограниченном доступе." }
                if sent + deleted > 0 { SyncPreferences.report(success:true) }
                return true
            } catch is CancellationError {
                status = "Синхронизация остановлена."
                return false
            } catch {
                status = error.localizedDescription
                SyncPreferences.report(success:false)
                return false
            }
        }
    }

    private static func confirmMissing(_ item: Receipt) -> Bool {
        let albums = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [item.album], options: nil)
        guard let album = albums.firstObject else { return true }
        guard album.localizedTitle == item.name else { return false }
        guard let asset = item.asset else { return false }
        let options = PHFetchOptions()
        options.includeHiddenAssets = true
        let found = PHAsset.fetchAssets(withLocalIdentifiers: [asset], options: options)
        guard let original = found.firstObject else { return true }
        return !PHAsset.fetchAssets(in: album, options: options).contains(original)
    }

    private func digest(_ data: Data) -> String {
        SHA256.hash(data:data).map { String(format:"%02x",$0) }.joined()
    }

    private static func original(_ asset: PHAsset) async throws -> URL {
        let kind: PHAssetResourceType = asset.mediaType == .video ? .video : .photo
        guard let item = PHAssetResource.assetResources(for:asset).first(where: { $0.type == kind }) else {
            throw BackupIssue("Не удалось прочитать оригинал.")
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let name = (item.originalFilename as NSString).lastPathComponent
        guard !["",".","..","/"].contains(name) else { throw BackupIssue("Недопустимое имя.") }
        let file = folder.appendingPathComponent(name)
        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = true
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        do {
            try await withCheckedThrowingContinuation { (token: CheckedContinuation<Void,Error>) in
                PHAssetResourceManager.default().writeData(for: item, toFile: file, options: options) { error in
                    if let error { token.resume(throwing:error) } else { token.resume() }
                }
            }
            return file
        } catch { try? FileManager.default.removeItem(at:folder); throw error }
    }
}

struct BackupSettings: View {
    @ObservedObject var model: AlbumBackup
    let client: TDClient
    @State private var login = StorageLogin.read()
    @State private var allowed = false

    var body: some View {
        Form {
            Section {
                Text(model.status)
                if model.running {
                    ProgressView()
                    Button("Приостановить") { model.stop() }
                } else {
                    Button("Сохранить и запустить") {
                        if model.server {
                            do { _ = try login.endpoint(); try login.save() }
                            catch { model.status = error.localizedDescription; return }
                        }
                        model.begin(client)
                    }.disabled(!allowed)
                }
            }
            Section {
                Picker("Хранилище", selection:$model.server) {
                    Text("Telegram").tag(false)
                    Text("HTTPS").tag(true)
                }
                if model.server {
                    TextField("https://host:порт", text:$login.address)
                        .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                        .onChange(of: login.address) { _,_ in login.token = "" }
                    SecureField("Токен сервера",text:$login.token)
                }
                Toggle("Автоматически, в том числе в фоне", isOn:$model.automatic)
                    .onChange(of:model.automatic) { _,enabled in if !enabled { model.disable() } }
            } footer: {
                Text("При изменениях в медиатеке и открытии приложения GramDrive проверяет альбомы. Время фонового запуска определяет iOS. Telegram принимает фото и видео, HTTPS — только фото.")
            }.disabled(model.running)
            Section {
                Toggle("Повторять удаления на диске", isOn: $model.mirror)
            } footer: {
                Text("После двух полных проверок с интервалом от минуты удаление снимка из альбома или самого альбома затронет созданные приложением копии. В Telegram они попадут в корзину, на HTTPS-сервере удалятся безвозвратно. При ограниченном доступе удаление отключено. Снятие выбора альбома сохраняет его копии.")
            }.disabled(model.running)
            Section("Альбомы iPhone") {
                if allowed {
                    Toggle("Все, включая новые",isOn:$model.allAlbums)
                    if !model.allAlbums {
                        Toggle("Добавлять новые альбомы", isOn: $model.includeNew)
                        ForEach(model.albums, id:\.localIdentifier) { item in
                            let id = item.localIdentifier
                            Toggle(item.localizedTitle ?? "iPhone", isOn: Binding(get:{ model.selected.contains(id) },set:{ value in
                                if value { model.selected.insert(id) } else { model.selected.remove(id) }
                            }))
                        }
                    }
                } else {
                    Link("Доступ к фото", destination: URL(string:UIApplication.openSettingsURLString)!)
                }
            }.disabled(model.running)
        }.navigationTitle("Резервные копии")
            .task {
                let access = await PHPhotoLibrary.requestAuthorization(for:.readWrite)
                allowed = access == .authorized || access == .limited
                if allowed { model.load() }
            }
    }
}
