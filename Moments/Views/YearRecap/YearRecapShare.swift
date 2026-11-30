import SwiftUI
import UIKit

enum YearRecapShareKind {
    case summary
    case personality
}

/// Imagen 1080 × 1920 para historias. Solo lleva datos propios: sin nombres ni fotos de otras personas.
@MainActor
enum YearRecapShareRenderer {
    /// Lienzo de 390 pt de ancho (como el reproductor) a 9:16.
    private static let canvasSize = CGSize(width: 390, height: 390 * 16 / 9)

    static func render(_ kind: YearRecapShareKind, recap: YearRecap, avatar: UIImage?) -> UIImage? {
        RecapFont.registerIfNeeded()
        let content = YearRecapShareCanvas(kind: kind, recap: recap, avatar: avatar)
            .frame(width: canvasSize.width, height: canvasSize.height)
            .environment(\.colorScheme, .light)
        let renderer = ImageRenderer(content: content)
        renderer.proposedSize = ProposedViewSize(canvasSize)
        renderer.scale = 1080 / canvasSize.width
        renderer.isOpaque = true
        return renderer.uiImage
    }
}

private struct YearRecapShareCanvas: View {
    let kind: YearRecapShareKind
    let recap: YearRecap
    let avatar: UIImage?

    var body: some View {
        ZStack {
            RecapPalette.ink
            switch kind {
            case .summary:
                RecapMeshBackground(animated: false)
                VStack(spacing: 0) {
                    Spacer(minLength: 0)
                    Text(RecapText.t("yearRecap.final.kicker").uppercased(with: RecapText.locale))
                        .recapDisplay(14, tracking: 0.14, weight: 700)
                        .foregroundStyle(.white)
                    RecapSummaryCard(recap: recap, avatar: avatar, unit: 1)
                        .padding(.top, 14)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 26)
            case .personality:
                RecapMeshBackground(animated: false)
                    .opacity(0.55)
                VStack(spacing: 0) {
                    Spacer(minLength: 0)
                    RecapText.brandedKicker("yearRecap.personality.mine", brandColor: RecapPalette.lime)
                        .recapDisplay(14, tracking: 0.14, weight: 700)
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                    RecapPersonalityCardFront(recap: recap, unit: 1, animated: false)
                        .frame(width: 300, height: 470)
                        .shadow(color: .black.opacity(0.45), radius: 30, y: 24)
                        .padding(.top, 18)
                    HStack(spacing: 8) {
                        RecapAvatar(image: avatar, fallbackText: recap.username, fontSize: 13)
                            .frame(width: 28, height: 28)
                        Text("@\(recap.username)")
                            .recapDisplay(15)
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        Text("· \(RecapText.yearString(recap.year))")
                            .recapDisplay(15, weight: 600)
                            .foregroundStyle(.white.opacity(0.6))
                    }
                    .padding(.top, 22)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 26)
            }
        }
        .environment(\.recapCanvas, RecapCanvas(size: CGSize(width: 390, height: 390 * 16 / 9), safeTop: 0, safeBottom: 0))
    }
}
