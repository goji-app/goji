import Foundation
import SwiftUI
import QuickLook
import UniformTypeIdentifiers

private struct LocalItem: Identifiable, Codable, Hashable {
    let id: UUID
    let name: String
    let parent: UUID?
    let isFolder: Bool
    var favorite = false
    var deletedAt: Date?

    var expiresAt: Date? { deletedAt?.addingTimeInterval(30 * 86_400) }
    var symbol: String {
        if isFolder { return "folder.fill" }
        let ext = (name as NSString).pathExtension
        guard let type = UTType(filenameExtension: ext) else { return "doc.fill" }
        if type.conforms(to: .image) { return "photo.fill" }
        if type.conforms(to: .movie) { return "film.fill" }
        if type.conforms(to: .audio) { return "music.note" }
        if type.conforms(to: .pdf) { return "doc.richtext.fill" }
        if type.conforms(to: .archive) { return "archivebox.fill" }
        return "doc.fill"
    }
}

private enum LocalDestination: Hashable {
    case folder(UUID)
    case favorites
    case trash
}

private enum LocalLibraryError: LocalizedError {
    case invalidName, duplicate, unavailable
    var errorDescription: String? {
        switch self {
        case .invalidName: return "Введите имя без символов / и :."
        case .duplicate: return "Такое имя уже занято в этой папке."
        case .unavailable: return "Папка недоступна. Вернитесь к списку файлов."
        }
    }
}

@MainActor
private final class LocalLibrary: ObservableObject {
    @Published private(set) var items: [UUID: LocalItem] = [:]
    @Published private(set) var ready = false
    @Published private(set) var importing = false
    @Published var error: String?

    private let root = URL.applicationSupportDirectory.appending(path: "LocalFiles", directoryHint: .isDirectory)
    private var index: URL { root.appending(path: "index.json") }

    func url(for item: LocalItem) -> URL {
        root.appending(path: item.id.uuidString).appending(component: item.name)
    }

    // Only the index records hierarchy. Moving or restoring an entire folder is one atomic write.
    private func commit(_ updated: [UUID: LocalItem]) throws {
        let data = try JSONEncoder().encode(updated)
        try data.write(to: index, options: .atomic)
        items = updated
    }

    func load() {
        guard !ready else { return }
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            if FileManager.default.fileExists(atPath: index.path) {
                items = try JSONDecoder().decode([UUID: LocalItem].self, from: Data(contentsOf: index))
            } else {
                try commit([:])
            }
            ready = true
            let children = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
            for url in children {
                guard let id = UUID(uuidString: url.lastPathComponent), items[id] == nil else { continue }
                try FileManager.default.removeItem(at: url)
            }
        } catch {
            self.error = error.localizedDescription
        }
        expire()
    }

    func isVisible(_ item: LocalItem) -> Bool {
        guard item.deletedAt == nil else { return false }
        var parent = item.parent
        while let id = parent {
            guard let folder = items[id], folder.deletedAt == nil else { return false }
            parent = folder.parent
        }
        return true
    }

    func contents(_ destination: LocalDestination?, query: String) -> [LocalItem] {
        let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches = items.values.filter { item in
            if !search.isEmpty && !item.name.localizedStandardContains(search) { return false }
            if destination == .trash { return item.deletedAt != nil }
            guard isVisible(item) else { return false }
            switch destination {
            case .favorites: return item.favorite
            case .folder(let id): return item.parent == id
            case nil: return !search.isEmpty || item.parent == nil
            case .trash: return false
            }
        }
        return matches.sorted { a, b in
            if let first = a.deletedAt, let second = b.deletedAt { return first > second }
            if a.isFolder != b.isFolder { return a.isFolder }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
    }

    private func validate(_ name: String, parent: UUID?) throws {
        guard !name.isEmpty, name != ".", name != "..", !name.contains("/"), !name.contains(":") else {
            throw LocalLibraryError.invalidName
        }
        if let parent {
            guard let folder = items[parent], folder.isFolder, isVisible(folder) else {
                throw LocalLibraryError.unavailable
            }
        }
        if items.values.contains(where: {
            $0.parent == parent && $0.deletedAt == nil && $0.name.caseInsensitiveCompare(name) == .orderedSame
        }) { throw LocalLibraryError.duplicate }
    }

    func createFolder(_ name: String, parent: UUID?) {
        do {
            let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
            try validate(clean, parent: parent)
            let item = LocalItem(id: UUID(), name: clean, parent: parent, isFolder: true)
            var next = items
            next[item.id] = item
            try commit(next)
        } catch { self.error = error.localizedDescription }
    }

    func importFiles(_ urls: [URL], parent: UUID?) async {
        guard !importing else { return }
        importing = true
        defer { importing = false }
        var failures: [String] = []
        for source in urls {
            let item = LocalItem(id: UUID(), name: source.lastPathComponent, parent: parent, isFolder: false)
            let target = url(for: item)
            let directory = target.deletingLastPathComponent()
            do {
                try validate(item.name, parent: parent)
                try await Task.detached(priority: .userInitiated) {
                    let granted = source.startAccessingSecurityScopedResource()
                    defer { if granted { source.stopAccessingSecurityScopedResource() } }
                    let manager = FileManager.default
                    try manager.createDirectory(at: directory, withIntermediateDirectories: true)
                    var coordinationError: NSError?
                    var copyError: Error?
                    NSFileCoordinator(filePresenter: nil).coordinate(readingItemAt: source, options: [], error: &coordinationError) { url in
                        do {
                            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                            guard values.isRegularFile == true, values.isSymbolicLink != true else {
                                throw CocoaError(.fileReadUnsupportedScheme)
                            }
                            try manager.copyItem(at: url, to: target)
                        } catch { copyError = error }
                    }
                    if let coordinationError { throw coordinationError }
                    if let copyError { throw copyError }
                }.value
                try validate(item.name, parent: parent)
                var next = items
                next[item.id] = item
                try commit(next)
            } catch {
                try? FileManager.default.removeItem(at: directory)
                failures.append("\(item.name) — \(error.localizedDescription)")
            }
        }
        if !failures.isEmpty { error = failures.joined(separator: "\n") }
    }

    func update(_ id: UUID, change: (inout LocalItem) -> Void) {
        guard var item = items[id] else { return }
        change(&item)
        var next = items
        next[id] = item
        do { try commit(next) } catch { self.error = error.localizedDescription }
    }

    func restore(_ item: LocalItem) {
        guard items[item.id]?.deletedAt != nil else { return }
        var next = items
        var current: LocalItem? = item
        while var entry = current {
            if entry.deletedAt != nil {
                if next.values.contains(where: {
                    $0.parent == entry.parent && $0.deletedAt == nil &&
                    $0.name.caseInsensitiveCompare(entry.name) == .orderedSame
                }) {
                    error = "Имя «\(entry.name)» уже занято. Освободите его перед восстановлением."
                    return
                }
                entry.deletedAt = nil
                next[entry.id] = entry
            }
            current = entry.parent.flatMap { next[$0] }
        }
        do { try commit(next) } catch { self.error = error.localizedDescription }
    }

    func expire() {
        guard ready else { return }
        let now = Date()
        let expired = items.values.filter { ($0.expiresAt ?? .distantFuture) <= now }
        if !expired.isEmpty { erase(expired) }
    }

    func erase(_ selected: [LocalItem]) {
        var ids = Set(selected.filter { items[$0.id]?.deletedAt != nil }.map(\.id))
        guard !ids.isEmpty else { return }
        let children = Dictionary(grouping: items.values, by: \.parent)
        var pending = Array(ids)
        while let id = pending.popLast() {
            for child in children[id] ?? [] where ids.insert(child.id).inserted {
                pending.append(child.id)
            }
        }
        let directories = ids.compactMap { items[$0] }.filter { !$0.isFolder }
            .map { url(for: $0).deletingLastPathComponent() }
        do {
            try commit(items.filter { !ids.contains($0.key) })
            for directory in directories where FileManager.default.fileExists(atPath: directory.path) {
                try FileManager.default.removeItem(at: directory)
            }
        } catch { self.error = error.localizedDescription }
    }
}

@MainActor
struct LocalFiles: View {
    @StateObject private var library = LocalLibrary()

    var body: some View {
        LocalDirectory(library: library, destination: nil)
            .navigationDestination(for: LocalDestination.self) { destination in
                LocalDirectory(library: library, destination: destination)
            }
    }
}

@MainActor
private struct LocalDirectory: View {
    @Environment(\.scenePhase) private var phase
    @ObservedObject var library: LocalLibrary
    let destination: LocalDestination?
    @State private var query = ""
    @State private var preview: URL?
    @State private var picking = false
    @State private var creating = false
    @State private var folderName = ""
    @State private var permanent: LocalItem?

    private var folder: UUID? {
        if case let .folder(id) = destination { return id }
        return nil
    }

    private var title: String {
        switch destination {
        case .favorites: return "Избранное"
        case .trash: return "Корзина"
        case .folder(let id): return library.items[id]?.name ?? "Папка"
        case nil: return "Файлы"
        }
    }

    var body: some View {
        let rows = library.contents(destination, query: query)
        List {
            if destination == nil && query.isEmpty {
                Section {
                    NavigationLink(value: LocalDestination.favorites) {
                        Label("Избранное", systemImage: "star.fill").foregroundStyle(.orange)
                    }
                    NavigationLink(value: LocalDestination.trash) {
                        Label("Корзина", systemImage: "trash")
                        Spacer()
                        Text(library.items.values.filter { $0.deletedAt != nil }.count, format: .number)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            Section {
                if !library.ready {
                    Button("Повторить загрузку") { library.load() }
                } else if rows.isEmpty {
                    emptyState
                }
                ForEach(rows) { item in
                    if destination == .trash {
                        trashRow(item)
                    } else {
                        fileRow(item)
                    }
                }
            } header: {
                if destination == .trash {
                    Text("Автоматическое удаление через 30 дней")
                } else if destination == nil && query.isEmpty {
                    Text("На этом iPhone")
                }
            }
        }
        .navigationTitle(title)
        .task(id: phase) {
            guard phase == .active else { return }
            library.load()
            while !Task.isCancelled {
                library.expire()
                do { try await Task.sleep(for: .seconds(60)) } catch { return }
            }
        }
        .searchable(text: $query, prompt: destination == nil ? "Поиск во всех папках" : "Поиск")
        .quickLookPreview($preview)
        .toolbar {
            if destination == nil || folder != nil {
                ToolbarItem(placement: .topBarTrailing) {
                    if library.importing {
                        ProgressView()
                    } else {
                        Menu {
                            Button("Импортировать", systemImage: "square.and.arrow.down") { picking = true }
                            Button("Новая папка", systemImage: "folder.badge.plus") {
                                folderName = ""
                                creating = true
                            }
                        } label: { Label("Добавить", systemImage: "plus.circle.fill") }
                        .disabled(!library.ready)
                    }
                }
            }
        }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.data], allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls): Task { await library.importFiles(urls, parent: folder) }
            case .failure(let error): library.error = error.localizedDescription
            }
        }
        .alert("Новая папка", isPresented: $creating) {
            TextField("Название", text: $folderName)
            Button("Создать") { library.createFolder(folderName, parent: folder) }
            Button("Отмена", role: .cancel) {}
        }
        .alert("Удалить навсегда?", isPresented: Binding(
            get: { permanent != nil }, set: { if !$0 { permanent = nil } }
        ), presenting: permanent) { item in
            Button("Удалить", role: .destructive) { library.erase([item]) }
            Button("Отмена", role: .cancel) {}
        } message: { item in
            Text(item.isFolder ? "Папка «\(item.name)» и всё её содержимое будут удалены." : "Файл «\(item.name)» будет удалён.")
        }
        .alert("Не удалось выполнить действие", isPresented: Binding(
            get: { library.error != nil }, set: { if !$0 { library.error = nil } }
        )) {
            Button("Закрыть", role: .cancel) {}
        } message: { Text(library.error ?? "") }
    }

    @ViewBuilder private var emptyState: some View {
        if !query.isEmpty {
            ContentUnavailableView.search(text: query)
        } else if destination == .trash {
            ContentUnavailableView("Корзина пуста", systemImage: "trash")
        } else if destination == .favorites {
            ContentUnavailableView("Нет избранного", systemImage: "star", description: Text("Смахните файл вправо, чтобы добавить его сюда."))
        } else {
            ContentUnavailableView {
                Label("Здесь пока пусто", systemImage: "folder")
            } description: {
                Text("Выберите документы в приложении «Файлы».")
            } actions: {
                Button("Импортировать файлы") { picking = true }.disabled(library.importing)
            }
        }
    }

    private func label(_ item: LocalItem) -> some View {
        HStack(spacing: 12) {
            Image(systemName: item.symbol)
                .font(.title3).foregroundStyle(Color.accentColor)
                .frame(width: 40, height: 40)
                .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
            Text(item.name).lineLimit(2).truncationMode(.middle).foregroundStyle(.primary)
            Spacer()
            if item.favorite { Image(systemName: "star.fill").foregroundStyle(.orange) }
        }
        .contentShape(Rectangle())
    }

    private func fileRow(_ item: LocalItem) -> some View {
        Group {
            if item.isFolder {
                NavigationLink(value: LocalDestination.folder(item.id)) { label(item) }
            } else {
                HStack {
                    Button { preview = library.url(for: item) } label: { label(item) }.buttonStyle(.plain)
                    ShareLink(item: library.url(for: item)) {
                        Label("Экспортировать", systemImage: "square.and.arrow.up").labelStyle(.iconOnly)
                    }.buttonStyle(.borderless)
                }
            }
        }
        .swipeActions(edge: .leading) { favoriteButton(item) }
        .swipeActions { trashButton(item) }
        .contextMenu {
            favoriteButton(item)
            trashButton(item)
        }
    }

    private func favoriteButton(_ item: LocalItem) -> some View {
        Button(item.favorite ? "Убрать из избранного" : "В избранное", systemImage: item.favorite ? "star.slash" : "star") {
            library.update(item.id) { $0.favorite.toggle() }
        }.tint(.orange)
    }

    private func trashButton(_ item: LocalItem) -> some View {
        Button("В корзину", systemImage: "trash", role: .destructive) {
            library.update(item.id) { $0.deletedAt = Date() }
        }
    }

    private func trashRow(_ item: LocalItem) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            label(item)
            if let expiry = item.expiresAt {
                TimelineView(.periodic(from: .now, by: 60)) { context in
                    let days = max(0, Int(ceil(expiry.timeIntervalSince(context.date) / 86_400)))
                    Text("Дней до удаления: \(days)").font(.caption).foregroundStyle(.secondary)
                }
            }
            HStack {
                Button("Восстановить") { library.restore(item) }
                Spacer()
                Button("Удалить навсегда", role: .destructive) { permanent = item }
            }.buttonStyle(.borderless).font(.subheadline)
        }.padding(.vertical, 4)
    }
}
