import SwiftUI

/// Lo que se puede crear, en el orden de la barra.
enum CreatorMode: Hashable {
    case text
    case moment
    case story

    static var available: [CreatorMode] {
        #if DEBUG
        [.text, .moment, .story]
        #else
        [.moment, .story]
        #endif
    }

    var title: String {
        switch self {
        case .text: return NSLocalizedString("creator.text.title", comment: "Text")
        case .moment: return NSLocalizedString("creator.moment.title", comment: "Moment")
        case .story: return NSLocalizedString("creator.story.title", comment: "Story")
        }
    }
}

/// Barra fija para cambiar de modo: las palabras resbalan hasta dejar centrada la elegida.
struct CreatorModeDial: View {
    @Binding var selection: CreatorMode
    /// Cristal detrás de las palabras, para leerlas sobre las fotos.
    let showsGlass: Bool

    @State private var centered: CreatorMode?

    /// Celdas iguales: alinear por el borde ya deja la palabra en el centro.
    private let cellWidth: CGFloat = 80
    private let width: CGFloat = 240
    private let height: CGFloat = Self.barHeight

    static let barHeight: CGFloat = 44
    static let bottomPadding: CGFloat = 14
    /// Del borde inferior seguro al centro de la barra, para alinear otros botones con ella.
    static let centerFromBottom = bottomPadding + barHeight / 2

    init(selection: Binding<CreatorMode>, showsGlass: Bool) {
        _selection = selection
        self.showsGlass = showsGlass
        _centered = State(initialValue: selection.wrappedValue)
    }

    var body: some View {
        // Scroll horizontal de verdad: el gesto de cambiar de pestaña le cede el paso.
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 0) {
                ForEach(CreatorMode.available, id: \.self) { mode in
                    Button { select(mode) } label: {
                        Text(mode.title)
                            .font(.system(size: legacyPoppinsSize(15), weight: .semibold))
                            .foregroundStyle(Color.primary.opacity(mode == selection ? 1 : 0.5))
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                            .padding(.horizontal, 4)
                            .frame(width: cellWidth, height: height)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(mode == selection ? .isSelected : [])
                }
            }
            .scrollTargetLayout()
        }
        .contentMargins(.horizontal, (width - cellWidth) / 2, for: .scrollContent)
        .scrollTargetBehavior(.viewAligned)
        .scrollPosition(id: $centered, anchor: .center)
        .defaultScrollAnchor(initialAnchor, for: .initialOffset)
        .frame(width: width, height: height)
        .mask {
            LinearGradient(
                stops: [
                    .init(color: .clear, location: 0),
                    .init(color: .black, location: 0.14),
                    .init(color: .black, location: 0.86),
                    .init(color: .clear, location: 1),
                ],
                startPoint: .leading,
                endPoint: .trailing
            )
        }
        .background {
            if showsGlass {
                Color.clear.momentsChromeGlass(in: Capsule(), interactive: true)
            }
        }
        .onChange(of: centered) { _, mode in
            guard let mode, mode != selection else { return }
            HapticManager.shared.selection()
            selection = mode
        }
        .onChange(of: selection) { _, mode in
            if centered != mode { centered = mode }
        }
    }

    /// `scrollPosition` no coloca la palabra elegida en el primer pintado.
    private var initialAnchor: UnitPoint {
        let modes = CreatorMode.available
        guard modes.count > 1, let index = modes.firstIndex(of: selection) else { return .center }
        return UnitPoint(x: CGFloat(index) / CGFloat(modes.count - 1), y: 0.5)
    }

    private func select(_ mode: CreatorMode) {
        guard mode != selection else { return }
        HapticManager.shared.selection()
        selection = mode
        MotionPolicy.withOptionalAnimation(.smooth(duration: 0.25)) { centered = mode }
    }
}
