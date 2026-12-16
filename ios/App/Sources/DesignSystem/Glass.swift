import SwiftUI

struct GlassBackdrop: View {
    private let scene = 3
    var body: some View {
        let color = FlowDesign.scenes.indices.contains(scene) ? FlowDesign.scenes[scene] : GojiColor.primary
        ZStack {
            GojiColor.surface
            LinearGradient(colors: [color.opacity(0.23), .clear, color.opacity(0.08)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            Canvas { ctx, size in
                for (idx, a) in FlowDesign.waves.enumerated() {
                    func point(_ n: Int) -> CGPoint {
                        CGPoint(x: a[n]*size.width/1050, y: a[n+1]*size.height/660)
                    }
                    var path = Path()
                    path.move(to: point(0))
                    path.addCurve(to: point(6), control1: point(2), control2: point(4))
                    path.addLine(to: CGPoint(x: size.width, y: size.height))
                    path.addLine(to: CGPoint(x: 0, y: size.height))
                    path.closeSubpath()
                    ctx.fill(path, with: .color(color.opacity(FlowDesign.alpha[idx])))
                }
            }.allowsHitTesting(false)
        }.ignoresSafeArea()
    }
}

struct FlowControls: View {
    @AppStorage("flow.reduced") private var reduced = false

    var body: some View {
        Toggle(AppLanguage.isRussian ? "Меньше эффектов" : "Reduce effects", isOn: $reduced)
            .padding(.vertical, 8)
    }
}

extension View {
    func orbitSheet<Panel: View>(isPresented: Binding<Bool>, maxHeight: CGFloat = 680,
                                 @ViewBuilder panel: @escaping () -> Panel) -> some View {
        fullScreenCover(isPresented: isPresented) {
            let layer = ZStack {
                Color.black.opacity(0.55).ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture { isPresented.wrappedValue = false }
                panel()
                    .frame(maxWidth: 560, maxHeight: maxHeight)
                    .background(Color(red: 0.04, green: 0.10, blue: 0.18))
                    .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.16), lineWidth: 1).allowsHitTesting(false))
                    .padding(18)
            }.preferredColorScheme(.dark)
            if #available(iOS 16.4, *) {
                layer.presentationBackground(.clear)
            } else {
                layer.background(Color(red: 0.02, green: 0.07, blue: 0.14).ignoresSafeArea())
            }
        }
    }
}

/// Карточка-модуль: тональная заливка surfaceContainer (порт godjiCard из Android CardStyle.kt).
struct GlassCard<Content: View>: View {
    var padding: CGFloat = 16
    var radius: CGFloat = GojiMetrics.cardRadius
    var highlighted = false
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(GlassSurface(radius: radius, highlighted: highlighted))
    }
}

struct GlassSurface: View {
    @Environment(\.colorScheme) private var orbitScheme
    var radius: CGFloat = GojiMetrics.cardRadius
    var highlighted = false
    var strong = false
    private let transparency = 40.0
    private let surface = 0
    private let corners = 1
    @AppStorage("flow.reduced") private var reduced = false
    private let accent = 3
    @Environment(\.accessibilityReduceTransparency) private var opaque
    var body: some View {
        let edge: CGFloat = FlowDesign.corners[min(max(corners, 0), 2)]
        let shape = RoundedRectangle(cornerRadius: edge, style: .continuous)
        let tint = OrbitAccent.color(accent, dark: orbitScheme == .dark)
        ZStack {
            ZStack {
            if opaque || reduced || surface == 2 {
                shape.fill(strong ? GojiColor.glassStrong : GojiColor.glass)
            } else if surface == 1 || strong {
                shape.fill(.regularMaterial)
            } else {
                shape.fill(.ultraThinMaterial)
                shape.fill(LinearGradient(colors: [.white.opacity(0.15), .clear, tint.opacity(0.07)],
                                          startPoint: .topLeading, endPoint: .bottomTrailing))
            }
            }.opacity(opaque ? 1 : 1 - min(85, max(0, transparency))/100)
            shape.strokeBorder(highlighted ? tint : GojiColor.textPrimary.opacity(0.13), lineWidth: highlighted ? 2 : 1)
        }
    }
}

struct SectionHeader: View {
    let title: String
    var trailing: AnyView? = nil

    var body: some View {
        HStack {
            // Единый стиль заголовков секций («Подключение», «Устройства», «Новости» и т.д.):
            // капслет, 12 semibold, разрядка 1pt, приглушённый цвет — подпись, а не заголовок.
            Text(title)
                .font(GojiFont.manrope(12, .semibold, relativeTo: .caption))
                .tracking(1)
                .textCase(.uppercase)
                .foregroundStyle(GojiColor.textMuted)
            Spacer()
            trailing
        }
        .padding(.top, 14)
        .padding(.bottom, 4)
        .accessibilityAddTraits(.isHeader)
    }
}

/// Основная кнопка: плоская заливка primary, текст onPrimary (M3 Expressive).
struct PrimaryButtonStyle: ButtonStyle {
    var tint: Color = GojiColor.inkButton
    var textColor: Color = GojiColor.inkButtonText

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(GojiFont.button())
            .foregroundStyle(textColor)
            .frame(maxWidth: .infinity, minHeight: 54)
            .background(RoundedRectangle(cornerRadius: GojiMetrics.buttonRadius, style: .continuous).fill(tint))
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .opacity(configuration.isPressed ? 0.9 : 1)
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }
}

struct SecondaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(GojiFont.button())
            .foregroundStyle(GojiColor.textPrimary)
            .frame(maxWidth: .infinity, minHeight: 50)
            .background(GlassSurface(radius: GojiMetrics.buttonRadius))
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }
}

/// Пилюля-бейдж («АКТИВНА», «Неактивен»).
struct Badge: View {
    let text: String
    var color: Color = GojiColor.tealDeep
    var background: Color = GojiColor.tealTint

    var body: some View {
        Text(text)
            .font(GojiFont.manrope(11, .bold, relativeTo: .caption2))
            .foregroundStyle(color)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(Capsule().fill(background))
    }
}

/// Строка настройки/списка: иконка, заголовок с подписью, справа — значение или шеврон.
struct RowLabel: View {
    let icon: String
    let title: String
    var subtitle: String? = nil
    var value: String? = nil
    var tint: Color = GojiColor.teal
    var showsChevron = true

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 32, height: 32)
                .background(Circle().fill(GojiColor.chip))
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(GojiFont.manrope(14, .semibold))
                    .foregroundStyle(GojiColor.textPrimary)
                if let subtitle {
                    Text(subtitle)
                        .font(GojiFont.caption())
                        .foregroundStyle(GojiColor.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            if let value {
                Text(value)
                    .font(GojiFont.caption())
                    .foregroundStyle(GojiColor.textSecondary)
                    .lineLimit(1)
            }
            if showsChevron {
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(GojiColor.textMuted)
            }
        }
        .contentShape(Rectangle())
    }
}

/// Сегментированный переключатель-«пилюля» (периоды, вкладки «Открытые/История» и т.п.):
/// дорожка surfaceContainerHigh, выбранный сегмент — secondaryContainer. В тёмной теме
/// дорожка светлее на ступень (outlineVariant) и у выбранного сегмента тонкая обводка —
/// иначе филлер почти сливается с треком; в светлой теме как было.
struct PillSegmented<T: Hashable>: View {
    let options: [T]
    @Binding var selection: T
    var compact = false
    let label: (T) -> String
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        // Макет 9a: прямоугольные чипы — активный залит ink, остальные в рамке; моно 11 капсом.
        HStack(spacing: 8) {
            ForEach(options, id: \.self) { option in
                let selected = option == selection
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) { selection = option }
                } label: {
                    Text(label(option).uppercased())
                        .font(GojiFont.mono(11))
                        .foregroundStyle(selected ? (compact ? GojiColor.onPrimary : GojiColor.surface) : GojiColor.textSecondary)
                        .padding(.horizontal, 10)
                        .frame(minHeight: compact ? 30 : 36)
                        .background(Rectangle().fill(selected ? (compact ? GojiColor.primary : GojiColor.textPrimary) : Color.clear))
                        .overlay {
                            if !selected { Rectangle().strokeBorder(GojiColor.outlineVariant, lineWidth: 1) }
                        }
                        .frame(minHeight: compact ? 44 : 36)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
            Spacer(minLength: 0)
        }
    }
}

/// Общая «оболочка» экрана: фон + заголовок + прокручиваемое содержимое.
struct ScreenScaffold<Content: View>: View {
    let title: String
    var subtitle: String? = nil
    var trailing: AnyView? = nil
    var bottomInset: CGFloat = 24
    @ViewBuilder var content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(title)
                            .font(GojiFont.title())
                            .foregroundStyle(GojiColor.textPrimary)
                            .accessibilityAddTraits(.isHeader)
                        if let subtitle {
                            Text(subtitle)
                                .font(GojiFont.caption())
                                .foregroundStyle(GojiColor.textSecondary)
                        }
                    }
                    Spacer()
                    trailing
                }
                .padding(.top, 8)
                content
            }
            .padding(.horizontal, GojiMetrics.screenPadding)
            .padding(.bottom, bottomInset)
        }
        .scrollIndicators(.hidden)
    }
}

/// Карточка ошибки/пустого состояния с кнопкой повтора.
struct MessageCard: View {
    let icon: String
    let text: String
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil

    var body: some View {
        GlassCard {
            VStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.system(size: 28))
                    .foregroundStyle(GojiColor.textMuted)
                Text(text)
                    .font(GojiFont.body())
                    .foregroundStyle(GojiColor.textSecondary)
                    .multilineTextAlignment(.center)
                if let actionTitle, let action {
                    Button(actionTitle, action: action)
                        .buttonStyle(SecondaryButtonStyle())
                }
            }
            .frame(maxWidth: .infinity)
        }
    }
}

enum OrbitAccent {
    static var names: [String] { AppLanguage.isRussian ? ["Мята", "Ирис", "Персик", "По палитре", "Лазурь", "Фуксия", "Лайм", "Золото", "Коралл", "Лёд", "Сирень", "Роза"] : ["Mint", "Iris", "Peach", "Palette", "Azure", "Fuchsia", "Lime", "Gold", "Coral", "Ice", "Lilac", "Rose"] }
    static let colors: [Int] = [0x76F4D6, 0xBDA7FF, 0xFFBD90, 0x8EE8DF, 0x82C1FF, 0xFF93DC, 0xC2F776, 0xFFDA68, 0xFF978B, 0x83EFFB, 0xDAA6FF, 0xFFAFC8]
    static let lightColors: [Int] = [0x006659,0x554CB0,0x9A4216,0x006659,0x0054A6,0x97176D,0x426400,0x785000,0xA32B23,0x006470,0x72269F,0x981348]
    static func color(_ index: Int, dark: Bool) -> Color {
        guard index != 3, colors.indices.contains(index) else { return GojiColor.primary }
        let rgb = dark ? colors[index] : lightColors[index]
        return Color(red: Double(rgb >> 16) / 255, green: Double((rgb >> 8) & 255) / 255, blue: Double(rgb & 255) / 255)
    }
}
