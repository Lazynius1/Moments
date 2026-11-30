import SwiftUI

// MARK: - Burbuja en la fila de historias del feed

/// Primera burbuja de la fila: solo aparece mientras el resumen está disponible.
struct YearRecapTrayBubble: View {
    let action: () -> Void
    @ObservedObject private var service = YearRecapService.shared

    var body: some View {
        if service.isAvailable {
            YearRecapTrayBubbleContent(year: service.year, action: action)
                .transition(.scale(scale: 0.6).combined(with: .opacity))
        }
    }
}

private struct YearRecapTrayBubbleContent: View {
    let year: Int
    let action: () -> Void
    @State private var spin: Double = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let avatarSize = StoryRingLayout.feedHeaderAvatarSize
    private let lineWidth = StoryRingLayout.feedHeaderLineWidth

    var body: some View {
        let ringDiameter = StoryRingLayout.ringStrokeDiameter(avatarSize: avatarSize, lineWidth: lineWidth)
        VStack(spacing: 3) {
            Button(action: action) {
                ZStack {
                    Circle()
                        .stroke(RecapPalette.ringGradient, lineWidth: lineWidth)
                        .frame(width: ringDiameter, height: ringDiameter)
                        .rotationEffect(.degrees(spin))
                    ZStack {
                        RecapPalette.ink
                        Text(RecapText.yearString(year))
                            .font(RecapFont.display(15))
                            .tracking(-0.6)
                            .foregroundStyle(RecapPalette.lime)
                            .minimumScaleFactor(0.6)
                            .lineLimit(1)
                            .padding(.horizontal, 4)
                    }
                    .frame(width: avatarSize, height: avatarSize)
                    .clipShape(Circle())
                }
                .frame(
                    width: StoryRingLayout.outerFrameSize(avatarSize: avatarSize, lineWidth: lineWidth),
                    height: StoryRingLayout.outerFrameSize(avatarSize: avatarSize, lineWidth: lineWidth)
                )
            }
            .buttonStyle(.momentsPress(scale: 0.94, haptic: .light))
            .accessibilityLabel(RecapText.f("yearRecap.banner.title", RecapText.yearString(year)))

            Text(RecapText.f("yearRecap.tray.label", RecapText.yearString(year)))
                .font(.system(size: legacyPoppinsSize(10), weight: .semibold))
                .foregroundStyle(Color.primary.opacity(0.76))
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .frame(width: 64)
        }
        .frame(width: 64)
        .onAppear {
            RecapFont.registerIfNeeded()
            guard !reduceMotion, spin == 0 else { return }
            withAnimation(.linear(duration: 9).repeatForever(autoreverses: false)) { spin = 360 }
        }
    }
}

// MARK: - Tarjeta en el perfil propio

/// Encima de las pestañas del perfil propio; solo mientras el resumen está disponible.
struct YearRecapProfileBanner: View {
    let action: () -> Void
    @ObservedObject private var service = YearRecapService.shared

    var body: some View {
        if service.isAvailable {
            YearRecapProfileBannerContent(year: service.year, action: action)
                .transition(.opacity.combined(with: .move(edge: .top)))
        }
    }
}

private struct YearRecapProfileBannerContent: View {
    let year: Int
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(RecapText.f("yearRecap.banner.title", RecapText.yearString(year)))
                        .font(RecapFont.display(19))
                        .tracking(-0.6)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                    Text(RecapText.t("yearRecap.banner.subtitle"))
                        .font(RecapFont.serif(16))
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .opacity(0.8)
                }
                Spacer(minLength: 4)
                Text(RecapText.t("yearRecap.banner.cta"))
                    .font(RecapFont.display(15))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 9)
                    .background(Capsule().fill(RecapPalette.ink))
            }
            .foregroundStyle(RecapPalette.ink)
            .padding(.leading, 18)
            .padding(.trailing, 12)
            .padding(.vertical, 12)
            .background(
                LinearGradient(colors: [RecapPalette.lime, RecapPalette.pink], startPoint: .leading, endPoint: .trailing)
            )
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        }
        .buttonStyle(.momentsPress(scale: 0.97, haptic: .light))
        .onAppear { RecapFont.registerIfNeeded() }
    }
}
