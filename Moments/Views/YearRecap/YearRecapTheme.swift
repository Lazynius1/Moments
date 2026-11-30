import SwiftUI
import CoreText
import UIKit

// MARK: - Colores

enum RecapPalette {
    static let lime = Color(hex: "C8FF3D")
    static let pink = Color(hex: "FF3DA5")
    static let purple = Color(hex: "6B2BFF")
    static let ink = Color(hex: "0B1215")
    static let cream = Color(hex: "FAF9F6")
    static let orange = Color(hex: "FF7A2F")
    static let blue = Color(hex: "1F5BFF")
    static let teal = Color(hex: "00D1B2")
    static let navy = Color(hex: "0A1A5C")
    static let stripe = Color(hex: "5420D6")
    static let tile = Color(hex: "EFEEE9")

    static let ringGradient = AngularGradient(
        colors: [lime, pink, purple, orange, lime],
        center: .center
    )
}

// MARK: - Tipografías

/// Bricolage Grotesque (variable) e Instrument Serif Italic se registran al primer uso.
/// Si faltan los .ttf se cae a SF Rounded / New York sin romper nada.
enum RecapFont {
    private static var didRegister = false
    private static var displayPostScriptName: String?
    private static var serifPostScriptName: String?
    private static var displayCache: [String: CTFont] = [:]

    private static let wghtAxis = NSNumber(value: 0x7767_6874) // 'wght'
    private static let opszAxis = NSNumber(value: 0x6F70_737A) // 'opsz'

    static func registerIfNeeded() {
        guard !didRegister else { return }
        didRegister = true
        displayPostScriptName = register(file: "BricolageGrotesque")
        serifPostScriptName = register(file: "InstrumentSerif-Italic")
    }

    private static func register(file: String) -> String? {
        let url = Bundle.main.url(forResource: file, withExtension: "ttf")
            ?? Bundle.main.url(forResource: file, withExtension: "ttf", subdirectory: "Fonts")
        guard let url,
              let descriptors = CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor],
              let descriptor = descriptors.first,
              let name = CTFontDescriptorCopyAttribute(descriptor, kCTFontNameAttribute) as? String else { return nil }
        if UIFont(name: name, size: 12) == nil {
            var error: Unmanaged<CFError>?
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, &error)
            guard UIFont(name: name, size: 12) != nil else { return nil }
        }
        return name
    }

    /// Titulares y números (peso 800 por defecto).
    static func displayCTFont(_ size: CGFloat, weight: CGFloat = 800) -> CTFont {
        registerIfNeeded()
        let key = "\(Int(size * 10))-\(Int(weight))"
        if let cached = displayCache[key] { return cached }
        let font: CTFont
        if let name = displayPostScriptName {
            let axes: [NSNumber: NSNumber] = [
                wghtAxis: NSNumber(value: Double(weight)),
                opszAxis: NSNumber(value: Double(min(max(size, 12), 96)))
            ]
            let attributes: [CFString: Any] = [
                kCTFontNameAttribute: name,
                kCTFontVariationAttribute: axes
            ]
            let descriptor = CTFontDescriptorCreateWithAttributes(attributes as CFDictionary)
            font = CTFontCreateWithFontDescriptor(descriptor, size, nil)
        } else {
            let base = UIFont.systemFont(ofSize: size, weight: uiWeight(weight))
            let rounded = base.fontDescriptor.withDesign(.rounded) ?? base.fontDescriptor
            font = UIFont(descriptor: rounded, size: size) as CTFont
        }
        displayCache[key] = font
        return font
    }

    static func display(_ size: CGFloat, weight: CGFloat = 800) -> Font {
        Font(displayCTFont(size, weight: weight))
    }

    /// Palabras de acento en cursiva.
    static func serif(_ size: CGFloat) -> Font {
        registerIfNeeded()
        if let name = serifPostScriptName {
            return .custom(name, fixedSize: size)
        }
        return .system(size: size, weight: .regular, design: .serif).italic()
    }

    private static func uiWeight(_ weight: CGFloat) -> UIFont.Weight {
        switch weight {
        case ..<450: return .regular
        case ..<550: return .medium
        case ..<650: return .semibold
        case ..<750: return .bold
        default: return .heavy
        }
    }
}

// MARK: - Lienzo

/// Medidas del prototipo (390 × 844) adaptadas al dispositivo.
struct RecapCanvas {
    var size: CGSize = CGSize(width: 390, height: 844)
    var safeTop: CGFloat = 47
    var safeBottom: CGFloat = 34

    /// Unidad: 1 en el prototipo. Se limita por alto para que nada se salga en pantallas bajas.
    var u: CGFloat {
        let byWidth = size.width / 390
        let byHeight = max(contentHeight, 1) / 726
        return min(max(min(byWidth, byHeight), 0.72), 1.18)
    }
    var padTop: CGFloat { safeTop + 62 }
    var padBottom: CGFloat { max(safeBottom, 12) + 18 }
    var padX: CGFloat { 26 * u }
    var contentHeight: CGFloat { size.height - (safeTop + 62) - (max(safeBottom, 12) + 18) }

    /// Convierte una coordenada vertical del prototipo (medida desde arriba) al dispositivo.
    func y(_ prototypeY: CGFloat) -> CGFloat { padTop + (prototypeY - 84) * u }
}

private struct RecapCanvasKey: EnvironmentKey {
    static let defaultValue = RecapCanvas()
}

extension EnvironmentValues {
    var recapCanvas: RecapCanvas {
        get { self[RecapCanvasKey.self] }
        set { self[RecapCanvasKey.self] = newValue }
    }
}

// MARK: - Textos y formatos

enum RecapText {
    static func t(_ key: String) -> String {
        NSLocalizedString(key, comment: "Year recap")
    }

    static func f(_ key: String, _ args: CVarArg...) -> String {
        String(format: NSLocalizedString(key, comment: "Year recap"), locale: locale, arguments: args)
    }

    /// Mismo idioma que los textos de la app, no el de la región del sistema.
    static var locale: Locale {
        Locale(identifier: Bundle.main.preferredLocalizations.first ?? Locale.current.identifier)
    }

    static func number(_ value: Int) -> String {
        let formatter = NumberFormatter()
        formatter.locale = locale
        formatter.numberStyle = .decimal
        return formatter.string(from: NSNumber(value: value)) ?? "\(value)"
    }

    static func yearString(_ year: Int) -> String { String(year) }

    /// Nombre del mes en nominativo («agosto», «August»), con mayúscula inicial.
    static func monthName(_ index: Int) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        let symbols = formatter.standaloneMonthSymbols ?? formatter.monthSymbols ?? []
        guard symbols.indices.contains(index) else { return "" }
        return symbols[index].capitalized(with: locale)
    }

    static func monthInitial(_ index: Int) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        let symbols = formatter.veryShortStandaloneMonthSymbols ?? formatter.veryShortMonthSymbols ?? []
        guard symbols.indices.contains(index) else { return "" }
        return symbols[index].uppercased(with: locale)
    }

    /// `activeWeekday` empieza en lunes (0); los símbolos del sistema, en domingo.
    static func weekdayName(_ mondayBased: Int) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        let symbols = formatter.standaloneWeekdaySymbols ?? formatter.weekdaySymbols ?? []
        let index = (mondayBased + 1) % 7
        guard symbols.indices.contains(index) else { return "" }
        return symbols[index]
    }

    static func hour(_ hour: Int) -> String {
        var components = DateComponents()
        components.hour = hour
        components.minute = 0
        let date = Calendar(identifier: .gregorian).date(from: components) ?? Date()
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.setLocalizedDateFormatFromTemplate("jmm")
        return formatter.string(from: date)
    }

    /// «8 ene» en el idioma de la app.
    static func shortDay(_ date: Date?, timeZone: TimeZone = .current) -> String {
        guard let date else { return "" }
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeZone = timeZone
        formatter.setLocalizedDateFormatFromTemplate("dMMM")
        return formatter.string(from: date)
    }

    /// Texto con «MOMENTS» destacado donde el idioma coloca `%@` («Tu personalidad %@», «Your %@ personality»).
    static func brandedKicker(_ key: String, brandColor: Color) -> Text {
        let template = t(key).uppercased(with: locale).replacingOccurrences(of: "%@", with: "\u{1}")
        let parts = template.components(separatedBy: "\u{1}")
        let before = parts.first ?? ""
        let after = parts.count > 1 ? parts[1] : ""
        return Text(before) + Text("MOMENTS").foregroundStyle(brandColor) + Text(after)
    }

    static func signatureEmoji(_ reactionId: String?) -> String {
        guard let reactionId, let reaction = ReactionType(rawValue: reactionId) else { return "❤️" }
        return reaction.icon
    }
}

// MARK: - Personalidad

struct RecapPersonality {
    let id: String
    let emoji: String
    var name: String { RecapText.t("yearRecap.personality.\(id).name") }
    var tagline: String { RecapText.t("yearRecap.personality.\(id).desc") }

    private static let emojis: [String: String] = [
        "storyteller": "📖",
        "explorer": "🧭",
        "nightOwl": "🦉",
        "earlyBird": "🌅",
        "inner": "🫶",
        "consistent": "🔁",
        "heart": "💞",
        "original": "✨"
    ]

    init(_ rawId: String?) {
        let resolved = rawId.flatMap { Self.emojis[$0] != nil ? $0 : nil } ?? "original"
        id = resolved
        emoji = Self.emojis[resolved] ?? "✨"
    }
}
