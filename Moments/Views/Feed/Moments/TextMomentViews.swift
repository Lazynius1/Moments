import SwiftUI

/// Texto de un momento, a su alto natural: feed y detalle.
struct TextMomentBody: View {
    let content: TextMomentContent
    var fontSize: CGFloat?
    var isInteractive = true

    @Environment(\.colorScheme) private var colorScheme

    /// Los textos largos bajan de tamaño para no ocupar toda la pantalla.
    private var resolvedFontSize: CGFloat {
        if let fontSize { return fontSize }
        switch content.text.count {
        case ...120: return 26
        case ...260: return 22
        default: return 19
        }
    }

    var body: some View {
        if content.isHidden {
            HiddenTextView(
                text: content.text,
                fontSize: resolvedFontSize,
                font: content.fontStyle,
                color: content.colorStyle,
                isInteractive: isInteractive
            )
        } else {
            Text(verbatim: content.text)
                .font(content.fontStyle.font(size: resolvedFontSize))
                .foregroundStyle(content.colorStyle.color(for: colorScheme))
                .lineSpacing(resolvedFontSize * 0.3)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// Fondo difuminado de la miniatura, con el color del texto.
private struct HiddenTextBackdrop: View {
    let color: Color

    var body: some View {
        GeometryReader { proxy in
            let reach = max(proxy.size.width, proxy.size.height)
            ZStack {
                color
                RadialGradient(
                    colors: [.white.opacity(0.26), .clear],
                    center: UnitPoint(x: 0.25, y: 0.3), startRadius: 0, endRadius: reach * 0.7
                )
                RadialGradient(
                    colors: [.black.opacity(0.38), .clear],
                    center: UnitPoint(x: 0.85, y: 1), startRadius: 0, endRadius: reach * 0.9
                )
            }
        }
    }
}

/// Momento de texto dentro de un marco fijo: cuadrículas y tarjetas que esperan una foto.
struct TextMomentTile: View {
    let content: TextMomentContent
    var isInteractive = false

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if content.isHidden && !isInteractive {
                // Sin dedo no se puede leer: el polvo llena el cuadro y no deja ver ni cuánto texto hay.
                ZStack {
                    HiddenTextBackdrop(color: content.colorStyle.backdrop)
                    HiddenTextInk(color: .white, isAnimated: !reduceMotion, framesPerSecond: 30, backingOpacity: 0)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(content.text)
            } else {
                framedText
            }
        }
        .background(colorScheme == .dark ? Color(hex: "182126") : Color(hex: "EFEDE7"))
    }

    private var framedText: some View {
        GeometryReader { proxy in
            let inset = max(10, proxy.size.width * 0.08)
            // Centrado si cabe; si no, se ve desde el principio y se corta por abajo.
            ViewThatFits(in: .vertical) {
                text(width: proxy.size.width)
                Color.clear.overlay(alignment: .topLeading) { text(width: proxy.size.width) }
            }
            .padding(inset)
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .leading)
            .clipped()
        }
    }

    private func text(width: CGFloat) -> some View {
        TextMomentBody(content: content, fontSize: fontSize(for: width), isInteractive: isInteractive)
    }

    private func fontSize(for width: CGFloat) -> CGFloat {
        let base: CGFloat = content.text.count <= 60 ? 0.115 : 0.09
        return min(24, max(11, width * base))
    }
}
