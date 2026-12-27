import Foundation
import SwiftUI
import QuickLook
import UniformTypeIdentifiers

private struct LocalItem: Identifiable, Codable, Hashable {
    let id: UUID
    var name: String
    var parent: UUID?
    let isFolder: Bool
    var favorite = false
    var deletedAt: Date?
    var addedAt: Date?
    var bytes: Int?
    var offline: Bool?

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

private enum LocalOrder: String, CaseIterable {
    case name = "Название"
    case date = "Дата добавления"
    case size = "Размер"
}

private enum LocalDestination: Hashable {
    case folder(UUID)
    case offline
    case favorites
    case trash
    case search
}

private enum LocalCategory: String, CaseIterable {
    case all = "Все", photos = "Фото", videos = "Видео", audio = "Аудио", documents = "Документы", archives = "Архивы", folders = "Папки"

    func matches(_ item: LocalItem) -> Bool {
        if self == .all { return true }
        switch item.symbol {
        case "photo.fill": return self == .photos
        case "film.fill": return self == .videos
        case "music.note": return self == .audio
        case "folder.fill": return self == .folders
        case "archivebox.fill": return self == .archives
        default: return self == .documents
        }
    }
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
    static let shared = LocalLibrary()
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

    func contents(_ destination: LocalDestination?, query: String, order: LocalOrder = .name, descending: Bool = false) -> [LocalItem] {
        let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches = items.values.filter { item in
            if !search.isEmpty && !item.name.localizedStandardContains(search) { return false }
            if destination == .trash { return item.deletedAt != nil }
            guard isVisible(item) else { return false }
            switch destination {
            case .offline: return item.offline == true
            case .favorites: return item.favorite
            case .search: return true
            case .folder(let id): return item.parent == id
            case nil: return !search.isEmpty || item.parent == nil
            case .trash: return false
            }
        }
        return matches.sorted { first, second in
            let a = descending ? second : first
            let b = descending ? first : second
            if let left = first.deletedAt, let right = second.deletedAt { return left > right }
            if first.isFolder != second.isFolder { return first.isFolder }
            if order == .date, a.addedAt != b.addedAt {
                return (a.addedAt ?? .distantPast) < (b.addedAt ?? .distantPast)
            }
            if order == .size, a.bytes != b.bytes { return (a.bytes ?? -1) < (b.bytes ?? -1) }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
    }

    private func validate(_ name: String, parent: UUID?, excluding: UUID? = nil) throws {
        guard !name.isEmpty, name != ".", name != "..", !name.utf8.contains(0), !name.contains("/"), !name.contains(":") else {
            throw LocalLibraryError.invalidName
        }
        if let parent {
            guard let folder = items[parent], folder.isFolder, isVisible(folder) else {
                throw LocalLibraryError.unavailable
            }
        }
        if items.values.contains(where: {
            $0.id != excluding && $0.parent == parent && $0.deletedAt == nil && $0.name.caseInsensitiveCompare(name) == .orderedSame
        }) { throw LocalLibraryError.duplicate }
    }

    func createFolder(_ name: String, parent: UUID?) {
        do {
            let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
            try validate(clean, parent: parent)
            let item = LocalItem(id: UUID(), name: clean, parent: parent, isFolder: true, addedAt: Date())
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
            var item = LocalItem(id: UUID(), name: source.lastPathComponent, parent: parent, isFolder: false, addedAt: Date())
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
                item.bytes = try? target.resourceValues(forKeys: [.fileSizeKey]).fileSize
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

    func saveOffline(_ source: URL, name: String) async throws {
        load()
        guard ready, !importing else { throw LocalLibraryError.unavailable }
        try validate(name, parent:nil)
        var item = LocalItem(id:UUID(), name:name, parent:nil, isFolder:false, addedAt:Date(), offline:true)
        let target = url(for:item)
        let directory = target.deletingLastPathComponent()
        do {
            try await Task.detached {
                let fm = FileManager.default
                try fm.createDirectory(at:directory,withIntermediateDirectories:true,
                    attributes:[.protectionKey:FileProtectionType.complete])
                var folder = directory
                var values = URLResourceValues()
                values.isExcludedFromBackup = true
                try folder.setResourceValues(values)
                try fm.copyItem(at:source,to:target)
                try fm.setAttributes([.protectionKey:FileProtectionType.complete],ofItemAtPath:target.path)
            }.value
            try validate(name,parent:nil)
            item.bytes = try target.resourceValues(forKeys:[.fileSizeKey]).fileSize
            var next = items
            next[item.id] = item
            try commit(next)
        } catch {
            try? FileManager.default.removeItem(at:directory)
            throw error
        }
    }

    func saveNote(_ existing: LocalItem?, parent: UUID?, name: String, text: String, original: String) throws {
        let data = Data(text.utf8)
        guard data.count <= 2097152 else { throw CocoaError(.fileReadTooLarge) }
        var item: LocalItem
        if let existing {
            guard let fresh = items[existing.id], fresh == existing, isVisible(fresh),
                  try Data(contentsOf:url(for:fresh)) == Data(original.utf8)
            else { throw LocalLibraryError.unavailable }
            item = fresh
        } else {
            guard !name.isEmpty else { throw LocalLibraryError.invalidName }
            let title = ["txt","md"].contains((name as NSString).pathExtension.lowercased()) ? name : name + ".txt"
            try validate(title,parent:parent)
            item = LocalItem(id:UUID(),name:title,parent:parent,isFolder:false,addedAt:Date())
        }
        let target = url(for:item)
        let dir = target.deletingLastPathComponent()
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
        do {
            try data.write(to:target,options:[.atomic,.completeFileProtection])
            item.bytes = data.count
            var next = items
            next[item.id] = item
            try commit(next)
        } catch {
            if existing == nil { try? FileManager.default.removeItem(at:dir) }
            else if (try? Data(contentsOf:target)) == data {
                try? Data(original.utf8).write(to:target,options:[.atomic,.completeFileProtection])
            }
            throw error
        }
    }

    func rename(_ id: UUID, to input: String) {
        guard var item = items[id], isVisible(item) else { return }
        let name = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard name != item.name else { return }
        do {
            try validate(name, parent: item.parent, excluding: id)
            let before = url(for: item)
            item.name = name
            let after = url(for: item)
            var next = items
            next[id] = item
            if !item.isFolder { try FileManager.default.moveItem(at: before, to: after) }
            do { try commit(next) } catch {
                if !item.isFolder { try FileManager.default.moveItem(at: after, to: before) }
                throw error
            }
        } catch { self.error = error.localizedDescription }
    }

    func includesAncestor(of item: LocalItem, in ids: Set<UUID>) -> Bool {
        var current = item.parent
        while let id = current {
            if ids.contains(id) { return true }
            current = items[id]?.parent
        }
        return false
    }

    func move(_ selected: [LocalItem], to parent: UUID?) {
        let ids = Set(selected.map(\.id))
        var next = items
        do {
            if let parent {
                guard let target = items[parent], !ids.contains(parent), !includesAncestor(of: target, in: ids) else {
                    throw LocalLibraryError.unavailable
                }
            }
            var names = Set<String>()
            for entry in selected where !includesAncestor(of: entry, in: ids) {
                guard let item = items[entry.id], isVisible(item) else { throw LocalLibraryError.unavailable }
                try validate(item.name, parent: parent, excluding: item.id)
                guard names.insert(item.name.folding(options: .caseInsensitive, locale: nil)).inserted else {
                    throw LocalLibraryError.duplicate
                }
                next[item.id]?.parent = parent
            }
            try commit(next)
        } catch { self.error = error.localizedDescription }
    }

    func update(_ selected: [LocalItem], rootsOnly: Bool = false, change: (inout LocalItem) -> Void) {
        let ids = Set(selected.map(\.id))
        var next = items
        for id in ids {
            guard var item = items[id], isVisible(item) else { continue }
            if rootsOnly && includesAncestor(of: item, in: ids) { continue }
            change(&item)
            next[id] = item
        }
        do { try commit(next) } catch { self.error = error.localizedDescription }
    }

    func restore(_ selected: [LocalItem]) {
        var next = items
        for item in selected {
            var current = next[item.id]
            while var entry = current {
                current = entry.parent.flatMap { next[$0] }
                guard entry.deletedAt != nil else { continue }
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
    private let start: LocalDestination?

    init(start: String = "") {
        switch start {
        case "offline": self.start = .offline
        case "favorites": self.start = .favorites
        case "trash": self.start = .trash
        case "search": self.start = .search
        default: self.start = nil
        }
    }

    var body: some View {
        LocalDirectory(library: .shared, destination: start)
            .navigationDestination(for: LocalDestination.self) { destination in
                LocalDirectory(library: .shared, destination: destination)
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
    @State private var note: LocalItem?
    @State private var writing = false
    @State private var creating = false
    @State private var folderName = ""
    @State private var permanent: [LocalItem] = []
    @State private var moving: [LocalItem] = []
    @State private var renaming: LocalItem?
    @State private var selecting = false
    @State private var selection = Set<UUID>()
    @State private var category = LocalCategory.all
    @State private var openFolder: UUID?
    @AppStorage("local.grid") private var grid = false
    @AppStorage("local.order") private var order = LocalOrder.name
    @AppStorage("local.descending") private var descending = false

    private var folder: UUID? {
        if case let .folder(id) = destination { return id }
        return nil
    }

    private var title: String {
        switch destination {
        case .offline: return "Офлайн"
        case .favorites: return "Избранное"
        case .trash: return "Корзина"
        case .search: return "Поиск"
        case .folder(let id): return library.items[id]?.name ?? "Папка"
        case nil: return "Файлы"
        }
    }

    var body: some View {
        let rows = library.contents(destination, query: query, order: order, descending: descending).filter { category.matches($0) }
        browser(rows)
            .navigationTitle(title)
            .searchable(text: $query, prompt: destination == nil || destination == .search ? "Поиск во всех папках" : "Поиск")
            .quickLookPreview($preview)
            .navigationDestination(item: $openFolder) { id in
                LocalDirectory(library: library, destination: .folder(id))
            }
            .onChange(of: rows.map(\.id)) { _, ids in selection.formIntersection(ids) }
            .toolbar { controls(rows) }
            .safeAreaInset(edge: .bottom) {
                if selecting { actions(rows.filter { selection.contains($0.id) }) }
            }
            .sheet(isPresented: Binding(get: { !moving.isEmpty }, set: { if !$0 { moving = [] } })) {
                LocalMovePicker(library: library, selected: moving) { parent in
                    library.move(moving, to: parent)
                    moving = []
                    finishSelection()
                }
            }
            .alert("Переименовать", isPresented: Binding(
                get: { renaming != nil }, set: { if !$0 { renaming = nil } }
            ), presenting: renaming) { item in
                TextField("Название", text: $folderName)
                Button("Сохранить") { library.rename(item.id, to: folderName) }
                Button("Отмена", role: .cancel) {}
            }
    }

    private func browser(_ rows: [LocalItem]) -> some View {
        List {
            if destination == .search {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack {
                        ForEach(LocalCategory.allCases, id: \.self) { option in
                            Button(option.rawValue) { category = option }
                                .buttonStyle(.borderedProminent)
                                .tint(category == option ? Color.accentColor : Color(uiColor: .secondarySystemGroupedBackground))
                                .foregroundStyle(category == option ? Color.white : Color.primary)
                        }
                    }
                }.listRowBackground(Color.clear).listRowInsets(EdgeInsets())
            }
            if destination == nil && query.isEmpty && !selecting {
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
                } else if grid && destination != .trash {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 125), spacing: 12)], spacing: 12) {
                        ForEach(rows) { item in tile(item) }
                    }.listRowBackground(Color.clear).listRowInsets(EdgeInsets())
                } else {
                    ForEach(rows) { item in
                        if selecting {
                            selectButton(item, compact: false)
                        } else if destination == .trash {
                            trashRow(item)
                        } else {
                            fileRow(item)
                        }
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
        .task(id: phase) {
            guard phase == .active else { return }
            library.load()
            while !Task.isCancelled {
                library.expire()
                do { try await Task.sleep(for: .seconds(60)) } catch { return }
            }
        }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.data], allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls): Task { await library.importFiles(urls, parent: folder) }
            case .failure(let error): library.error = error.localizedDescription
            }
        }
        .sheet(isPresented:$writing) { NoteEditor(library:library,item:note,parent:folder) }
        .alert("Новая папка", isPresented: $creating) {
            TextField("Название", text: $folderName)
            Button("Создать") { library.createFolder(folderName, parent: folder) }
            Button("Отмена", role: .cancel) {}
        }
        .alert("Удалить навсегда?", isPresented: Binding(
            get: { !permanent.isEmpty }, set: { if !$0 { permanent = [] } }
        ), presenting: permanent) { entries in
            Button("Удалить", role: .destructive) { library.erase(entries); finishSelection() }
            Button("Отмена", role: .cancel) {}
        } message: { entries in
            Text("Выбрано объектов: \(entries.count). Все вложенные файлы также будут удалены. Отменить это действие нельзя.")
        }
        .alert("Не удалось выполнить действие", isPresented: Binding(
            get: { library.error != nil }, set: { if !$0 { library.error = nil } }
        )) {
            Button("Закрыть", role: .cancel) {}
        } message: { Text(library.error ?? "") }
    }

    @ViewBuilder private var emptyState: some View {
        if destination == .search && query.isEmpty {
            ContentUnavailableView("Нет файлов", systemImage: "doc.text.magnifyingglass")
        } else if !query.isEmpty {
            ContentUnavailableView.search(text: query)
        } else if destination == .trash {
            ContentUnavailableView("Корзина пуста", systemImage: "trash")
        } else if destination == .favorites {
            ContentUnavailableView("Нет избранного", systemImage: "star", description: Text("Удерживайте файл и выберите «В избранное»."))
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

    @ToolbarContentBuilder
    private func controls(_ rows: [LocalItem]) -> some ToolbarContent {
        ToolbarItemGroup(placement: .topBarTrailing) {
            if selecting {
                Button(selection.count == rows.count ? "Снять все" : "Выбрать все") {
                    selection = selection.count == rows.count ? [] : Set(rows.map(\.id))
                }
                Button("Готово") { finishSelection() }
            } else {
                if destination == nil || folder != nil {
                    if library.importing {
                        ProgressView()
                    } else {
                        Menu {
                            Button("Новая заметка",systemImage:"square.and.pencil") { note = nil; writing = true }
                            Button("Импортировать", systemImage: "square.and.arrow.down") { picking = true }
                            Button("Новая папка", systemImage: "folder.badge.plus") {
                                folderName = ""
                                creating = true
                            }
                        } label: { Label("Добавить", systemImage: "plus.circle.fill") }
                        .disabled(!library.ready)
                    }
                }
                if destination != .trash {
                    Button { grid.toggle() } label: {
                        Label(grid ? "Список" : "Сетка", systemImage: grid ? "list.bullet" : "square.grid.2x2")
                    }
                }
                Menu {
                    Button("Выбрать", systemImage: "checkmark.circle") { selecting = true }
                        .disabled(rows.isEmpty)
                    if destination == .trash {
                        Button("Очистить корзину", systemImage: "trash", role: .destructive) {
                            permanent = rows
                        }.disabled(rows.isEmpty || !query.isEmpty)
                    } else {
                        Picker("Сортировка", selection: $order) {
                            ForEach(LocalOrder.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                        }.pickerStyle(.inline)
                        Picker("Порядок", selection: $descending) {
                            Text("По возрастанию").tag(false)
                            Text("По убыванию").tag(true)
                        }.pickerStyle(.inline)
                    }
                } label: { Label("Действия", systemImage: "ellipsis.circle") }
            }
        }
    }

    private func finishSelection() {
        selection.removeAll()
        selecting = false
    }

    private func actions(_ entries: [LocalItem]) -> some View {
        HStack(spacing: 18) {
            Text("Выбрано: \(entries.count)").font(.subheadline.bold())
            Spacer()
            Group {
                if destination == .trash {
                    Button("Восстановить", systemImage: "arrow.uturn.backward") {
                        library.restore(entries)
                        finishSelection()
                    }
                    Button("Удалить навсегда", systemImage: "trash.fill", role: .destructive) { permanent = entries }
                } else {
                    let allFavorites = entries.allSatisfy(\.favorite)
                    Button(allFavorites ? "Убрать из избранного" : "В избранное", systemImage: allFavorites ? "star.slash" : "star") {
                        library.update(entries) { $0.favorite = !allFavorites }
                        finishSelection()
                    }
                    if !entries.isEmpty && !entries.contains(where: \.isFolder) {
                        ShareLink(items: entries.map { library.url(for: $0) }) {
                            Label("Экспортировать", systemImage: "square.and.arrow.up")
                        }
                    }
                    Button("Переместить", systemImage: "folder") { moving = entries }
                    Button("В корзину", systemImage: "trash", role: .destructive) {
                        library.update(entries, rootsOnly: true) { $0.deletedAt = Date() }
                        finishSelection()
                    }
                }
            }.disabled(entries.isEmpty).labelStyle(.iconOnly).font(.title3)
        }.padding().background(.bar)
    }

    @ViewBuilder private func commands(_ item: LocalItem) -> some View {
        if !item.isFolder && ["txt","md"].contains((item.name as NSString).pathExtension.lowercased()) {
            Button("Изменить текст",systemImage:"square.and.pencil") { note = item; writing = true }
        }
        Button("Выбрать", systemImage: "checkmark.circle") {
            selecting = true
            selection = [item.id]
        }
        Button("Переименовать", systemImage: "pencil") {
            folderName = item.name
            renaming = item
        }
        Button("Переместить", systemImage: "folder") { moving = [item] }
        favoriteButton(item)
        if !item.isFolder {
            ShareLink(item: library.url(for: item)) { Label("Экспортировать", systemImage: "square.and.arrow.up") }
        }
        trashButton(item)
    }

    private func selectButton(_ item: LocalItem, compact: Bool) -> some View {
        Button {
            if !selection.insert(item.id).inserted { selection.remove(item.id) }
        } label: {
            HStack {
                Image(systemName: selection.contains(item.id) ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(Color.accentColor)
                if compact { tileLabel(item) } else { label(item) }
            }.contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    private func tileLabel(_ item: LocalItem) -> some View {
        VStack(spacing: 10) {
            Image(systemName: item.symbol).font(.system(size: 40))
                .foregroundStyle(item.isFolder ? Color.accentColor : Color.indigo)
            Text(item.name).font(.subheadline.weight(.medium))
                .lineLimit(2, reservesSpace: true).truncationMode(.middle).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .overlay(alignment: .topTrailing) {
            if item.favorite { Image(systemName: "star.fill").foregroundStyle(.orange).font(.caption) }
        }
        .contentShape(Rectangle())
    }

    private func tile(_ item: LocalItem) -> some View {
        Group {
            if selecting {
                selectButton(item, compact: true)
            } else {
                Button {
                    if item.isFolder { openFolder = item.id } else { preview = library.url(for: item) }
                } label: { tileLabel(item) }
                    .buttonStyle(.plain)
                    .contextMenu { commands(item) }
            }
        }
        .padding(12)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18))
    }

    private func label(_ item: LocalItem) -> some View {
        HStack(spacing: 12) {
            Image(systemName: item.symbol)
                .font(.title3).foregroundStyle(Color.accentColor)
                .frame(width: 40, height: 40)
                .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
            VStack(alignment: .leading, spacing: 3) {
                Text(item.name).lineLimit(2).truncationMode(.middle).foregroundStyle(.primary)
                HStack {
                    if let bytes = item.bytes { Text(ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)) }
                    if let added = item.addedAt { Text(added, style: .date) }
                }.font(.caption).foregroundStyle(.secondary)
            }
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
        .contextMenu { commands(item) }
    }

    private func favoriteButton(_ item: LocalItem) -> some View {
        Button(item.favorite ? "Убрать из избранного" : "В избранное", systemImage: item.favorite ? "star.slash" : "star") {
            library.update([item]) { $0.favorite.toggle() }
        }.tint(.orange)
    }

    private func trashButton(_ item: LocalItem) -> some View {
        Button("В корзину", systemImage: "trash", role: .destructive) {
            library.update([item]) { $0.deletedAt = Date() }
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
                Button("Восстановить") { library.restore([item]) }
                Spacer()
                Button("Удалить навсегда", role: .destructive) { permanent = [item] }
            }.buttonStyle(.borderless).font(.subheadline)
        }.padding(.vertical, 4)
    }
}

@MainActor
private struct LocalMovePicker: View {
    @ObservedObject var library: LocalLibrary
    let selected: [LocalItem]
    let onMove: (UUID?) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var path: [UUID] = []

    var body: some View {
        NavigationStack(path: $path) {
            folders(nil)
                .navigationDestination(for: UUID.self) { id in folders(id) }
        }
    }

    private func folders(_ parent: UUID?) -> some View {
        let ids = Set(selected.map(\.id))
        let targets = library.contents(parent.map { .folder($0) }, query: "").filter {
            $0.isFolder && !ids.contains($0.id) && !library.includesAncestor(of: $0, in: ids)
        }
        return List {
            Section("Выберите папку") {
                ForEach(targets) { folder in
                    NavigationLink(value: folder.id) {
                        Label(folder.name, systemImage: "folder.fill")
                    }
                }
                if targets.isEmpty { Text("Нет доступных подпапок").foregroundStyle(.secondary) }
            }
        }
        .navigationTitle(parent.flatMap { library.items[$0]?.name } ?? "На этом iPhone")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Отмена") { dismiss() }
            }
        }
        .safeAreaInset(edge: .bottom) {
            Button("Переместить сюда") { onMove(parent) }
                .buttonStyle(.borderedProminent)
                .disabled(selected.allSatisfy { $0.parent == parent })
                .padding()
        }
    }
}

@MainActor func saveOfflineCopy(_ url: URL, name: String) async throws {
    try await LocalLibrary.shared.saveOffline(url,name:name)
}

@MainActor private struct NoteEditor: View {
    let library: LocalLibrary
    let item: LocalItem?
    let parent: UUID?
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var text = ""
    @State private var original = ""
    @State private var ready = false
    @State private var error = ""

    var body: some View {
        NavigationStack {
            VStack {
                if item == nil { TextField("Название",text:$title).font(.headline) }
                if !error.isEmpty { Text(error).foregroundStyle(.red) }
                TextEditor(text:$text).disabled(!ready)
                Text("\(text.count) симв.").font(.caption).foregroundStyle(.secondary)
            }.padding()
            .navigationTitle(item?.name ?? "Заметка")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) { Button("Отмена") { dismiss() } }
                ToolbarItem(placement:.confirmationAction) {
                    Button("Сохранить") {
                        do {
                            try library.saveNote(item,parent:parent,name:title.trimmingCharacters(in:.whitespacesAndNewlines),text:text,original:original)
                            dismiss()
                        } catch { self.error = error.localizedDescription }
                    }.disabled(!ready)
                }
            }
            .task {
                if let item {
                    let url = library.url(for:item)
                    guard let size = try? url.resourceValues(forKeys:[.fileSizeKey]).fileSize,
                          size <= 2097152, let value = try? String(contentsOf:url,encoding:.utf8)
                    else { error = "Поддерживается текст UTF-8 до 2 МиБ."; return }
                    original = value
                    text = value
                }
                ready = true
            }
        }.interactiveDismissDisabled(text != original)
    }
}
