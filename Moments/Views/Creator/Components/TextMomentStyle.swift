import SwiftUI

/// Lo que se guarda de un momento de texto.
struct TextMomentContent: Codable, Hashable {
    let text: String
    let font: String
    let color: String
    let isHidden: Bool

    enum CodingKeys: String, CodingKey {
        case text, font, color
        case isHidden = "hidden"
    }

    /// Un estilo de una versión futura se ve con el normal, no rompe el momento.
    var fontStyle: TextMomentFont { TextMomentFont(rawValue: font) ?? .normal }
    var colorStyle: TextMomentColor { TextMomentColor(rawValue: color) ?? .automatic }
}

/// Borrador de un momento de texto; vive en el creador para no perderse al cambiar de modo.
struct TextMomentDraft: Equatable {
    var text = ""
    var font: TextMomentFont = .normal
    var color: TextMomentColor = .automatic
    var isHidden = false

    var characterLimit: Int { Self.characterLimit(isHidden: isHidden) }
    static func characterLimit(isHidden: Bool) -> Int { isHidden ? 200 : 500 }
    var trimmedText: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
    var canPublish: Bool { !trimmedText.isEmpty && trimmedText.count <= characterLimit }

    var content: TextMomentContent {
        TextMomentContent(text: trimmedText, font: font.rawValue, color: color.rawValue, isHidden: isHidden)
    }
}

/// Fuentes de los momentos de texto. Pocas a propósito: el feed tiene que seguir siendo legible.
enum TextMomentFont: String, CaseIterable, Codable {
    case normal
    case elegant
    case handwritten
    case bold
    case pixel

    private var fileName: String? {
        switch self {
        case .normal: return nil
        case .elegant: return "PlayfairDisplay-Bold"
        case .handwritten: return "Caveat-Bold"
        case .bold: return "Anton-Regular"
        case .pixel: return "Silkscreen-Regular"
        }
    }

    /// Iguala el tamaño aparente: cada fuente ocupa distinto a los mismos puntos.
    private var opticalScale: CGFloat {
        switch self {
        case .normal, .elegant, .bold: return 1
        case .handwritten: return 1.3
        case .pixel: return 0.8
        }
    }

    func font(size: CGFloat) -> Font {
        let scaled = size * opticalScale
        guard let fileName, let uiFont = StoryFontRegistry.uiFont(fileName: fileName, size: scaled) else {
            return .system(size: scaled, weight: .semibold)
        }
        return Font(uiFont)
    }

    var accessibilityName: String {
        NSLocalizedString("textMoment.font.\(rawValue)", comment: "Text moment font")
    }
}

/// Colores de los momentos de texto: cada uno tiene su tono para fondo claro y para fondo oscuro.
enum TextMomentColor: String, CaseIterable, Codable {
    case automatic
    case pink
    case orange
    case green
    case blue
    case purple

    func color(for colorScheme: ColorScheme) -> Color {
        let isDark = colorScheme == .dark
        switch self {
        case .automatic: return .primary
        case .pink: return Color(hex: isDark ? "FF85B5" : "CF2E67")
        case .orange: return Color(hex: isDark ? "FFA766" : "B8500C")
        case .green: return Color(hex: isDark ? "7BDDA0" : "1B7A43")
        case .blue: return Color(hex: isDark ? "86B4FF" : "2563EB")
        case .purple: return Color(hex: isDark ? "BCA2FF" : "7C3AED")
        }
    }

    /// Fondo de las miniaturas ocultas: oscuro siempre, para que el polvo claro resalte.
    var backdrop: Color {
        self == .automatic ? Color(hex: "4B5257") : color(for: .light)
    }

    var accessibilityName: String {
        NSLocalizedString("textMoment.color.\(rawValue)", comment: "Text moment color")
    }
}
