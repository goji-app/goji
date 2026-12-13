import SwiftUI

struct GlassBackdrop: View {
    @AppStorage("flow.scene") private var scene = 3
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
    let paletteId: String
    @AppStorage("flow.transparency") private var transparency = 40.0
    @AppStorage("flow.surface") private var surface = 0
    @AppStorage("flow.corners") private var corners = 1
    @AppStorage("flow.shape") private var shape = 0
    @AppStorage("flow.reduced") private var reduced = false
    @AppStorage("flow.scene") private var scene = 3
    @AppStorage("flow.accent") private var accent = 3

    private func pick(_ ru: String, _ en: String, _ value: Binding<Int>) -> some View {
        let options = (AppLanguage.isRussian ? ru : en).components(separatedBy: "|")
        return VStack(alignment: .leading, spacing: 6) {
            Text(options[0]).font(GojiFont.caption()).foregroundStyle(GojiColor.textSecondary)
            Picker(options[0], selection: value) {
                ForEach(1..<options.count, id: \.self) { i in Text(options[i]).tag(i - 1) }
            }.pickerStyle(.segmented).controlSize(.small)
        }
    }

    var body: some View {
        VStack(spacing: 16) {
            pick("Поверхность|Стекло|Матовое|Керамика","Surface|Glass|Frosted|Ceramic",$surface)
            VStack(alignment: .leading) {
                Text((AppLanguage.isRussian ? "Прозрачность панелей" : "Panel transparency") + " · " + String(Int(transparency)) + "%").font(.caption)
                Slider(value: $transparency, in: 0...85, step: 5)
            }
            pick("Округление|Строгое|Мягкое|Овальное","Corners|Sharp|Soft|Oval",$corners)
            pick("Кнопка питания|Круг|Сквиркл|Капсула","Power button|Circle|Squircle|Pill",$shape)
            pick("Фон|Лагуна|Ирис|Закат|Палитра","Scene|Lagoon|Iris|Sunset|Palette",$scene)
            pick("Акцент|Мята|Ирис|Персик|Палитра","Accent|Mint|Iris|Peach|Palette",$accent)
            Toggle(AppLanguage.isRussian ? "Меньше эффектов" : "Reduce effects", isOn: $reduced)
        }.padding(.vertical, 8)
            .onChange(of: paletteId) { _ in
                scene = 3
                accent = 3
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
    var radius: CGFloat = GojiMetrics.cardRadius
    var highlighted = false
    var strong = false
    @AppStorage("flow.transparency") private var transparency = 40.0
    @AppStorage("flow.surface") private var surface = 0
    @AppStorage("flow.corners") private var corners = 1
    @AppStorage("flow.reduced") private var reduced = false
    @AppStorage("flow.accent") private var accent = 3
    @Environment(\.accessibilityReduceTransparency) private var opaque
    var body: some View {
        let edge: CGFloat = FlowDesign.corners[min(max(corners, 0), 2)]
        let shape = RoundedRectangle(cornerRadius: edge, style: .continuous)
        let tint = accent == 3 ? GojiColor.primary : accent == 1 ? Color.indigo : accent == 2 ? Color.orange : Color.mint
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
