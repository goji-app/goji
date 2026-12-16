import SwiftUI

/// Цветовые палитры. Палитра — три оттенка (основной, тёплый акцент, нейтраль), из которых выводятся все
/// роли светлой и тёмной темы. Таблица и формулы — 1:1 с Android ui/theme/Palettes.kt и
/// Windows/macOS Services/Palettes.cs; менять синхронно.
struct GojiPalette: Identifiable, Equatable {
    let id: String
    let ru: String
    let en: String
    let hue: Double
    let sat: Double
    let accentHue: Double
    let neutralSat: Double
    var lightL: Double = 0.32

    var name: String { AppLanguage.isRussian ? ru : en }
}

/// Роли M3 одной темы (ARGB).
struct ToneSet {
    let surface, cLow, c, cHigh, cHighest: UInt32
    let onSurface, onSurfaceVariant, outline, outlineVariant: UInt32
    let primary, onPrimary, primaryC, onPrimaryC: UInt32
    let secondaryC, onSecondaryC: UInt32
    let tertiary, tertiaryDeep, tertiaryC, onTertiaryC: UInt32
}

enum Palettes {
    static let defaultId = "orbit"

    static let all: [GojiPalette] = [
        GojiPalette(id: defaultId, ru: "Orbit", en: "Orbit", hue: 263, sat: 0.53, accentHue: 27, neutralSat: 0.22, lightL: 0.35),
        GojiPalette(id: "aurora-goji", ru: "Северное сияние", en: "Northern lights", hue: 224, sat: 0.30, accentHue: 26, neutralSat: 0.20),
        GojiPalette(id: "sage", ru: "Шалфей", en: "Sage", hue: 150, sat: 0.17, accentHue: 38, neutralSat: 0.06),
        GojiPalette(id: "teal", ru: "Бирюза", en: "Teal", hue: 175, sat: 0.90, accentHue: 16, neutralSat: 0.10, lightL: 0.21),
        GojiPalette(id: "ocean", ru: "Океан", en: "Ocean", hue: 205, sat: 0.75, accentHue: 30, neutralSat: 0.10, lightL: 0.30),
        GojiPalette(id: "indigo", ru: "Индиго", en: "Indigo", hue: 232, sat: 0.55, accentHue: 40, neutralSat: 0.09, lightL: 0.40),
        GojiPalette(id: "violet", ru: "Фиалка", en: "Violet", hue: 264, sat: 0.50, accentHue: 22, neutralSat: 0.09, lightL: 0.40),
        GojiPalette(id: "orchid", ru: "Орхидея", en: "Orchid", hue: 305, sat: 0.40, accentHue: 140, neutralSat: 0.09, lightL: 0.38),
        GojiPalette(id: "rose", ru: "Роза", en: "Rose", hue: 340, sat: 0.55, accentHue: 160, neutralSat: 0.10, lightL: 0.40),
        GojiPalette(id: "cherry", ru: "Вишня", en: "Cherry", hue: 355, sat: 0.62, accentHue: 190, neutralSat: 0.09, lightL: 0.38),
        GojiPalette(id: "terracotta", ru: "Терракота", en: "Terracotta", hue: 14, sat: 0.58, accentHue: 190, neutralSat: 0.10, lightL: 0.38),
        GojiPalette(id: "amber", ru: "Янтарь", en: "Amber", hue: 32, sat: 0.85, accentHue: 200, neutralSat: 0.12, lightL: 0.27),
        GojiPalette(id: "sand", ru: "Песок", en: "Sand", hue: 42, sat: 0.38, accentHue: 210, neutralSat: 0.13, lightL: 0.30),
        GojiPalette(id: "olive", ru: "Олива", en: "Olive", hue: 72, sat: 0.55, accentHue: 330, neutralSat: 0.12, lightL: 0.27),
        GojiPalette(id: "lime", ru: "Лайм", en: "Lime", hue: 95, sat: 0.60, accentHue: 320, neutralSat: 0.11, lightL: 0.26),
        GojiPalette(id: "moss", ru: "Мох", en: "Moss", hue: 125, sat: 0.45, accentHue: 20, neutralSat: 0.10, lightL: 0.28),
        GojiPalette(id: "mint", ru: "Мята", en: "Mint", hue: 160, sat: 0.65, accentHue: 12, neutralSat: 0.10, lightL: 0.25),
        GojiPalette(id: "slate", ru: "Сланец", en: "Slate", hue: 215, sat: 0.18, accentHue: 35, neutralSat: 0.07, lightL: 0.34),
        GojiPalette(id: "graphite", ru: "Графит", en: "Graphite", hue: 220, sat: 0.04, accentHue: 30, neutralSat: 0.02, lightL: 0.30),
        GojiPalette(id: "pulsar", ru: "Пульсар", en: "Pulsar", hue: 248, sat: 0.84, accentHue: 166, neutralSat: 0.26, lightL: 0.38),
        GojiPalette(id: "glacier", ru: "Ледник", en: "Glacier", hue: 192, sat: 0.82, accentHue: 32, neutralSat: 0.21, lightL: 0.23),
        GojiPalette(id: "magenta", ru: "Сверхновая", en: "Supernova", hue: 324, sat: 0.76, accentHue: 187, neutralSat: 0.18, lightL: 0.35),
        GojiPalette(id: "lagoon", ru: "Лагуна", en: "Lagoon", hue: 168, sat: 0.76, accentHue: 289, neutralSat: 0.25, lightL: 0.21),
        GojiPalette(id: "eclipse", ru: "Затмение", en: "Eclipse", hue: 239, sat: 0.14, accentHue: 49, neutralSat: 0.16, lightL: 0.32),
        GojiPalette(id: "copper", ru: "Медная луна", en: "Copper moon", hue: 21, sat: 0.77, accentHue: 191, neutralSat: 0.19, lightL: 0.31),
        GojiPalette(id: "plasma", ru: "Плазма", en: "Plasma", hue: 285, sat: 0.8, accentHue: 87, neutralSat: 0.21, lightL: 0.34),
        GojiPalette(id: "boreal", ru: "Полярный лес", en: "Polar forest", hue: 137, sat: 0.62, accentHue: 42, neutralSat: 0.22, lightL: 0.22),
        GojiPalette(id: "sunrise", ru: "Рассвет", en: "Sunrise", hue: 4, sat: 0.78, accentHue: 207, neutralSat: 0.15, lightL: 0.36),
        GojiPalette(id: "cobalt", ru: "Кобальт", en: "Cobalt", hue: 216, sat: 0.88, accentHue: 40, neutralSat: 0.24, lightL: 0.34),
        GojiPalette(id: "honey", ru: "Солнечный свет", en: "Sunlight", hue: 47, sat: 0.95, accentHue: 254, neutralSat: 0.18, lightL: 0.22),
        GojiPalette(id: "pearl", ru: "Жемчуг", en: "Pearl", hue: 313, sat: 0.13, accentHue: 179, neutralSat: 0.055, lightL: 0.32),
    ]

    static func byId(_ id: String?) -> GojiPalette { all.first { $0.id == id } ?? all[0] }

    /// Выбранная палитра. Меняет её AppSettings.paletteId; кэш тонов пересчитывается сразу.
    static var currentId: String = defaultId {
        didSet { light = tones(byId(currentId), dark: false); dark = tones(byId(currentId), dark: true) }
    }
    static var current: GojiPalette { byId(currentId) }
    private(set) static var light: ToneSet = tones(byId(defaultId), dark: false)
    private(set) static var dark: ToneSet = tones(byId(defaultId), dark: true)

    static func tones(_ p: GojiPalette, dark: Bool) -> ToneSet {
        if p.id == defaultId { return dark ? orbitDark : orbitLight }
        if p.id == "aurora-goji" { return dark ? auroraDark : auroraLight }
        if p.id == "sage" { return dark ? sageDark : sageLight }
        let n = p.neutralSat, h = p.hue, s = p.sat
        func c(_ hue: Double, _ sat: Double, _ l: Double) -> UInt32 { argb(hue, sat, l) }
        if !dark {
            return ToneSet(
                surface: c(h, n, 0.965), cLow: c(h, n, 0.94), c: c(h, n, 0.915), cHigh: c(h, n, 0.89), cHighest: c(h, n, 0.86),
                onSurface: c(h, n * 1.5, 0.11), onSurfaceVariant: c(h, n * 1.2, 0.27), outline: c(h, n, 0.36), outlineVariant: c(h, n, 0.76),
                primary: c(h, s, p.lightL), onPrimary: 0xFFFFFFFF, primaryC: c(h, s * 0.85, 0.85), onPrimaryC: c(h, s, 0.12),
                secondaryC: c(h, s * 0.45, 0.87), onSecondaryC: c(h, s * 0.6, 0.13),
                tertiary: c(p.accentHue, 0.55, 0.36), tertiaryDeep: c(p.accentHue, 0.6, 0.27),
                tertiaryC: c(p.accentHue, 0.7, 0.9), onTertiaryC: c(p.accentHue, 0.8, 0.12))
        }
        return ToneSet(
            surface: c(h, n, 0.095), cLow: c(h, n, 0.125), c: c(h, n, 0.15), cHigh: c(h, n, 0.185), cHighest: c(h, n, 0.22),
            onSurface: c(h, n, 0.90), onSurfaceVariant: c(h, n, 0.76), outline: c(h, n, 0.62), outlineVariant: c(h, n, 0.28),
            primary: c(h, min(s * 0.8, 0.7), 0.74), onPrimary: c(h, s, 0.13), primaryC: c(h, s * 0.7, 0.25), onPrimaryC: c(h, s * 0.8, 0.88),
            secondaryC: c(h, s * 0.35, 0.26), onSecondaryC: c(h, s * 0.5, 0.88),
            tertiary: c(p.accentHue, 0.8, 0.78), tertiaryDeep: c(p.accentHue, 0.8, 0.88),
            tertiaryC: c(p.accentHue, 0.55, 0.26), onTertiaryC: c(p.accentHue, 0.8, 0.88))
    }

    /// «Шалфей» — токены макета 9a без пересчёта (mut чуть темнее #5F6A65 ради AA).
    private static let sageLight = ToneSet(
        surface: 0xFFF4F5F2, cLow: 0xFFFAFAF8, c: 0xFFFFFFFF, cHigh: 0xFFEDEFEA, cHighest: 0xFFDADFDA,
        onSurface: 0xFF2A3430, onSurfaceVariant: 0xFF4A5651, outline: 0xFF5F6A65, outlineVariant: 0xFFDADFDA,
        primary: 0xFF4F6358, onPrimary: 0xFFFFFFFF, primaryC: 0xFFDCE8DF, onPrimaryC: 0xFF24362C,
        secondaryC: 0xFFDCE8DF, onSecondaryC: 0xFF24362C,
        tertiary: 0xFF6B6444, tertiaryDeep: 0xFF4D4830, tertiaryC: 0xFFEFE9D6, onTertiaryC: 0xFF3A3626)
    private static let sageDark = ToneSet(
        surface: 0xFF1C2120, cLow: 0xFF202625, c: 0xFF242A28, cHigh: 0xFF2B3230, cHighest: 0xFF333B38,
        onSurface: 0xFFEEF2EF, onSurfaceVariant: 0xFFB8C2BD, outline: 0xFF9AA6A0, outlineVariant: 0xFF333B38,
        primary: 0xFFD9E1DC, onPrimary: 0xFF1C2120, primaryC: 0xFF2F4038, onPrimaryC: 0xFFEAF3EE,
        secondaryC: 0xFF2F4038, onSecondaryC: 0xFFEAF3EE,
        tertiary: 0xFFE8E2CC, tertiaryDeep: 0xFFF4F0E2, tertiaryC: 0xFF3A372B, onTertiaryC: 0xFFF4F0E2)

    private static let orbitLight = ToneSet(
        surface: 0xFFF4F0FA, cLow: 0xFFEEE9F7, c: 0xFFFDFAFF, cHigh: 0xFFEEE8F8,
        cHighest: 0xFFE5DCF4, onSurface: 0xFF211B36, onSurfaceVariant: 0xFF5E5575, outline: 0xFF6E6188,
        outlineVariant: 0xFFC8BDDB, primary: 0xFF0E7065, onPrimary: 0xFFFFFFFF, primaryC: 0xFFCDECE6,
        onPrimaryC: 0xFF103932, secondaryC: 0xFFE5DCF4, onSecondaryC: 0xFF352752, tertiary: 0xFF7C470A,
        tertiaryDeep: 0xFF663806, tertiaryC: 0xFFFFE6C8, onTertiaryC: 0xFF462604)

    private static let orbitDark = ToneSet(
        surface: 0xFF111021, cLow: 0xFF171429, c: 0xFF1B1832, cHigh: 0xFF231D40,
        cHighest: 0xFF302450, onSurface: 0xFFF4F0FF, onSurfaceVariant: 0xFFB9B1CE, outline: 0xFFA198BA,
        outlineVariant: 0xFF3A3456, primary: 0xFF8EE8DF, onPrimary: 0xFF102521, primaryC: 0xFF1D4843,
        onPrimaryC: 0xFFC5FFF4, secondaryC: 0xFF302450, onSecondaryC: 0xFFF4EEFF, tertiary: 0xFFFFD19F,
        tertiaryDeep: 0xFFFFE1BC, tertiaryC: 0xFF4C342D, onTertiaryC: 0xFFFFE8D1)

    private static let auroraLight = ToneSet(
        surface: 0xFFF0F3F8, cLow: 0xFFF8FAFC, c: 0xFFFFFFFF, cHigh: 0xFFE7ECF5,
        cHighest: 0xFFDCE4F1, onSurface: 0xFF15233C, onSurfaceVariant: 0xFF465672, outline: 0xFF5C6E89,
        outlineVariant: 0xFFCCD7E7, primary: 0xFF125B49, onPrimary: 0xFFFFFFFF, primaryC: 0xFFD1EFE3,
        onPrimaryC: 0xFF123C31, secondaryC: 0xFFE0E7F8, onSecondaryC: 0xFF223861, tertiary: 0xFF9E4A36,
        tertiaryDeep: 0xFF7A3627, tertiaryC: 0xFFF6DBD1, onTertiaryC: 0xFF502619)

    private static let auroraDark = ToneSet(
        surface: 0xFF0F1623, cLow: 0xFF131E2D, c: 0xFF182539, cHigh: 0xFF213149,
        cHighest: 0xFF283A53, onSurface: 0xFFF0F5FD, onSurfaceVariant: 0xFFB6C5DE, outline: 0xFF879CB9,
        outlineVariant: 0xFF30435E, primary: 0xFFAAEACB, onPrimary: 0xFF102B25, primaryC: 0xFF204940,
        onPrimaryC: 0xFFC6F9E2, secondaryC: 0xFF293B59, onSecondaryC: 0xFFD8E6FF, tertiary: 0xFFF2AA89,
        tertiaryDeep: 0xFFFFD8C5, tertiaryC: 0xFF533527, onTertiaryC: 0xFFFFDECB)

    /// Смесь двух цветов (для заливки главной у палитр, кроме «Шалфея»).
    static func mix(_ a: UInt32, _ b: UInt32, _ k: Double) -> UInt32 {
        func ch(_ shift: UInt32) -> UInt32 {
            let x = Double((a >> shift) & 0xFF), y = Double((b >> shift) & 0xFF)
            return UInt32(x + (y - x) * k) & 0xFF
        }
        return 0xFF000000 | (ch(16) << 16) | (ch(8) << 8) | ch(0)
    }

    private static func argb(_ hue: Double, _ sat: Double, _ l: Double) -> UInt32 {
        let hh = (hue.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
        let ss = min(max(sat, 0), 1)
        let c = (1 - abs(2 * l - 1)) * ss
        let x = c * (1 - abs((hh / 60).truncatingRemainder(dividingBy: 2) - 1))
        let m = l - c / 2
        var r = 0.0, g = 0.0, b = 0.0
        if hh < 60 { r = c; g = x } else if hh < 120 { r = x; g = c } else if hh < 180 { g = c; b = x }
        else if hh < 240 { g = x; b = c } else if hh < 300 { r = x; b = c } else { r = c; b = x }
        func byte(_ v: Double) -> UInt32 { UInt32((min(max(v + m, 0), 1) * 255).rounded()) }
        return 0xFF000000 | (byte(r) << 16) | (byte(g) << 8) | byte(b)
    }
}
