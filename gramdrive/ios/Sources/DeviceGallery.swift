import SwiftUI
import Photos
import PhotosUI
import Security
import CryptoKit
import ImageIO
import UniformTypeIdentifiers

struct DeviceGallery: View {
    let sendToTelegram: (URL, String) async throws -> Void
    init(sendToTelegram: @escaping (URL, String) async throws -> Void) {
        self.sendToTelegram = sendToTelegram
    }
    @Environment(\.scenePhase) private var scenePhase
    @State private var access = PHPhotoLibrary.authorizationStatus(for: .readWrite)
    @State private var albums: [PHAssetCollection] = []
    @State private var showAlbums = false
    @State private var backup = false
    @State private var revision = 0

    var body: some View {
        VStack(spacing: 12) {
            if access == .authorized || access == .limited {
                Picker("Раздел", selection: $showAlbums) {
                    Text("Все фото").tag(false)
                    Text("Альбомы").tag(true)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)
                if access == .limited {
                    settingsLink("Изменить доступ к фото")
                }
                if showAlbums {
                    if albums.isEmpty {
                        ContentUnavailableView("Нет доступных альбомов", systemImage: "rectangle.stack")
                    } else {
                        ScrollView {
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 12)], spacing: 18) {
                                ForEach(albums, id: \.localIdentifier) { album in
                                    NavigationLink {
                                        LibraryGrid(album: album, revision: revision)
                                            .navigationTitle(album.localizedTitle ?? "Альбом")
                                            .toolbar {
                                                ToolbarItem(placement: .topBarTrailing) {
                                                    AlbumBackupButton(album: album, sendToTelegram: sendToTelegram)
                                                }
                                            }
                                            .navigationBarTitleDisplayMode(.inline)
                                    } label: {
                                        AlbumCover(album: album)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }.padding(.horizontal)
                        }
                    }
                } else {
                    LibraryGrid(album: nil, revision: revision)
                }
            } else {
                ContentUnavailableView {
                    Label("Медиатека iPhone", systemImage: "photo.on.rectangle.angled")
                } description: {
                    Text("Разрешите просмотр фото или выберите снимки для отправки на сервер вручную.")
                } actions: {
                    if access == .notDetermined {
                        Button("Разрешить доступ") {
                            Task {
                                _ = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
                                reload()
                            }
                        }.buttonStyle(.borderedProminent)
                    } else {
                        settingsLink("Открыть настройки")
                    }
                    Button("Резервная копия") { backup = true }
                }
            }
        }
        .navigationTitle("Медиа")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Резервная копия", systemImage: "icloud.and.arrow.up") { backup = true }
            }
        }
        .sheet(isPresented: $backup) { PhotoBackupSheet(sendToTelegram: sendToTelegram) }
        .onAppear { reload() }
        .onChange(of: scenePhase) { _, phase in if phase == .active { reload() } }
    }

    private func settingsLink(_ label: String) -> some View {
        Button(label) {
            if let url = URL(string: UIApplication.openSettingsURLString) {
                UIApplication.shared.open(url)
            }
        }
        .font(.subheadline)
    }

    private func reload() {
        access = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        revision += 1
        guard access == .authorized || access == .limited else { albums = []; return }
        let result = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .any, options: nil)
        albums = result.objects(at: IndexSet(integersIn: 0..<result.count))
    }
}

private func imageAssets(_ album: PHAssetCollection?) -> PHFetchResult<PHAsset> {
    let options = PHFetchOptions()
    options.predicate = NSPredicate(format: "mediaType == %d", PHAssetMediaType.image.rawValue)
    options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
    if let album { return PHAsset.fetchAssets(in: album, options: options) }
    return PHAsset.fetchAssets(with: options)
}

private struct AlbumCover: View {
    let album: PHAssetCollection
    var body: some View {
        let images = imageAssets(album)
        Color.secondary.opacity(0.12).aspectRatio(1, contentMode: .fit)
            .overlay {
                if let cover = images.firstObject {
                    LibraryImage(asset: cover)
                } else {
                    Image(systemName: "photo.stack").font(.title)
                }
            }
            .overlay(alignment: .bottomLeading) {
                VStack(alignment: .leading) {
                    Text(album.localizedTitle ?? "Альбом").font(.headline).lineLimit(1)
                    Text("\(images.count)").font(.caption.bold())
                }
                .foregroundStyle(.white).padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(LinearGradient(colors: [.clear, .black.opacity(0.85)], startPoint: .top, endPoint: .bottom))
            }
            .clipShape(RoundedRectangle(cornerRadius: 18))
    }
}

private struct PhotoSelection: Identifiable {
    let asset: PHAsset
    var id: String { asset.localIdentifier }
}

private struct LibraryGrid: View {
    let album: PHAssetCollection?
    let revision: Int
    @State private var assets: PHFetchResult<PHAsset>?
    @State private var selection: PhotoSelection?

    var body: some View {
        Group {
            if let assets, assets.count > 0 {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 108), spacing: 4)], spacing: 4) {
                        ForEach(0..<assets.count, id: \.self) { i in
                            let asset = assets.object(at: i)
                            Button {
                                selection = PhotoSelection(asset: asset)
                            } label: {
                                Color.secondary.opacity(0.08).aspectRatio(1, contentMode: .fit)
                                    .overlay { LibraryImage(asset: asset).id(asset.localIdentifier) }
                                    .clipShape(RoundedRectangle(cornerRadius: 9))
                            }
                            .accessibilityLabel(asset.creationDate?.formatted() ?? "Фото")
                            .buttonStyle(.plain)
                        }
                    }.padding(.horizontal, 8)
                }
                .refreshable { assetsReload() }
            } else if assets == nil {
                ProgressView()
            } else {
                ContentUnavailableView("Нет фотографий", systemImage: "photo")
            }
        }
        .task(id: revision) { assetsReload() }
        .fullScreenCover(item: $selection, onDismiss: { assetsReload() }) { item in
            PhotoDetail(asset: item.asset)
        }
    }

    private func assetsReload() { assets = imageAssets(album) }
}

private struct LibraryImage: View {
    let asset: PHAsset
    var large = false
    @State private var image: UIImage?
    @State private var failed = false
    @State private var request: PHImageRequestID?

    var body: some View {
        GeometryReader { geo in
            ZStack {
                if let image {
                    Image(uiImage: image).resizable()
                        .aspectRatio(contentMode: large ? .fit : .fill)
                } else if failed {
                    Image(systemName: "icloud.slash")
                } else {
                    ProgressView()
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .clipped()
        }
        .onAppear {
            let options = PHImageRequestOptions()
            options.deliveryMode = .opportunistic
            options.isNetworkAccessAllowed = large
            let side: CGFloat = large ? 2560 : 540
            request = PHImageManager.default().requestImage(
                for: asset, targetSize: CGSize(width: side, height: side),
                contentMode: large ? .aspectFit : .aspectFill, options: options
            ) { result, info in
                if let result { image = result }
                else if info?[PHImageCancelledKey] as? Bool != true { failed = true }
            }
        }
        .onDisappear {
            if let request { PHImageManager.default().cancelImageRequest(request) }
        }
    }
}

private struct PhotoDetail: View {
    @Environment(\.dismiss) private var dismiss
    let asset: PHAsset
    @State private var confirm = false
    @State private var busy = false
    @State private var failure: String?

    var body: some View {
        NavigationStack {
            LibraryImage(asset: asset, large: true)
                .background(.black)
                .navigationTitle(asset.creationDate?.formatted(date: .abbreviated, time: .shortened) ?? "Фото")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Закрыть") { dismiss() }.disabled(busy)
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        if asset.canPerform(.delete) {
                            Button("Удалить", systemImage: "trash", role: .destructive) { confirm = true }
                                .disabled(busy)
                        }
                    }
                }
                .confirmationDialog("Удалить фото из медиатеки iPhone и iCloud?", isPresented: $confirm, titleVisibility: .visible) {
                    Button("Удалить фото", role: .destructive) {
                        busy = true
                        Task {
                            defer { busy = false }
                            do {
                                try await PHPhotoLibrary.shared().performChanges {
                                    PHAssetChangeRequest.deleteAssets([asset] as NSArray)
                                }
                                dismiss()
                            } catch {
                                failure = error.localizedDescription
                            }
                        }
                    }
                } message: {
                    Text("Фото попадёт в «Недавно удалённые» приложения «Фото». Копия на сервере останется.")
                }
                .alert("Не удалось удалить", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
                    Button("Закрыть") { failure = nil }
                } message: { Text(failure ?? "") }
        }.preferredColorScheme(.dark)
    }
}


private struct AlbumBackupButton: View {
    let album: PHAssetCollection
    let sendToTelegram: (URL, String) async throws -> Void
    @State private var show = false
    var body: some View {
        Button("Резервная копия", systemImage: "icloud.and.arrow.up") { show = true }
            .sheet(isPresented: $show) {
                PhotoBackupSheet(sendToTelegram: sendToTelegram, albumName: album.localizedTitle ?? "iPhone")
            }
    }
}

private struct BackupError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

private struct StorageLogin: Codable {
    var address = ""
    var token = ""

    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: (Bundle.main.bundleIdentifier ?? "GramDrive") + ".photos",
         kSecAttrAccount as String: "gramdrive"]
    }

    static func read() -> Self {
        var request = query
        request[kSecReturnData as String] = true
        var item: CFTypeRef?
        guard SecItemCopyMatching(request as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data,
              let credentials = try? JSONDecoder().decode(Self.self, from: data)
        else { return Self() }
        return credentials
    }

    func save() throws {
        let changes: [String: Any] = [
            kSecValueData as String: try JSONEncoder().encode(self),
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        var status = SecItemUpdate(Self.query as CFDictionary, changes as CFDictionary)
        if status == errSecItemNotFound {
            let item = Self.query.merging(changes) { _, value in value }
            status = SecItemAdd(item as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw BackupError("Не удалось сохранить ключ в связке ключей.") }
    }

    func endpoint() throws -> URL {
        guard let url = URL(string: address.trimmingCharacters(in: .whitespacesAndNewlines)),
              url.scheme?.lowercased() == "https", url.host?.isEmpty == false,
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
              url.path.isEmpty || url.path == "/" else {
            throw BackupError("Укажите адрес сервера в формате https://host:порт")
        }
        guard token.utf8.count >= 24 else { throw BackupError("Введите токен сервера длиной от 24 байт.") }
        return url
    }

    func upload(_ data: Data, filename: String, mime: String) async throws -> Bool {
        let target = try endpoint().appendingPathComponent("photos").appendingPathComponent(filename)
        var request = URLRequest(url: target, timeoutInterval: 300)
        request.httpMethod = "PUT"
        let credentials = Data("gramdrive:\(token)".utf8).base64EncodedString()
        request.setValue("Basic \(credentials)", forHTTPHeaderField: "Authorization")
        request.setValue(mime, forHTTPHeaderField: "Content-Type")
        request.setValue(String(data.count), forHTTPHeaderField: "Content-Length")
        let session = URLSession(configuration: .ephemeral, delegate: NoPhotoRedirect(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let (_, response) = try await session.upload(for: request, from: data)
        switch (response as? HTTPURLResponse)?.statusCode ?? 0 {
        case 201: return true
        case 412: return false
        case 401: throw BackupError("Сервер отклонил токен.")
        case 507: throw BackupError("Проверьте свободное место и права записи на сервере.")
        case let code: throw BackupError("Ответ сервера HTTP \(code)")
        }
    }
}

private final class NoPhotoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

private struct PhotoBackupSheet: View {
    @Environment(\.dismiss) private var dismiss
    let sendToTelegram: (URL, String) async throws -> Void
    var albumName = "iPhone"
    @State private var login = StorageLogin.read()
    @State private var telegram = true
    @State private var picked: [PhotosPickerItem] = []
    @State private var running = false
    @State private var completed = 0
    @State private var message = ""
    @State private var work: Task<Void, Never>?

    var body: some View {
        NavigationStack {
            Form {
                Section("Куда отправить") {
                    Picker("Хранилище", selection: $telegram) {
                        Text("Telegram").tag(true)
                        Text("Сервер").tag(false)
                    }.pickerStyle(.segmented)
                    if telegram {
                        LabeledContent("Альбом", value: albumName)
                    } else {
                        TextField("https://host:8787", text: Binding(
                            get: { login.address },
                            set: { login.address = $0; login.token = "" }
                        ))
                        .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                        SecureField("Токен сервера", text: $login.token)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                        Button("Сохранить в связке ключей") {
                            do {
                                _ = try login.endpoint()
                                try login.save()
                                message = "Настройки сохранены."
                            } catch { message = error.localizedDescription }
                        }
                    }
                }.disabled(running)
                Section {
                    PhotosPicker(selection: $picked, matching: .images, preferredItemEncoding: .current) {
                        Label("Выбрать фотографии", systemImage: "photo.on.rectangle")
                    }.disabled(running)
                    LabeledContent("Выбрано", value: "\(picked.count)")
                    if running {
                        ProgressView(value: Double(completed), total: Double(max(picked.count, 1)))
                        Button("Остановить", role: .cancel) { work?.cancel() }
                    } else {
                        Button("Отправить") {
                            running = true
                            completed = 0
                            message = ""
                            work = Task { await runBackup() }
                        }.disabled(picked.isEmpty)
                    }
                } footer: {
                    Text("Отправляются выбранные снимки. Для Live Photo сохраняется неподвижный кадр. До завершения оставьте приложение открытым.")
                }
                if !message.isEmpty { Text(message).font(.callout) }
            }
            .navigationTitle("Резервная копия")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Закрыть") { dismiss() }.disabled(running)
                }
            }
        }
        .interactiveDismissDisabled(running)
    }

    @MainActor private func runBackup() async {
        defer { running = false; work = nil }
        if !telegram {
            do { _ = try login.endpoint() }
            catch { message = error.localizedDescription; return }
        }
        var duplicates = 0
        var failed: [PhotosPickerItem] = []
        var lastFailure = ""
        for item in picked {
            if Task.isCancelled { break }
            do {
                if try await send(item) == false { duplicates += 1 }
            } catch {
                if Task.isCancelled { break }
                failed.append(item)
                lastFailure = error.localizedDescription
                if telegram { completed += 1; break }
            }
            completed += 1
        }
        let sent = completed - duplicates - failed.count
        picked = failed + Array(picked.dropFirst(completed))
        message = "Отправлено: \(sent). Уже на сервере: \(duplicates). Осталось: \(picked.count)."
        if !lastFailure.isEmpty { message += "\n\(lastFailure)" }
    }

    private func send(_ item: PhotosPickerItem) async throws -> Bool {
        guard let data = try await item.loadTransferable(type: Data.self),
              let src = CGImageSourceCreateWithData(data as CFData, nil),
              let identifier = CGImageSourceGetType(src),
              let type = UTType(identifier as String), let ext = type.preferredFilenameExtension else {
            throw BackupError("Не удалось прочитать изображение.")
        }
        try Task.checkCancellation()
        let filename = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() + "." + ext
        if telegram {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: folder) }
            let file = folder.appendingPathComponent(filename)
            try data.write(to: file, options: .atomic)
            try await sendToTelegram(file, albumName)
            return true
        }
        guard data.count <= 128 * 1024 * 1024 else { throw BackupError("Размер фото превышает 128 МиБ.") }
        return try await login.upload(data, filename: filename, mime: type.preferredMIMEType ?? "application/octet-stream")
    }
}
