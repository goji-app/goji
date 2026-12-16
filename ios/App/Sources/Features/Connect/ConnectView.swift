import SwiftUI

/// «Главная» «Goji Expressive» (Material 3 Expressive) — по ConnectScreen.kt Android 1.0.117:
/// шапка (Goji и сеть), глобус, кнопка-«печенье» с заголовком и строкой статуса, плитка скорости с
/// мини-графиком, плитки «Качество канала» и «Подписка», карточка узла со строкой журнала сети.
struct ConnectView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var vpn: VPNController
    @EnvironmentObject private var store: SubscriptionStore
    @EnvironmentObject private var pings: PingService
    @EnvironmentObject private var network: NetworkMonitor
    @Environment(\.scenePhase) private var scenePhase
    @State private var isVisible = false
    @StateObject private var quality = QualityProbe()
    @ObservedObject private var journal = NetworkJournal.shared

    @AppStorage("flow.reduced") private var reduced = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var responseWave: CGFloat = 1
    @State private var fireworks: Date?
    @State private var details = false

    private func connectionLight(_ tint: Color) -> some View {
        let path = RoundedRectangle(cornerRadius: 65, style: .continuous)
        return ZStack {
            if vpn.phase == .connecting || vpn.phase == .disconnecting {
                path.stroke(tint.opacity(0.28), lineWidth: 1)
                if !reduced && !reduceMotion && scenePhase == .active {
                    TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { tick in
                        let progress = CGFloat((tick.date.timeIntervalSinceReferenceDate / 1.18).truncatingRemainder(dividingBy: 1))
                        let stroke = StrokeStyle(lineWidth: 2.6, lineCap: .round)
                        ZStack {
                            path.trim(from: progress, to: min(1, progress + 0.32)).stroke(tint, style: stroke)
                            if progress > 0.68 {
                                path.trim(from: 0, to: progress - 0.68).stroke(tint, style: stroke)
                            }
                        }.shadow(color: tint.opacity(0.45), radius: 4)
                    }
                }
            } else if vpn.phase == .connected && !reduced && !reduceMotion {
                path.stroke(tint, lineWidth: 2).padding(-12 * responseWave)
                    .opacity(Double(1 - responseWave))
            }
        }
        .padding(-4)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func halo(_ color: Color, progress: Double) -> some View {
        Canvas { ctx, size in
            ctx.translateBy(x: size.width / 2, y: size.height / 2)
            for i in 0..<3 {
                var ring = ctx
                ring.rotate(by: .degrees(-21 + Double(i) * 16))
                let rx = size.width * (0.43 - CGFloat(i) * 0.063)
                let ry = size.height * (0.30 + CGFloat(i) * 0.055)
                let ink = i == 1 ? Color(red: 0.61, green: 0.55, blue: 1) : color
                let bounds = CGRect(x: -rx, y: -ry, width: 2 * rx, height: 2 * ry)
                for n in 0..<4 {
                    let oval = Path(ellipseIn: bounds.insetBy(dx: CGFloat(n)*2, dy: -CGFloat(n)*2))
                    ring.stroke(oval, with: .color(ink.opacity(n == 0 ? 0.68 : 0.12)), lineWidth: 0.9)
                }
                let angle = (progress + Double(i)*0.337 + 0.04) * 2 * Double.pi
                let x = rx * CGFloat(cos(angle))
                let y = ry * CGFloat(sin(angle))
                for r in [CGFloat(9), CGFloat(3)] {
                    let dot = Path(ellipseIn: CGRect(x:x-r,y:y-r,width:r*2,height:r*2))
                    ring.fill(dot, with: .color(ink.opacity(r > 4 ? 0.18 : 1)))
                }
            }
        }
        .allowsHitTesting(false)
    }

    private func tile(_ icon: String,_ title: String) -> some View {
        VStack(spacing:4) {
            Image(systemName:icon).foregroundStyle(GojiColor.primary)
            Text(title).font(.caption.bold()).lineLimit(1).minimumScaleFactor(0.7)
        }.frame(maxWidth:.infinity,minHeight:48).background(GlassSurface())
    }
    private var quickAccess: some View {
        HStack(spacing:6) {
            NavigationLink { JournalView() } label: { tile("bolt.fill",AppLanguage.isRussian ? "Журнал" : "Log") }
            NavigationLink { LeakCheckView() } label: { tile("shield.fill",AppLanguage.isRussian ? "Утечки" : "Leaks") }
            Button { details = false; model.tab = .settings } label: { tile("globe",AppLanguage.isRussian ? "Режим" : "Mode") }
            Button { details = false; model.tab = .subscription } label: { tile("tag.fill",AppLanguage.isRussian ? "Подписка" : "Plan") }
        }.buttonStyle(.plain)
    }

    var body: some View {
        let state = homeState
        GeometryReader { geo in
            Group {
                polarHome(geo.size)
                    .toolbarBackground(Color(red: 0.016, green: 0.07, blue: 0.16), for: .tabBar)
                    .toolbarBackground(.visible, for: .tabBar)
                    .toolbarColorScheme(.dark, for: .tabBar)
            }
            .overlay(alignment: .top) {
                if let banner = currentBanner {
                    BannerView(text: banner.text, kind: banner.kind, action: errorAction) { dismissBanner() }
                        .background(GojiColor.glassStrong).padding(10)
                } else if store.subscription == nil && store.subscriptionLoaded {
                    NoSubscriptionCard().padding(10)
                }
            }
        }
        .background(GlassBackdrop())
        .animation(reduced || reduceMotion ? nil : .easeInOut(duration: 0.35), value: state)
        .toolbar(.hidden, for: .navigationBar)
        .contextMenu {
            Button { Task { await store.refresh() } } label: {
                Label(AppLanguage.isRussian ? "Обновить подписку" : "Refresh subscription", systemImage: "arrow.clockwise")
            }
        }
        .onAppear {
            isVisible = true
            updateMonitoring()
        }
        .onDisappear {
            isVisible = false
            updateMonitoring()
        }
        .onChange(of: vpn.phase) { phase in
            updateMonitoring()
            if phase == .connected && !reduceMotion && !reduced {
                withAnimation(.easeOut(duration: 0.76)) { responseWave = 1 }
            } else {
                responseWave = phase == .connecting ? 0 : 1
            }
        }
        .onChange(of: scenePhase) { phase in
            updateMonitoring()
        }
    }

    private var polarMint: Color { Color(red: 0.51, green: 1, blue: 0.88) }
    private var polarNight: Color { Color(red: 0.016, green: 0.07, blue: 0.16) }
    private var polarMoving: Bool { !reduceMotion && !reduced && scenePhase == .active && isVisible }
    private var polarStatus: String {
        if vpn.phase == .disconnecting { return AppLanguage.isRussian ? "Отключаем VPN" : "Disconnecting" }
        if vpn.phase == .connecting { return AppLanguage.isRussian ? "Подключаем VPN" : "Connecting" }
        if vpn.phase == .connected { return AppLanguage.isRussian ? "Защита включена" : "Protection on" }
        return AppLanguage.isRussian ? "Защита выключена" : "Protection off"
    }

    private var polarHeader: some View {
        HStack(spacing: 0) {
            Group {
                Button { details = true } label: {
                    HStack(spacing: 5) {
                        GojiBrand().frame(width: 34, height: 34)
                        (Text("Goji ") + Text("Orbit").foregroundColor(polarMint))
                            .font(.headline.bold()).lineLimit(1).minimumScaleFactor(0.7)
                    }
                }
            }
            Spacer()
            Group {
                Button { model.tab = .subscription } label: {
                    Group {
                        if let sub = store.subscription {
                            Text(AppLanguage.isRussian ? "✧  \(sub.daysLeft) дн." : "✧  \(sub.daysLeft) days")
                        } else { Text(L("tab.subscription")) }
                    }
                    .font(.caption.bold()).lineLimit(1).minimumScaleFactor(0.7)
                    .padding(.horizontal, 12).padding(.vertical, 9)
                    .foregroundStyle(Color(red: 1, green: 0.87, blue: 0.6))
                    .background(Color.brown.opacity(0.36), in: Capsule())
                }
            }
        }.buttonStyle(.plain)
    }

    private func polarPower(_ diameter: CGFloat) -> some View {
        let on = vpn.phase == .connected
        let colors: [Color] = on ? [Color.white, polarMint, .teal] : [.indigo, polarNight]
        return VStack(spacing: 6) {
            Text(polarStatus).font(.system(size: diameter < 95 ? 21 : 27,weight:.bold))
                .lineLimit(1).minimumScaleFactor(0.8)
            Group {
                if on, let since = vpn.connectedSince {
                    HStack { Circle().frame(width:7,height:7); Text(since, style:.timer).fixedSize() }
                } else if vpn.phase != .disconnecting { Text(buttonText) }
            }.foregroundStyle(polarMint).font(.system(size:14,weight:.semibold)).monospacedDigit()
            ZStack {
                TimelineView(.animation(minimumInterval: 1.0/30, paused: !polarMoving)) { tick in
                    let progress = polarMoving ? tick.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 12) / 12 : 0
                    halo(polarMint, progress: progress)
                }
                Circle().stroke(polarMint.opacity(0.65),lineWidth:1).frame(width:diameter*1.14,height:diameter*1.14)
                Button { Task { await vpn.toggle() } } label: {
                    Image(systemName:"power").font(.system(size:diameter*0.42,weight:.medium))
                        .foregroundStyle(on ? polarNight : Color.white)
                        .frame(width:diameter,height:diameter)
                        .background(RadialGradient(colors:colors,center:.center,startRadius:0,endRadius:diameter*0.62),in:Circle())
                        .overlay(Circle().stroke(polarMint,lineWidth:1))
                        .shadow(color:polarMint.opacity(on ? 0.56 : 0.14),radius:25)
                        .overlay { connectionLight(polarMint) }
                }
                .buttonStyle(.plain).accessibilityLabel(buttonText)
                .disabled(vpn.phase == .disconnecting || (store.nodes.isEmpty && vpn.phase == .disconnected))
            }.frame(width:diameter*2.52,height:diameter*1.56)
        }
    }

    private func polarMetric(_ name: String,_ value: String) -> some View {
        VStack(alignment:.leading,spacing:4) {
            Text(name).font(.caption).foregroundStyle(Color.white.opacity(0.8))
            Text(vpn.phase == .connected ? value : "—").font(.subheadline.bold()).monospacedDigit()
        }.lineLimit(1).minimumScaleFactor(0.7)
    }

    private var polarStats: some View {
        let ru = AppLanguage.isRussian
        let units = ru ? " МБ/с" : " MB/s"
        return Button { details = true } label: {
            HStack {
                polarMetric(ru ? "Пинг" : "Ping", quality.pingMs.map { String($0) + (ru ? " мс" : " ms") } ?? "—")
                Spacer()
                polarMetric(ru ? "↓ Загрузка" : "↓ Download",String(format:"%.1f",vpn.downBytesPerSec / 1_000_000) + units)
                Spacer()
                polarMetric(ru ? "↑ Отдача" : "↑ Upload",String(format:"%.1f",vpn.upBytesPerSec / 1_000_000) + units)
            }.frame(minHeight: 44).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    private func polarDock(_ wide: Bool) -> some View {
        let layout = wide ? AnyLayout(HStackLayout(spacing:16)) : AnyLayout(VStackLayout(spacing:8))
        return layout {
            HStack(spacing: 5) {
                Button { model.tab = .servers } label: {
                    HStack {
                        VStack(alignment:.leading,spacing:4) {
                            Text([codeLabel,counter].filter { !$0.isEmpty }.joined(separator:" · ")).font(.caption)
                            Text(store.selectedNode?.displayName ?? "—").font(.headline).lineLimit(2).minimumScaleFactor(0.75)
                        }
                        Spacer()
                    }.frame(minHeight:44).contentShape(Rectangle()).layoutPriority(1)
                }
                ForEach([-1,1],id:\.self) { step in
                    Button { nextNode(step) } label: {
                        Image(systemName:step<0 ? "chevron.left" : "chevron.right")
                            .frame(width:44,height:44).overlay(Circle().stroke(.white.opacity(0.2)))
                    }.disabled(vpn.phase != .disconnected || store.nodes.count<2)
                }
            }
            if !wide { Divider().overlay(Color.white.opacity(0.18)) }
            polarStats
        }.buttonStyle(.plain).padding(.horizontal,16).padding(.vertical,11)
            .background(polarNight.opacity(0.93),in:RoundedRectangle(cornerRadius:22))
            .overlay(RoundedRectangle(cornerRadius:22).stroke(.white.opacity(0.15)))
    }

    private func polarHome(_ size: CGSize) -> some View {
        let wide = size.width > size.height
        let diameter = min(144, min(size.width*0.33,size.height*(wide ? 0.205 : 0.18)))
        return ZStack {
            Image(wide ? "PolarisDesktop" : "PolarisPhone").resizable()
                .frame(width:size.width,height:size.height)
                .saturation(homeState == 2 ? 1 : 0.3)
                .brightness(homeState == 0 ? -0.16 : 0)
                .accessibilityHidden(true)
            PolarisSky(moving:polarMoving,salvo:fireworks,wide:wide)
            Button {
                let timestamp = Date()
                fireworks = timestamp
                let duration: UInt64 = polarMoving ? 4_500_000_000 : 2_300_000_000
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: duration)
                    if fireworks == timestamp { fireworks = nil }
                }
            } label: { Color.clear.frame(width:size.width*0.2,height:size.height*0.18).contentShape(Rectangle()) }
                .buttonStyle(.plain).position(x:size.width*0.25,y:size.height*(wide ? 0.66 : 0.59))
                .accessibilityLabel(AppLanguage.isRussian ? "Салют Годжи" : "Goji fireworks")
            VStack(spacing:0) {
                polarHeader
                Group {
                    polarPower(diameter).padding(.top,max(0,size.height*0.11-44))
                    Spacer(minLength:0)
                    polarDock(wide)
                }
            }.padding(.horizontal,14).padding(.bottom,10)
        }
        .frame(width:size.width,height:size.height).background(polarNight.ignoresSafeArea())
        .foregroundStyle(Color.white)
        .orbitSheet(isPresented: $details, maxHeight: 420) {
            NavigationStack {
                VStack {
                    SpeedSparkline(down:vpn.downHistory,up:vpn.upHistory).frame(height:100)
                    quickAccess
                }.padding().toolbar { Button(L("tab.home")) { details = false } }
            }
        }
    }

    private func updateMonitoring() {
        let active = isVisible && scenePhase == .active
        vpn.setStatsVisible(active)
        quality.setActive(active && vpn.phase == .connected)
    }

    // MARK: - Состояние главной (макет 9a)

    /// 0 — выкл, 1 — подключение, 2 — в сети.
    private var homeState: Int {
        switch vpn.phase {
        case .connected: return 2
        case .connecting, .disconnecting: return 1
        case .disconnected: return 0
        }
    }

    private var codeLabel: String { displayGeo?.code ?? store.selectedNode?.codeLabel ?? "—" }

    private var counter: String {
        guard let id = store.selectedNode?.id, let i = store.nodes.firstIndex(where: { $0.id == id }) else { return "" }
        return "\(i + 1) / \(store.nodes.count)"
    }

    private var stateTag: String {
        switch homeState {
        case 2: return AppLanguage.isRussian ? "В ТУННЕЛЕ" : "IN TUNNEL"
        case 1: return AppLanguage.isRussian ? "ПОДКЛЮЧЕНИЕ" : "CONNECTING"
        default: return AppLanguage.isRussian ? "НЕТ ЗАЩИТЫ" : "NO PROTECTION"
        }
    }

    private var buttonText: String {
        switch homeState {
        case 2: return AppLanguage.isRussian ? "ОТКЛЮЧИТЬ" : "DISCONNECT"
        case 1: return AppLanguage.isRussian ? "ОТМЕНА" : "CANCEL"
        default: return AppLanguage.isRussian ? "ВКЛЮЧИТЬ" : "CONNECT"
        }
    }

    private var titleText: String {
        switch homeState {
        case 2:
            let name = displayGeo?.displayName ?? (AppLanguage.isRussian ? "надёжное место" : "a safe place")
            return AppLanguage.isRussian ? "Ты в сети: \(name)" : "You're online: \(name)"
        case 1: return AppLanguage.isRussian ? "Подключаем…" : "Connecting…"
        default: return AppLanguage.isRussian ? "Без защиты" : "Not protected"
        }
    }

    private var subtitleText: String {
        switch homeState {
        case 2: return AppLanguage.isRussian ? "Провайдер видит только шифр. Держит тебя в сети" : "Your provider sees only ciphertext"
        case 1: return AppLanguage.isRussian ? "Ищем лучший путь до узла" : "Finding the best path to the node"
        default: return AppLanguage.isRussian ? "Провайдер видит всё, что ты открываешь" : "Your provider sees everything you open"
        }
    }

    /// Тап по коду страны: следующий узел списка (пока не идёт подключение).
    private func nextNode(_ step: Int = 1) {
        guard vpn.phase == .disconnected, store.nodes.count > 1 else { return }
        let i = store.nodes.firstIndex(where: { $0.id == store.selectedNode?.id }) ?? -1
        store.select(store.nodes[(i + step + store.nodes.count) % store.nodes.count].id)
        Haptics.light()
    }

    private func row<V: View>(_ label: String, line: Color, mut: Color, @ViewBuilder value: () -> V) -> some View {
        VStack(spacing: 0) {
            Rectangle().fill(line).frame(height: 1)
            HStack(spacing: 0) {
                Text(label).font(GojiFont.mono(13)).foregroundStyle(mut).frame(width: 96, alignment: .leading)
                value()
                Spacer(minLength: 0)
            }
            .padding(.vertical, 10)
        }
    }

    // MARK: - Состояние

    private var globeStatus: GlobeView.Status {
        switch vpn.phase {
        case .connected: return .on
        case .connecting, .disconnecting: return .connecting
        case .disconnected: return .off
        }
    }

    /// Страна для глобуса/заголовка: реальная по IP (если известна), иначе по названию узла.
    private var displayGeo: CountryGeo? {
        if let actual = vpn.actualCountry, let geo = CountryGeoLookup.find(actual) { return geo }
        return store.selectedNode?.geo
    }

    /// Неактивная подписка — частая причина «не подключается» (как Android).
    private var subscriptionInactive: Bool { store.subscription?.isActive == false }

    private var currentBanner: (text: String, kind: NetworkMonitor.Banner.Kind)? {
        if let error = vpn.lastError {
            // Понятная причина над техническим текстом ошибки.
            let hint = subscriptionInactive ? L("error.hint.subscription") : L("error.hint.server")
            return ("\(hint)\n\(error)", .warning)
        }
        if let banner = network.banner { return (banner.text, banner.kind) }
        if let actual = vpn.actualCountry, let node = store.selectedNode, let nodeGeo = node.geo,
           let actualGeo = CountryGeoLookup.find(actual), actualGeo.country != nodeGeo.country {
            if node.isLTE { return (L("banner.lte_only_jam"), .info) }
            return (L("banner.actual_country", actualGeo.displayName, node.displayName), .info)
        }
        return nil
    }

    /// Кнопка следующего шага у ошибки подключения: пользователи сами не разбираются, что делать.
    private var errorAction: BannerView.Action? {
        guard vpn.lastError != nil else { return nil }
        if subscriptionInactive {
            return .init(title: L("error.action.plans")) { model.tab = .subscription }
        }
        return .init(title: L("error.action.server")) { model.tab = .servers }
    }

    private func dismissBanner() {
        if vpn.lastError != nil { vpn.lastError = nil } else { network.banner = nil }
    }

    // MARK: - Блоки

    /// Шапка: плашка Goji и плашка сети (глушение — на тёплой подложке).
    private var header: some View {
        let (text, color, tint): (String, Color, Color) = {
            switch network.state {
            case .wifi: return (L("net.wifi"), GojiColor.tealDeep, GojiColor.chip)
            case .cellular: return (L("net.cellular"), GojiColor.textSecondary, GojiColor.chip)
            case .jammed: return (L("net.jammed"), GojiColor.jamText, GojiColor.jamBg)
            }
        }()
        return HStack {
            HStack(spacing: 8) {
                GojiBrand()
                    .scaledToFit()
                    .padding(4)
                    .frame(width: 28, height: 28)
                    .background(Circle().fill(GojiColor.textPrimary))
                Text("Goji")
                    .font(GojiFont.manrope(14, .bold))
                    .foregroundStyle(GojiColor.textPrimary)
            }
            .padding(.leading, 4)
            .padding(.trailing, 12)
            .padding(.vertical, 4)
            .background(Capsule().fill(GojiColor.chip))
            .accessibilityHidden(true)
            Spacer()
            HStack(spacing: 7) {
                Circle().fill(color).frame(width: 8, height: 8)
                Text(text).font(GojiFont.manrope(12, .bold, relativeTo: .caption))
            }
            .foregroundStyle(color)
            .padding(.horizontal, 13)
            .frame(height: 34)
            .background(Capsule().fill(tint))
            .accessibilityElement(children: .combine)
        }
    }

    private var headline: some View {
        let node = store.selectedNode
        let title: String
        let subtitle: String
        let dot: Color
        switch vpn.phase {
        case .connected:
            let place = displayGeo.map { AppLanguage.isRussian ? $0.ruPrep : $0.displayName } ?? L("connect.fallback_place")
            title = L("connect.headline.on", place)
            subtitle = L("connect.subline.on", node?.displayName ?? "")
            dot = GojiColor.teal
        case .connecting, .disconnecting:
            title = L("connect.headline.connecting")
            subtitle = L("connect.subline.connecting", node?.displayName ?? "")
            dot = GojiColor.warning
        case .disconnected:
            title = L("connect.headline.off")
            subtitle = L("connect.subline.off")
            dot = GojiColor.outline
        }
        return VStack(spacing: 2) {
            Text(title)
                .font(GojiFont.manrope(22, .bold, relativeTo: .title2))
                .foregroundStyle(GojiColor.textPrimary)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .contentTransition(.opacity)
            HStack(spacing: 7) {
                Circle().fill(dot).frame(width: 7, height: 7)
                Text(subtitle)
                    .font(GojiFont.manrope(12, .semibold, relativeTo: .caption))
                    .foregroundStyle(GojiColor.textSecondary)
                    .lineLimit(1)
                if vpn.phase == .connected, let since = vpn.connectedSince {
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        Text("· " + Self.elapsed(from: since, to: context.date))
                            .font(GojiFont.manrope(13, .bold).monospacedDigit())
                            .foregroundStyle(GojiColor.textPrimary)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }

    /// «Скорость сейчас»: ↓ крупно, ↑ мелко и мини-график последних ~30 с.
    private var speedCard: some View {
        GlassCard(padding: 16) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(L("connect.speed_now"))
                        .font(GojiFont.manrope(12, .semibold, relativeTo: .caption))
                        .foregroundStyle(GojiColor.textSecondary)
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.down").font(.system(size: 14, weight: .bold)).foregroundStyle(GojiColor.teal)
                        Text(String(format: "%.1f", vpn.downBytesPerSec / 1_000_000))
                            .font(GojiFont.manrope(22, .bold, relativeTo: .title2).monospacedDigit())
                            .foregroundStyle(GojiColor.textPrimary)
                        Image(systemName: "arrow.up").font(.system(size: 11, weight: .bold)).foregroundStyle(GojiColor.terracotta)
                            .padding(.leading, 6)
                        Text(L("speed.mb", String(format: "%.1f", vpn.upBytesPerSec / 1_000_000)))
                            .font(GojiFont.manrope(13, .semibold).monospacedDigit())
                            .foregroundStyle(GojiColor.textSecondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
                SpeedSparkline(down: vpn.phase == .connected ? vpn.downHistory : [], up: vpn.phase == .connected ? vpn.upHistory : [])
                    .frame(width: 108, height: 40)
            }
        }
        .accessibilityElement(children: .combine)
    }

    /// «Качество канала»: оценка 0…100 по медиане задержки и потерям за последнюю минуту.
    private var qualityTile: some View {
        let (label, color): (String, Color) = {
            guard let score = quality.score else { return ("", GojiColor.textSecondary) }
            if score >= 85 { return (L("quality.excellent"), GojiColor.teal) }
            if score >= 65 { return (L("quality.good"), GojiColor.teal) }
            if score >= 45 { return (L("quality.fair"), GojiColor.warning) }
            return (L("quality.poor"), GojiColor.danger)
        }()
        let detail: String = {
            if let ping = quality.pingMs {
                return quality.lossPct == 0 ? L("quality.ping", ping) : L("quality.ping_loss", ping, quality.lossPct)
            }
            if quality.score != nil { return L("quality.noreply") }
            return vpn.phase == .connected ? L("quality.measuring") : L("quality.off")
        }()
        return GlassCard(padding: 14) {
            VStack(alignment: .leading, spacing: 3) {
                Text(L("quality.title"))
                    .font(GojiFont.manrope(12, .semibold, relativeTo: .caption))
                    .foregroundStyle(GojiColor.textSecondary)
                    .lineLimit(1)
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(quality.score.map { String($0) } ?? "—")
                        .font(GojiFont.manrope(26, .extraBold, relativeTo: .title).monospacedDigit())
                        .foregroundStyle(color)
                    if !label.isEmpty {
                        Text(label)
                            .font(GojiFont.manrope(12.5, .bold, relativeTo: .caption))
                            .foregroundStyle(GojiColor.textPrimary)
                    }
                }
                Text(detail)
                    // Число задержки — не мельче вторичного текста карточки (заголовок — 12),
                    // semibold (1.0.132).
                    .font(GojiFont.manrope(12, .semibold, relativeTo: .caption))
                    .foregroundStyle(GojiColor.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
        }
        .accessibilityElement(children: .combine)
    }

    /// «Подписка»: остаток дней крупно, 5 полосок (меньше недели — тёплые, меньше трёх дней —
    /// красные), дата окончания и трафик.
    private var subscriptionTile: some View {
        let sub = store.subscription
        let days = sub?.daysLeft ?? 0
        let barColor = days < 3 ? GojiColor.danger : (days < 7 ? GojiColor.terracotta : GojiColor.teal)
        let filled = Self.subscriptionBars(days)
        let until = sub?.expireDate.map { L("subtile.until", DateParsing.shortDate($0)) } ?? L("subtile.until", "—")
        return Button {
            model.tab = .subscription
        } label: {
            GlassCard(padding: 14) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(L("subtile.title"))
                        .font(GojiFont.manrope(12, .semibold, relativeTo: .caption))
                        .foregroundStyle(GojiColor.textSecondary)
                    HStack(spacing: 8) {
                        Text(Plural.form(days, "days"))
                            .font(GojiFont.manrope(20, .extraBold, relativeTo: .title3))
                            .foregroundStyle(GojiColor.textPrimary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                        Spacer(minLength: 0)
                        HStack(alignment: .bottom, spacing: 3) {
                            ForEach(0..<5, id: \.self) { i in
                                Capsule()
                                    .fill(i < filled ? barColor : GojiColor.track)
                                    .frame(width: 5, height: CGFloat(8 + i * 2))
                            }
                        }
                    }
                    Text(sub.map { until + " · " + trafficText($0) } ?? until)
                        .font(GojiFont.manrope(11, .medium, relativeTo: .caption2))
                        .foregroundStyle(GojiColor.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
    }

    /// Узел + «Журнал сети» — одна карточка: строка узла открывает «Серверы», строка журнала —
    /// журнал сети.
    private var nodeAndJournalCard: some View {
        let todayStart = NetworkJournal.dayStart(daysAgo: 0)
        let switches = journal.events.filter { $0.at >= todayStart && $0.kind.isSwitch }.count
        let last = journal.events.last.map { Self.time.string(from: $0.at) }
        let line = (switches == 0 ? L("journal.home.none") : L("journal.home.count", switches)) + (last.map { L("journal.home.last", $0) } ?? "")
        return VStack(spacing: 0) {
            Button {
                model.tab = .servers
            } label: {
                HStack(spacing: 12) {
                    Text(store.selectedNode?.flag ?? "🌐")
                        .font(.system(size: 19))
                        .frame(width: 38, height: 38)
                        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(GojiColor.chip))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(store.selectedNode?.displayName ?? L("connect.node.none"))
                            .font(GojiFont.manrope(14, .bold))
                            .foregroundStyle(GojiColor.textPrimary)
                            .lineLimit(1)
                        if let geo = store.selectedNode?.geo {
                            Text(geo.displayName)
                                .font(GojiFont.manrope(11.5, .medium, relativeTo: .caption))
                                .foregroundStyle(GojiColor.textSecondary)
                        }
                    }
                    Spacer()
                    if let id = store.selectedNode?.id, let ms = pings.pings[id] { PingLabel(ms: ms) }
                    Image(systemName: "chevron.right")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(GojiColor.textSecondary)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint(L("connect.node.a11y"))
            Rectangle().fill(GojiColor.hair).frame(height: 2)
            NavigationLink {
                JournalView()
            } label: {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.shield.fill")
                            .font(.system(size: 13))
                            .foregroundStyle(GojiColor.tealDeep)
                        Text(L("journal.title"))
                            .font(GojiFont.manrope(14, .bold))
                            .foregroundStyle(GojiColor.textPrimary)
                    }
                    HStack(spacing: 6) {
                        Text(line)
                            .font(GojiFont.manrope(11.5, .semibold, relativeTo: .caption))
                            .foregroundStyle(GojiColor.tealDeep)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(GojiColor.tealDeep)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.top, 10)
                .padding(.bottom, 11)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .background(GlassSurface(radius: 26))
        .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
    }

    private func trafficText(_ sub: SubscriptionInfo) -> String {
        let used = Double(sub.traffic?.usedBytes ?? 0) / 1_000_000_000
        if sub.traffic?.isUnlimited ?? true {
            return L("connect.traffic.unlimited", String(format: "%.1f", used))
        }
        let quota = Double(sub.traffic?.limitBytes ?? 0) / 1_000_000_000
        return L("connect.traffic.limited", String(format: "%.1f", used), String(format: "%.0f", quota))
    }

    /// Сколько из 5 «полосок» остатка подписки заполнено (subscriptionBars в Android).
    static func subscriptionBars(_ days: Int) -> Int {
        switch days {
        case 90...: return 5
        case 30...: return 4
        case 14...: return 3
        case 7...: return 2
        case 1...: return 1
        default: return 0
        }
    }

    private static let time: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()

    static func elapsed(from start: Date, to now: Date) -> String {
        let total = max(Int(now.timeIntervalSince(start)), 0)
        return String(format: "%02d:%02d:%02d", total / 3600, (total % 3600) / 60, total % 60)
    }
}

// MARK: - Кнопка подключения

/// «Печенье» Material 3 Expressive (MaterialShapes.Cookie в Android ExpressiveShapes.kt): круг с
/// lobes мягкими волнами по краю; depth — глубина волны в долях радиуса (0 — ровный круг), её
/// анимация плавно превращает печенье в круг и обратно.
struct CookieShape: Shape {
    var lobes: Int = 8
    var depth: CGFloat

    var animatableData: CGFloat {
        get { depth }
        set { depth = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let cx = rect.midX, cy = rect.midY
        let r = min(rect.width, rect.height) / 2 / (1 + max(0, depth))
        var path = Path()
        let steps = 144
        for i in 0..<steps {
            let t = Double(i) / Double(steps) * 2 * .pi
            let rr = r * (1 + depth * CGFloat(cos(Double(lobes) * t)))
            let point = CGPoint(x: cx + rr * CGFloat(cos(t)), y: cy + rr * CGFloat(sin(t)))
            if i == 0 { path.move(to: point) } else { path.addLine(to: point) }
        }
        path.closeSubpath()
        return path
    }
}

/// Кнопка подключения 64×64 (порт Android ConnectButton): выключено — primaryContainer;
/// подключение — печенье вращается; включено — заливка primary, волны почти сглажены в круг.
/// Нажатие «вдавливает» волны — форма морфится пружиной.
struct CookieButton: View {
    let phase: VPNController.Phase
    let action: () -> Void
    @State private var spin = false

    var body: some View {
        Button(action: action) { EmptyView() }
            .buttonStyle(CookieStyle(phase: phase, spin: spin))
            .onAppear { spin = phase == .connecting || phase == .disconnecting }
            .onChange(of: phase) { p in spin = p == .connecting || p == .disconnecting }
    }

    private struct CookieStyle: ButtonStyle {
        let phase: VPNController.Phase
        let spin: Bool

        func makeBody(configuration: Configuration) -> some View {
            let on = phase == .connected
            let depth: CGFloat = configuration.isPressed ? 0.09 : (on ? 0.025 : 0.055)
            ZStack {
                CookieShape(depth: depth)
                    .fill(on ? GojiColor.primary : GojiColor.primaryContainer)
                    .rotationEffect(.degrees(spin ? 360 : 0))
                    .animation(spin ? .linear(duration: 1.8).repeatForever(autoreverses: false) : .default, value: spin)
                Image(systemName: "power")
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundStyle(on ? GojiColor.onPrimary : GojiColor.onPrimaryContainer)
            }
            .frame(width: 64, height: 64)
            .scaleEffect(configuration.isPressed ? 0.94 : 1)
            .animation(.spring(response: 0.4, dampingFraction: 0.45), value: depth)
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
            .contentShape(Circle())
        }
    }
}

// MARK: - Мини-график скорости

/// Сглаженная линия скорости (порт Android SpeedSparkline): скачивание — акцентом с лёгкой
/// заливкой, отдача — тонкой тёплой линией. Без данных — пунктирная базовая линия.
struct SpeedSparkline: View {
    let down: [Double]
    let up: [Double]

    var body: some View {
        Canvas { ctx, size in
            let stroke: CGFloat = 2.5
            let top = stroke, bottom = size.height - stroke
            guard down.count >= 2 else {
                var line = Path()
                line.move(to: CGPoint(x: 0, y: bottom))
                line.addLine(to: CGPoint(x: size.width, y: bottom))
                ctx.stroke(line, with: .color(GojiColor.outlineVariant), style: StrokeStyle(lineWidth: 2, lineCap: .round, dash: [3, 4]))
                return
            }
            let maxValue = max(down.max() ?? 0, up.max() ?? 0, 50_000)
            func smooth(_ values: [Double]) -> Path {
                let step = size.width / CGFloat(values.count - 1)
                let pts = values.enumerated().map { i, v in
                    CGPoint(x: CGFloat(i) * step, y: bottom - CGFloat(v / maxValue) * (bottom - top))
                }
                var path = Path()
                path.move(to: pts[0])
                for i in 1..<pts.count {
                    let mid = CGPoint(x: (pts[i - 1].x + pts[i].x) / 2, y: (pts[i - 1].y + pts[i].y) / 2)
                    path.addQuadCurve(to: mid, control: pts[i - 1])
                }
                path.addLine(to: pts[pts.count - 1])
                return path
            }
            if up.count >= 2 {
                ctx.stroke(smooth(up), with: .color(GojiColor.terracotta.opacity(0.7)), style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
            }
            let line = smooth(down)
            var fill = line
            fill.addLine(to: CGPoint(x: size.width, y: size.height))
            fill.addLine(to: CGPoint(x: 0, y: size.height))
            fill.closeSubpath()
            ctx.fill(fill, with: .linearGradient(
                Gradient(colors: [GojiColor.primary.opacity(0.22), GojiColor.primary.opacity(0)]),
                startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
            ctx.stroke(line, with: .color(GojiColor.primary), style: StrokeStyle(lineWidth: stroke, lineCap: .round, lineJoin: .round))
        }
        .accessibilityHidden(true)
    }
}

// MARK: - Качество канала

/// Замер раз в 10 с, пока VPN подключён и «Главная» на экране: GET адреса проверки пинга через
/// туннель (пока VPN включён, это и есть маршрут системы). Первый удачный замер — с
/// TLS-рукопожатием, он не показателен: пропускаем его. Оценка — по медиане задержки и потерям за
/// последние 6 замеров (qualityScore в Android).
@MainActor
final class QualityProbe: ObservableObject {
    @Published private(set) var score: Int?
    @Published private(set) var pingMs: Int?
    @Published private(set) var lossPct = 0

    private var task: Task<Void, Never>?
    private var samples: [Int] = []
    private let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 5
        config.httpMaximumConnectionsPerHost = 1
        return URLSession(configuration: config)
    }()

    func setActive(_ active: Bool) {
        if DemoMode.isEnabled {
            if active && score == nil { score = 92; pingMs = 48; lossPct = 0 }
            return
        }
        if active {
            guard task == nil else { return }
            task = Task { [weak self] in await self?.loop() }
        } else {
            task?.cancel()
            task = nil
            samples = []
            score = nil
            pingMs = nil
            lossPct = 0
        }
    }

    private func loop() async {
        var warmedUp = false
        while !Task.isCancelled {
            let ms = await probeOnce()
            guard !Task.isCancelled else { return }
            if !warmedUp && ms >= 0 {
                warmedUp = true
                continue
            }
            warmedUp = true
            samples.append(ms)
            if samples.count > 6 { samples.removeFirst() }
            publish()
            try? await Task.sleep(nanoseconds: 10_000_000_000)
        }
    }

    private func probeOnce() async -> Int {
        guard let url = URL(string: AppSettings.shared.pingURL) else { return -1 }
        let start = Date()
        do {
            let (_, response) = try await session.data(from: url)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            return (200..<400).contains(code) ? Int(Date().timeIntervalSince(start) * 1000) : -1
        } catch {
            return -1
        }
    }

    private func publish() {
        let ok = samples.filter { $0 >= 0 }.sorted()
        let loss = (samples.count - ok.count) * 100 / max(samples.count, 1)
        let rtt = ok.isEmpty ? nil : ok[ok.count / 2]
        lossPct = loss
        pingMs = rtt
        score = Self.score(rtt: rtt, lossPct: loss)
    }

    /// Задержка до 150 мс — 100, к 900 мс линейно падает до 35; каждые 10% потерь — минус 5.
    static func score(rtt: Int?, lossPct: Int) -> Int {
        guard let rtt else { return 0 }
        let base: Double = rtt <= 150 ? 100 : (rtt >= 900 ? 35 : 100 - Double(rtt - 150) * 65 / 750)
        return min(max(Int(base - Double(lossPct) * 0.5), 0), 100)
    }
}

// MARK: - Мелкие элементы

struct PingLabel: View {
    let ms: Int

    var body: some View {
        // Пинг меряется через туннель до узла в Европе: обычные значения 300–1800 мс, поэтому пороги
        // 500/1000 мс — одинаково на всех платформах.
        let color: Color = ms < 0 ? GojiColor.danger : (ms < 500 ? GojiColor.teal : (ms < 1000 ? GojiColor.warning : GojiColor.terracotta))
        // Кегль не мельче вторичного текста строки (город — 12), semibold: число пинга
        // читается сразу, а не блёклой припиской. Цвета порогов не меняются.
        Text(ms < 0 ? L("servers.unavailable") : L("servers.ping_ms", ms))
            .font(GojiFont.manrope(13, .semibold, relativeTo: .caption).monospacedDigit())
            .foregroundStyle(color)
    }
}

/// Баннер (порт Android BannerCard): подложка primaryContainer/tertiaryContainer, круг 28 со
/// значком, текст 12, крестик-круг 24.
struct BannerView: View {
    struct Action {
        let title: String
        let run: () -> Void
    }

    let text: String
    let kind: NetworkMonitor.Banner.Kind
    var action: Action? = nil
    let onClose: () -> Void

    var body: some View {
        // Заметный баннер: цветная полоса слева, подложка по смыслу, действие — плоская кнопка.
        let bar: Color = kind == .warning ? GojiColor.danger : GojiColor.primary
        let fill: Color = kind == .warning ? GojiColor.errorContainer : (kind == .success ? GojiColor.tealTint : GojiColor.surfaceContainerHigh)
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 10) {
                Text(text)
                    .font(GojiFont.manrope(13, .semibold))
                    .foregroundStyle(GojiColor.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                if let action {
                    Button(action: action.run) {
                        Text(action.title.uppercased())
                            .font(GojiFont.mono(12, .bold))
                            .foregroundStyle(GojiColor.onPrimary)
                            .padding(.horizontal, 14)
                            .frame(minHeight: 44)
                            .background(Rectangle().fill(bar))
                    }
                    .buttonStyle(.plain)
                }
            }
            Spacer(minLength: 4)
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(GojiColor.textPrimary)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L("common.close"))
        }
        .padding(.leading, 18)
        .padding(.trailing, 4)
        .padding(.vertical, 8)
        .background(fill)
        .overlay(alignment: .leading) { Rectangle().fill(bar).frame(width: 4) }
    }
}

/// Нет активной подписки: пробный период (если доступен) и поддержка. Покупка в iOS-версии
/// не предлагается (правило App Store 3.1.1 — цифровые подписки только через Apple).
struct NoSubscriptionCard: View {
    @EnvironmentObject private var store: SubscriptionStore
    @EnvironmentObject private var model: AppModel
    @State private var activating = false

    var body: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 10) {
                Text(L("nosub.title"))
                    .font(GojiFont.section())
                    .foregroundStyle(GojiColor.textPrimary)
                Text(L("nosub.text"))
                    .font(GojiFont.body())
                    .foregroundStyle(GojiColor.textSecondary)
                Button {
                    Task {
                        activating = true
                        defer { activating = false }
                        do {
                            try await store.activateTrial()
                            model.toast = L("trial.activated")
                        } catch {
                            model.toast = error.localizedDescription
                        }
                    }
                } label: {
                    if activating { ProgressView() } else { Text(L("trial.activate")) }
                }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(activating)
            }
        }
    }
}


/// Огромный код страны макета 9a: Golos Bold. Выключено — контур (восемь сдвинутых копий цвета обводки и
/// копия цвета фона сверху: в SwiftUI у текста нет обводки), подключение и в сети — заливка ink. Кегль
/// ужимается под ширину, буквы не обрезаются («LTE»).
private struct CodeText: View {
    let text: String
    let filled: Bool
    let ink: Color
    let outline: Color
    let background: Color

    var body: some View {
        ZStack(alignment: .leading) {
            if filled {
                label(ink)
            } else {
                ForEach(0..<8, id: \.self) { i in
                    label(outline).offset(x: cos(Double(i) * .pi / 4) * 1.5, y: sin(Double(i) * .pi / 4) * 1.5)
                }
                label(background)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.leading, -8)
        .clipped()
    }

    private func label(_ color: Color) -> some View {
        Text(text)
            .font(.custom("GolosText-Bold", fixedSize: 230))
            .tracking(-16)
            .lineLimit(1)
            .minimumScaleFactor(0.2)
            .foregroundStyle(color)
    }
}
