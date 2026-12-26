import SwiftUI
import Photos
import CryptoKit
import UniformTypeIdentifiers

struct BackupIssue: LocalizedError {
    let text: String
    init(_ text: String) { self.text = text }
    var errorDescription: String? { text }
}

@MainActor final class AlbumBackup: ObservableObject {
    @Published var status = "Нет активных передач"
    @Published var running = false
    @Published var albums: [PHAssetCollection] = []
    @Published var selected = Set(UserDefaults.standard.stringArray(forKey: "backup.selected") ?? [])
    @Published var allAlbums = UserDefaults.standard.bool(forKey: "backup.all")
    @Published var server = UserDefaults.standard.bool(forKey: "backup.server")
    @Published var automatic = UserDefaults.standard.bool(forKey: "backup.auto")
    private var task: Task<Void, Never>?
    private let defaults = UserDefaults.standard
    private var stopped = false

    func load() {
        var list = [PHAssetCollection]()
        PHAssetCollection.fetchAssetCollections(with: .album, subtype: .albumRegular, options: nil)
            .enumerateObjects { album, _, _ in list.append(album) }
        albums = list.sorted { ($0.localizedTitle ?? "") < ($1.localizedTitle ?? "") }
    }

    func resume(_ client: TDClient) {
        guard automatic, !running, server || client.state == "authorizationStateReady" else { return }
        guard server == defaults.bool(forKey: "backup.server"),
              allAlbums == defaults.bool(forKey: "backup.all"),
              selected == Set(defaults.stringArray(forKey: "backup.selected") ?? []) else { return }
        if !server && defaults.integer(forKey: "backup.drive") != defaults.integer(forKey: "GramDrive.selectedForum") {
            status = "Диск изменён. Подтвердите новый диск в резервных копиях."
            return
        }
        begin(client)
    }

    func disable() {
        automatic = false
        defaults.set(false, forKey: "backup.auto")
    }

    func stop() {
        guard running else { return }
        stopped = true
        status = "Остановка после текущего файла…"
    }

    func begin(_ client: TDClient) {
        guard !running else { return }
        let drive = defaults.integer(forKey: "GramDrive.selectedForum")
        guard server || (drive != 0 && client.state == "authorizationStateReady") else {
            status = "Сначала выберите диск в «Коллекциях»."; return
        }
        guard allAlbums || !selected.isEmpty else { status = "Выберите альбомы."; return }
        let permission = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        guard permission == .authorized || permission == .limited else {
            status = "Нужен доступ к медиатеке iPhone."; return
        }
        load()
        let login = StorageLogin.read()
        if server {
            do { _ = try login.endpoint() } catch { status = error.localizedDescription; return }
        }
        defaults.set(server, forKey: "backup.server")
        defaults.set(automatic, forKey: "backup.auto")
        defaults.set(drive, forKey: "backup.drive")
        defaults.set(allAlbums, forKey: "backup.all")
        defaults.set(Array(selected), forKey: "backup.selected")
        let groups = albums.filter { allAlbums || selected.contains($0.localIdentifier) }
        let http = server
        stopped = false
        running = true
        status = "Проверка альбомов…"
        task = Task {
            defer { running = false; task = nil }
            var sent = 0
            var skipped = 0
            do {
                guard !groups.isEmpty else { throw BackupIssue("Нет доступных пользовательских альбомов.") }
                for group in groups {
                    if stopped { break }
                    let name = group.localizedTitle ?? "iPhone"
                    let target = http ? login.address : String(drive)
                    if !http {
                        try await client.ensureAlbum(name, chat: Int64(drive))
                    }
                    let assets = PHAsset.fetchAssets(in: group, options: nil)
                    for i in 0..<assets.count {
                        if stopped { break }
                        let asset = assets.object(at:i)
                        guard asset.mediaType == .image || (!http && asset.mediaType == .video) else { continue }
                        status = "\(name) · \(i+1) из \(assets.count)"
                        let key = digest(Data([target,name,asset.localIdentifier].joined(separator:"\n").utf8))
                        let stamp = String(asset.modificationDate?.timeIntervalSince1970 ?? 0)
                        if defaults.string(forKey: key) == stamp { skipped += 1; continue }
                        let url = try await Self.original(asset)
                        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
                        if stopped { break }
                        if http {
                            let data = try Data(contentsOf: url, options: .mappedIfSafe)
                            guard data.count <= 128*1024*1024 else { throw BackupIssue("Размер снимка превышает 128 МиБ.") }
                            let ext = url.pathExtension.lowercased()
                            let fresh = try await login.upload(data, filename: digest(data) + "." + ext,
                                mime: UTType(filenameExtension: ext)?.preferredMIMEType ?? "application/octet-stream", album: name)
                            if fresh { sent += 1 } else { skipped += 1 }
                        } else {
                            guard drive == defaults.integer(forKey: "GramDrive.selectedForum") else {
                                throw BackupIssue("Диск изменился. Передача остановлена.")
                            }
                            try await client.uploadPhoto(url, album: name)
                            sent += 1
                        }
                        defaults.set(stamp, forKey:key)
                        try await Task.sleep(for: .milliseconds(500))
                    }
                }
                status = (stopped ? "Остановлено. " : "") + "Отправлено \(sent) · Пропущено \(skipped)"
            } catch { status = error.localizedDescription }
        }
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
                Toggle("При открытии приложения", isOn:$model.automatic)
                    .onChange(of:model.automatic) { _,enabled in if !enabled { model.disable() } }
            } footer: {
                Text("Передача идёт, пока GramDrive открыт. Telegram принимает фото и видео, HTTPS — только фото. Удаление на iPhone не стирает копии.")
            }.disabled(model.running)
            Section("Альбомы iPhone") {
                if allowed {
                    Toggle("Все, включая новые",isOn:$model.allAlbums)
                    if !model.allAlbums {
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
