import SwiftUI
import AVKit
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
    @State private var filter = GalleryFilter.all
    @State private var backup = false
    @State private var revision = 0

    var body: some View {
        VStack(spacing: 12) {
            if access == .authorized || access == .limited {
                HStack(spacing: 5) {
                    ForEach(GalleryFilter.allCases, id: \.self) { tab in
                        Button {
                            withAnimation(.easeInOut(duration: 0.18)) { filter = tab }
                        } label: {
                            Text(tab.rawValue).font(.subheadline.weight(.semibold))
                                .lineLimit(1).minimumScaleFactor(0.7)
                                .frame(maxWidth: .infinity, minHeight: 40)
                                .foregroundStyle(filter == tab ? Color(uiColor: .systemBackground) : .primary)
                                .background(filter == tab ? Color.primary : Color.secondary.opacity(0.1), in: Capsule())
                        }.buttonStyle(.plain)
                    }
                }.padding(.horizontal, 10)
                if access == .limited {
                    settingsLink("Изменить доступ к фото")
                }
                if filter == .albums {
                    if albums.isEmpty {
                        ContentUnavailableView("Нет доступных альбомов", systemImage: "rectangle.stack")
                    } else {
                        ScrollView {
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 12)], spacing: 18) {
                                ForEach(albums, id: \.localIdentifier) { album in
                                    NavigationLink {
                                        LibraryGrid(album: album, revision: revision, sendToTelegram: sendToTelegram)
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
                    LibraryGrid(album: nil, revision: revision, sendToTelegram: sendToTelegram, filter: filter).id(filter)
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

private func imageAssets(_ album: PHAssetCollection?, filter: GalleryFilter = .all) -> PHFetchResult<PHAsset> {
    let options = PHFetchOptions()
    if filter == .photos || filter == .videos {
        let type: PHAssetMediaType = filter == .videos ? .video : .image
        options.predicate = NSPredicate(format: "mediaType == %d", type.rawValue)
    } else {
        options.predicate = NSPredicate(format: "mediaType == %d OR mediaType == %d",
                                        PHAssetMediaType.image.rawValue, PHAssetMediaType.video.rawValue)
    }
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

private enum GalleryFilter: String, CaseIterable {
    case all = "Все", photos = "Фото", videos = "Видео", albums = "Альбомы"
}

private enum GalleryPeriod: String, CaseIterable {
    case day = "Дни", month = "Месяцы", year = "Годы"
    var component: Calendar.Component {
        switch self { case .day: return .day; case .month: return .month; case .year: return .year }
    }
    func label(_ date: Date) -> String {
        if date == .distantPast { return "Без даты" }
        switch self {
        case .day:
            if Calendar.current.isDateInToday(date) { return "Сегодня" }
            if Calendar.current.isDateInYesterday(date) { return "Вчера" }
            return date.formatted(.dateTime.day().month(.wide).year())
        case .month: return date.formatted(.dateTime.month(.wide).year())
        case .year: return date.formatted(.dateTime.year())
        }
    }
}

private struct MediaGroup: Identifiable {
    let id: Date
    let range: Range<Int>
}

private struct MediaIndex {
    let assets: [PHAsset]
    let groups: [MediaGroup]

    static func load(album: PHAssetCollection?, filter: GalleryFilter, period: GalleryPeriod) async -> Self {
        let result = imageAssets(album, filter: filter)
        let calendar = Calendar.current
        var rows: [PHAsset] = []
        var groups: [MediaGroup] = []
        var start = 0
        var current: Date?
        for i in 0..<result.count {
            if Task.isCancelled { break }
            let asset = result.object(at: i)
            let date = asset.creationDate.flatMap { calendar.dateInterval(of: period.component, for: $0)?.start } ?? Date.distantPast
            if date != current {
                if let current { groups.append(MediaGroup(id: current, range: start..<i)) }
                current = date
                start = i
            }
            rows.append(asset)
        }
        if let current { groups.append(MediaGroup(id: current, range: start..<rows.count)) }
        return Self(assets: rows, groups: groups)
    }
}

private struct PhotoSelection: Identifiable {
    let index: Int
    let assets: [PHAsset]
    var id: String { assets[index].localIdentifier }
}

private struct LibraryGrid: View {
    let album: PHAssetCollection?
    let revision: Int
    let sendToTelegram: (URL, String) async throws -> Void
    var filter: GalleryFilter = .all
    @State private var content: MediaIndex?
    @State private var period = GalleryPeriod.day
    @State private var columns = 3
    @State private var selection: PhotoSelection?
    @State private var chosen = Set<String>()
    @State private var choosing = false
    @State private var sending = false
    @State private var refresh = 0

    private var albumName: String { album?.localizedTitle ?? "iPhone" }
    private var key: String { "\(revision)/\(refresh)/\(period.rawValue)/\(filter.rawValue)" }

    var body: some View {
        VStack(spacing: 0) {
            controls
            if let content {
                if content.assets.isEmpty {
                    ContentUnavailableView(filter == .videos ? "Нет видео" : "Нет снимков", systemImage: "photo")
                } else {
                    ScrollView {
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: columns), spacing: 4) {
                            ForEach(content.groups) { group in
                                Section {
                                    ForEach(group.range, id: \.self) { i in
                                        cell(content.assets[i], index: i, media: content.assets)
                                    }
                                } header: {
                                    groupHeader(group, content.assets)
                                }
                            }
                        }.padding(.horizontal, 8)
                    }
                    .refreshable { refresh += 1 }
                    .simultaneousGesture(MagnifyGesture().onEnded { value in
                        if value.magnification > 1.15 { columns = max(2, columns - 1) }
                        if value.magnification < 0.85 { columns = min(7, columns + 1) }
                    })
                }
            } else {
                ProgressView().frame(maxHeight: .infinity)
            }
        }
        .task(id: key) {
            let next = await MediaIndex.load(album: album, filter: filter, period: period)
            guard !Task.isCancelled else { return }
            content = next
            if !chosen.isEmpty { chosen.formIntersection(next.assets.map(\.localIdentifier)) }
        }
        .fullScreenCover(item: $selection, onDismiss: { refresh += 1 }) { item in
            PhotoDetail(item: item, albumName: albumName, sendToTelegram: sendToTelegram)
        }
        .sheet(isPresented: $sending) {
            OriginalSender(
                assets: content?.assets.filter { chosen.contains($0.localIdentifier) } ?? [],
                album: albumName, send: sendToTelegram,
                onSent: { chosen.remove($0); if chosen.isEmpty { choosing = false } }
            )
        }
    }

    private var controls: some View {
        HStack {
            if choosing {
                Button("Отмена") { choosing = false; chosen.removeAll() }
                Spacer()
                Button("Отправить (\(chosen.count))", systemImage: "paperplane.fill") { sending = true }
                    .disabled(chosen.isEmpty)
            } else {
                Menu {
                    Picker("Группировка", selection: $period) {
                        ForEach(GalleryPeriod.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    Picker("Столбцы", selection: $columns) {
                        ForEach(2...7, id: \.self) { Text("\($0)").tag($0) }
                    }
                } label: { Label(period.rawValue, systemImage: "slider.horizontal.3") }
                Spacer()
                Button("Выбрать") { choosing = true }.disabled(content?.assets.isEmpty != false)
            }
        }.font(.subheadline.weight(.semibold)).padding(.horizontal).frame(minHeight: 44)
    }

    private func groupHeader(_ group: MediaGroup, _ media: [PHAsset]) -> some View {
        HStack {
            Text(period.label(group.id)).font(.title3.bold())
            Text("\(group.range.count)").font(.caption.bold()).padding(.horizontal, 8).padding(.vertical, 3)
                .background(.orange.opacity(0.18), in: Capsule())
            Spacer()
            Button {
                let ids = Set(group.range.map { media[$0].localIdentifier })
                choosing = true
                if ids.isSubset(of: chosen) { chosen.subtract(ids) } else { chosen.formUnion(ids) }
            } label: {
                Image(systemName: "checkmark.circle").frame(width: 44, height: 44)
            }.accessibilityLabel("Выбрать группу")
        }.padding(.leading, 7).padding(.top, 6)
    }

    private func cell(_ asset: PHAsset, index: Int, media: [PHAsset]) -> some View {
        let id = asset.localIdentifier
        let checked = chosen.contains(id)
        return Color.secondary.opacity(0.1).aspectRatio(1, contentMode: .fit)
            .overlay { LibraryImage(asset: asset).id(id).padding(checked ? 5 : 0) }
            .overlay(alignment: .bottomTrailing) {
                if asset.mediaType == .video {
                    let seconds = Int(asset.duration)
                    Label(String(format: "%d:%02d", seconds / 60, seconds % 60), systemImage: "play.fill")
                        .font(.caption2.bold()).foregroundStyle(.white).padding(4)
                        .background(.black.opacity(0.6), in: Capsule()).padding(3)
                }
            }
            .overlay(alignment: .topLeading) {
                if choosing {
                    Image(systemName: checked ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(.white).background(checked ? Color.accentColor : Color.black.opacity(0.35), in: Circle())
                        .padding(6)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 9))
            .contentShape(Rectangle())
            .onTapGesture {
                if !choosing { selection = PhotoSelection(index: index, assets: media) }
                else if checked { chosen.remove(id) } else { chosen.insert(id) }
            }
            .onLongPressGesture { choosing = true; chosen.insert(id) }
            .accessibilityLabel(asset.creationDate?.formatted() ?? "Медиа")
            .accessibilityAddTraits(.isButton)
    }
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

private struct LibraryVideo: View {
    let asset: PHAsset
    @State private var request: PHImageRequestID?
    @State private var player: AVPlayer?
    @State private var failed = false

    var body: some View {
        Group {
            if let player { VideoPlayer(player: player) }
            else if failed { ContentUnavailableView("Видео недоступно", systemImage: "video.slash") }
            else { ProgressView() }
        }
        .onAppear {
            let options = PHVideoRequestOptions()
            options.isNetworkAccessAllowed = true
            request = PHImageManager.default().requestPlayerItem(forVideo: asset, options: options) { item, info in
                DispatchQueue.main.async {
                    if let item {
                        let video = AVPlayer(playerItem:item)
                        video.isMuted = UserDefaults.standard.bool(forKey:"player.mute")
                        player = video
                        if UserDefaults.standard.bool(forKey:"player.auto") { video.play() }
                    }
                    else { failed = true }
                }
            }
        }
        .onDisappear {
            if let request { PHImageManager.default().cancelImageRequest(request) }
            player?.pause()
            player = nil
        }
    }
}

private struct PhotoDetail: View {
    @Environment(\.dismiss) private var dismiss
    @State private var media: [PHAsset]
    @State private var current: String
    let albumName: String
    let sendToTelegram: (URL, String) async throws -> Void
    @State private var confirm = false
    @State private var busy = false
    @State private var sending = false
    @State private var failure: String?

    init(item: PhotoSelection, albumName: String, sendToTelegram: @escaping (URL, String) async throws -> Void) {
        _media = State(initialValue: item.assets)
        _current = State(initialValue: item.id)
        self.albumName = albumName
        self.sendToTelegram = sendToTelegram
    }

    var body: some View {
        NavigationStack {
            if let index = media.firstIndex(where: { $0.localIdentifier == current }) {
                let asset = media[index]
                TabView(selection: $current) {
                    ForEach(media, id: \.localIdentifier) { entry in
                        Group {
                            if entry.mediaType == .video && current == entry.localIdentifier {
                                LibraryVideo(asset: entry)
                            } else {
                                LibraryImage(asset: entry, large: true)
                            }
                        }.tag(entry.localIdentifier)
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .never))
                .disabled(busy)
                .background(.black)
                .safeAreaInset(edge: .bottom) {
                    Text("\(index + 1) / \(media.count)").font(.caption.monospacedDigit()).padding(8)
                }
                .navigationTitle(asset.creationDate?.formatted(date: .abbreviated, time: .shortened) ?? "Медиа")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Закрыть") { dismiss() }.disabled(busy)
                    }
                    ToolbarItemGroup(placement: .topBarTrailing) {
                        Button("Отправить", systemImage: "paperplane") { sending = true }.disabled(busy)
                        if asset.canPerform(.delete) {
                            Button("Удалить", systemImage: "trash", role: .destructive) { confirm = true }
                                .disabled(busy)
                        }
                    }
                }
                .sheet(isPresented: $sending) {
                    OriginalSender(assets: [asset], album: albumName, send: sendToTelegram, onSent: { _ in })
                }
                .confirmationDialog("Удалить из медиатеки iPhone и iCloud?", isPresented: $confirm, titleVisibility: .visible) {
                    Button("Удалить", role: .destructive) { delete(asset, at: index) }
                } message: {
                    Text("Файл попадёт в «Недавно удалённые» приложения «Фото». Копия на сервере останется.")
                }
                .alert("Не удалось удалить", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
                    Button("Закрыть") { failure = nil }
                } message: { Text(failure ?? "") }
            }
        }.preferredColorScheme(.dark)
    }

    private func delete(_ asset: PHAsset, at index: Int) {
        busy = true
        Task { @MainActor in
            defer { busy = false }
            do {
                try await PHPhotoLibrary.shared().performChanges {
                    PHAssetChangeRequest.deleteAssets([asset] as NSArray)
                }
                if media.count == 1 { dismiss(); return }
                media.remove(at: index)
                current = media[min(index, media.count - 1)].localIdentifier
            } catch { failure = error.localizedDescription }
        }
    }
}

private struct OriginalSender: View {
    @Environment(\.dismiss) private var dismiss
    @State private var originals: [PHAsset]
    let album: String
    let send: (URL, String) async throws -> Void
    let onSent: (String) -> Void
    @State private var sent = 0
    @State private var running = false
    @State private var stop = false
    @State private var errorText = ""

    init(assets: [PHAsset], album: String, send: @escaping (URL, String) async throws -> Void,
         onSent: @escaping (String) -> Void) {
        _originals = State(initialValue: assets)
        self.album = album
        self.send = send
        self.onSent = onSent
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("Альбом", value: album)
                    LabeledContent("Отправлено", value: "\(sent) из \(originals.count)")
                    ProgressView(value: Double(sent), total: Double(max(1, originals.count)))
                    if running {
                        Button("Остановить после файла") { stop = true }.disabled(stop)
                    } else if sent < originals.count {
                        Button("Отправить оригиналы", systemImage: "paperplane.fill") {
                            running = true
                            Task { await upload() }
                        }
                    }
                } footer: {
                    Text("Фото и видео отправляются файлами на выбранный диск Telegram. Для Live Photo сохраняется неподвижный кадр. Оставьте приложение открытым.")
                }
                if !errorText.isEmpty { Text(errorText) }
            }
            .navigationTitle("Загрузка на диск")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Закрыть") { dismiss() }.disabled(running)
                }
            }
        }.presentationDetents([.medium, .large]).interactiveDismissDisabled(running)
    }

    @MainActor private func upload() async {
        stop = false
        errorText = ""
        defer { running = false }
        do {
            while sent < originals.count && !stop {
                let asset = originals[sent]
                let resourceType: PHAssetResourceType = asset.mediaType == .video ? .video : .photo
                guard let resource = PHAssetResource.assetResources(for: asset).first(where: { $0.type == resourceType }) else {
                    throw BackupError("Не удалось получить оригинал.")
                }
                let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
                defer { try? FileManager.default.removeItem(at: folder) }
                let name = (resource.originalFilename as NSString).lastPathComponent
                guard !name.isEmpty, ![".", "..", "/"].contains(name) else { throw BackupError("Недопустимое имя файла.") }
                let file = folder.appendingPathComponent(name)
                let options = PHAssetResourceRequestOptions()
                options.isNetworkAccessAllowed = true
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                    PHAssetResourceManager.default().writeData(for: resource, toFile: file, options: options) { error in
                        if let error { continuation.resume(throwing: error) }
                        else { continuation.resume() }
                    }
                }
                try await send(file, album)
                sent += 1
                onSent(asset.localIdentifier)
            }
        } catch { errorText = error.localizedDescription }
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

struct StorageLogin: Codable {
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

    private func managedURL(album: String?, filename: String) throws -> URL {
        var target = try endpoint().appendingPathComponent("photos")
        for segment in [album, filename].compactMap({ $0 }) {
            guard !segment.isEmpty, !segment.hasPrefix("."), segment.utf8.count <= 240,
                  segment == segment.trimmingCharacters(in: .whitespacesAndNewlines),
                  segment.rangeOfCharacter(from: CharacterSet(charactersIn: "/\\:*?\"<>|\0\r\n")) == nil
            else { throw BackupError("Сервер не поддерживает это имя файла или альбома.") }
        }
        if let album { target = target.appendingPathComponent("albums").appendingPathComponent(album) }
        target = target.appendingPathComponent(filename)
        return target
    }

    func removeManaged(album: String, filename: String) async throws {
        var request = URLRequest(url: try managedURL(album: album, filename: filename), timeoutInterval: 60)
        request.httpMethod = "DELETE"
        let credentials = Data("gramdrive:\(token)".utf8).base64EncodedString()
        request.setValue("Basic \(credentials)", forHTTPHeaderField: "Authorization")
        let session = URLSession(configuration: .ephemeral, delegate: NoPhotoRedirect(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let (_, response) = try await session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 204 else {
            throw BackupError("Сервер не подтвердил удаление копии.")
        }
    }

    func upload(_ data: Data, filename: String, mime: String, album: String? = nil) async throws -> Bool {
        let target = try managedURL(album: album, filename: filename)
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
