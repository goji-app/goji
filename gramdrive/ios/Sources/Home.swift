import SwiftUI
import CoreText

extension Color {
    static func gram(_ day: Int, _ night: Int) -> Color {
        Color(uiColor: UIColor { traits in
            let n = traits.userInterfaceStyle == .dark ? night : day
            return UIColor(red: CGFloat(n >> 16) / 255, green: CGFloat((n >> 8) & 255) / 255,
                           blue: CGFloat(n & 255) / 255, alpha: 1)
        })
    }
    static let paper = gram(0xFAF7F1, 0x15131F)
    static let ink = gram(0x241D36, 0xFFF8F1)
    static let card = gram(0xFFFFFF, 0x221F30)
    static let coral = gram(0xB9323F, 0xFF9389)
    static let peach = gram(0xFFDFD5, 0x542535)
    static let lavender = gram(0xEAE2FC, 0x433362)
    static let honey = gram(0xFFE6B1, 0x503615)
}

func installBrand() {
    for weight in [400,500,600,700] {
        if let url = Bundle.main.url(forResource: "manrope_\(weight)", withExtension: "ttf") {
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        }
    }
    let bar = UINavigationBar.appearance()
    bar.largeTitleTextAttributes = [.font: UIFont(name: "Manrope-Bold", size: 30) ?? .boldSystemFont(ofSize: 30)]
    bar.titleTextAttributes = [.font: UIFont(name: "Manrope-Bold", size: 21) ?? .boldSystemFont(ofSize: 21)]
}

struct Horizon: View {
    var body: some View {
        Rectangle().fill(.clear).aspectRatio(1.42, contentMode: .fit)
            .overlay { Image("Horizon").resizable().scaledToFill() }
            .clipShape(UnevenRoundedRectangle(topLeadingRadius: 32, bottomLeadingRadius: 32,
                                              bottomTrailingRadius: 32, topTrailingRadius: 76))
            .overlay(alignment: .bottomLeading) {
                Image("GramMark").resizable().frame(width: 68, height: 68).padding(18)
            }
    }
}

private enum Panel: String, Identifiable {
    case transfers = "Передачи"
    case archived = "Архив", hidden = "Скрытые", offline = "Офлайн"
    case disks = "Диски", cloud = "Облачные альбомы", settings = "Настройки"
    case favorites = "Избранное", trash = "Корзина", backup = "Резервные копии"
    var id: String { rawValue }
}

struct Home: View {
    @ObservedObject var client: TDClient
    @ObservedObject var backup: AlbumBackup
    #if targetEnvironment(simulator)
    private let preview = Int(ProcessInfo.processInfo.environment["GRAM_PREVIEW_TAB"] ?? "") ?? -1
    #else
    private let preview = -1
    #endif
    @State private var selection = 0
    @State private var panel: Panel?
    @State private var cloudSearch = true
    @AppStorage("intro190") private var welcomed = false
    let settings: AnyView
    private var ready: Bool { client.state == "authorizationStateReady" }
    private let tabs = [("Фото","photo"),("Поиск","magnifyingglass"),("Коллекции","rectangle.stack"),("Файлы","folder")]

    var body: some View {
        Group {
            if welcomed || preview >= 0 {
                TabView(selection: $selection) {
                    page(0) {
                        DeviceGallery { url, album in
                            guard ready else { throw BackupIssue("Подключите Telegram через «Коллекции» → «Диски».") }
                            try await client.uploadPhoto(url, album: album)
                        }
                    }
                    page(1) {
                        VStack(spacing: 0) {
                            if ready {
                                Picker("Где искать", selection: $cloudSearch) {
                                    Text("Диск").tag(true)
                                    Text("На iPhone").tag(false)
                                }.pickerStyle(.segmented).padding(.horizontal)
                            }
                            if cloudSearch && ready { DriveSearch(client: client) }
                            else { LocalFiles(start: "search") }
                        }
                    }
                    page(2) { collections }
                    page(3) { LocalFiles() }
                }
                .onAppear { if tabs.indices.contains(preview) { selection = preview } }
                .safeAreaInset(edge: .bottom, spacing: 0) { dock }
                .sheet(item: $panel) { item in
                    NavigationStack {
                        Group {
                            switch item {
                            case .disks:
                                if ready { Drives(client: client) } else { SignIn(client: client) }
                            case .cloud:
                                if ready { CloudMedia(client: client) } else { SignIn(client: client) }
                            case .transfers: TransferCenter(client:client,transfers:client.transfers,backup:backup)
                            case .offline: LocalFiles(start:"offline")
                            case .archived, .hidden:
                                if ready { CloudShelf(client:client, section:item == .hidden ? "hidden" : "archived") }
                                else { SignIn(client: client) }
                            case .settings: settings
                            case .favorites:
                                if ready { CloudCollection(client: client, section: "favorites") } else { LocalFiles(start: "favorites") }
                            case .trash:
                                if ready { CloudCollection(client: client, section: "trash") } else { LocalFiles(start: "trash") }
                            case .backup: BackupSettings(model: backup, client: client)
                            }
                        }.toolbar {
                            ToolbarItem(placement: .cancellationAction) { Button("Готово") { panel = nil } }
                        }
                    }
                }
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        Horizon()
                        Text("GramDrive").font(.custom("Manrope-Bold", size: 44, relativeTo: .largeTitle))
                        Text("Ваши фотографии и файлы в личной группе Telegram. У каждого альбома своя тема.")
                        Button { welcomed = true; panel = .disks } label: {
                            Text("Начать").bold().frame(maxWidth: .infinity).padding(.vertical, 6)
                        }.buttonStyle(.borderedProminent).controlSize(.large).buttonBorderShape(.capsule)
                        Button("Открыть без входа") { welcomed = true }.frame(maxWidth: .infinity)
                    }.padding(26)
                }.background(Color.paper)
            }
        }.font(.custom("Manrope-Regular", size: 16, relativeTo: .body))
    }

    private func page<V: View>(_ n: Int, @ViewBuilder content: () -> V) -> some View {
        NavigationStack {
            content().scrollContentBackground(.hidden).background(Color.paper)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Menu {
                            Button("Диски", systemImage: "externaldrive") { panel = .disks }
                            Button("Облачные альбомы", systemImage: "cloud") { panel = .cloud }
                            Button("Резервные копии", systemImage: "arrow.triangle.2.circlepath") { panel = .backup }
                            Button("Корзина", systemImage: "trash") { panel = .trash }
                            Button("Настройки", systemImage: "gearshape") { panel = .settings }
                        } label: { Image("GramMark").resizable().frame(width: 33, height: 33) }
                            .accessibilityLabel("Меню GramDrive")
                    }
                }
        }.toolbar(.hidden, for: .tabBar).tag(n)
    }

    private var dock: some View {
        VStack(spacing: 4) {
            if backup.running {
                Button { panel = .backup } label: {
                    HStack { ProgressView(); Text(backup.status).lineLimit(1); Spacer(); Image(systemName: "chevron.up") }
                        .font(.footnote).padding(10).background(Color.peach, in: Capsule())
                }
            }
            HStack(spacing: 0) {
                ForEach(tabs.indices, id: \.self) { i in
                    Button { withAnimation(.snappy) { selection = i } } label: {
                        VStack(spacing: 4) {
                            Image(systemName: tabs[i].1).font(.system(size: 19, weight: .semibold))
                                .symbolVariant(selection == i ? .fill : .none)
                            Text(tabs[i].0).font(.custom("Manrope-SemiBold", size: 12, relativeTo: .caption))
                                .lineLimit(1).minimumScaleFactor(0.7)
                        }.frame(maxWidth: .infinity, minHeight: 54)
                            .foregroundStyle(selection == i ? Color.coral : Color.ink)
                            .background(selection == i ? Color.peach : Color.clear, in: Capsule())
                            .contentShape(Rectangle())
                    }.accessibilityAddTraits(selection == i ? .isSelected : [])
                }
            }.padding(5).background(Color.card, in: Capsule()).shadow(color: .black.opacity(0.12), radius: 12, y: 4)
        }.padding(.horizontal, 12).padding(.vertical, 5)
    }

    private var collections: some View {
        ScrollView {
            VStack(spacing: 16) {
                Button { panel = .disks } label: {
                    Horizon().overlay(alignment: .bottomTrailing) {
                        Label(ready ? "Диски" : "Подключить Telegram", systemImage:"cloud.fill")
                            .font(.headline).foregroundStyle(.white).padding(12)
                            .background(.black.opacity(0.64), in: Capsule()).padding(14)
                    }
                }
                LazyVGrid(columns: [GridItem(.flexible()),GridItem(.flexible())], spacing: 10) {
                    tile(.cloud, "photo.stack.fill", .lavender)
                    tile(.favorites, "star.fill", .honey)
                    tile(.offline, "arrow.down.circle.fill", .peach)
                    tile(.archived, "archivebox.fill", .card)
                    tile(.hidden, "eye.slash.fill", .lavender)
                    tile(.transfers, "arrow.up.arrow.down.circle.fill", .honey)
                    tile(.backup, "arrow.triangle.2.circlepath", .peach)
                    tile(.trash, "trash.fill", .card)
                }
                Button { panel = .settings } label: {
                    HStack { Label("Настройки", systemImage: "gearshape.fill"); Spacer(); Image(systemName:"chevron.right") }
                        .padding(18).background(Color.card, in: RoundedRectangle(cornerRadius: 22))
                }
            }.padding(16)
        }.navigationTitle("Коллекции")
    }

    private func tile(_ item: Panel, _ symbol: String, _ color: Color) -> some View {
        Button { panel = item } label: {
            VStack(alignment: .leading, spacing: 15) {
                Image(systemName: symbol).font(.title2)
                Text(item.rawValue).font(.headline).multilineTextAlignment(.leading).lineLimit(2, reservesSpace: true)
            }.foregroundStyle(Color.ink).frame(maxWidth: .infinity, alignment: .leading)
                .padding().background(color, in: RoundedRectangle(cornerRadius: 23))
        }
    }
}
