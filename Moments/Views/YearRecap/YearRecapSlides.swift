import SwiftUI
import MapKit
import Kingfisher

// MARK: - Selector de pantalla

struct YearRecapSlideView: View {
    let slide: YearRecapSlide
    let recap: YearRecap
    let avatar: UIImage?
    let onShareStory: () -> Void
    let onShareMore: () -> Void
    let onSharePersonality: () -> Void

    var body: some View {
        switch slide {
        case .intro: RecapIntroSlide(recap: recap, avatar: avatar)
        case .numbers: RecapNumbersSlide(recap: recap)
        case .month: RecapMonthSlide(recap: recap)
        case .places: RecapPlacesSlide(recap: recap)
        case .people: RecapPeopleSlide(recap: recap)
        case .star: RecapStarSlide(recap: recap)
        case .echoes: RecapEchoesSlide(recap: recap)
        case .soundtrack: RecapSoundtrackSlide(recap: recap)
        case .personality: RecapPersonalitySlide(recap: recap, onShare: onSharePersonality)
        case .justStarted: RecapJustStartedSlide(recap: recap)
        case .final: RecapFinalSlide(recap: recap, avatar: avatar, onShareStory: onShareStory, onShareMore: onShareMore)
        }
    }
}

// MARK: - Piezas comunes

/// Titular de dos líneas: la primera en display y la segunda en serif de acento.
private struct RecapTwoLineTitle: View {
    let first: String
    let second: String
    let size: CGFloat
    let serifSize: CGFloat
    var tracking: CGFloat = -0.04
    var accent: Color? = nil
    var alignment: HorizontalAlignment = .leading
    var secondIsSerif = true

    var body: some View {
        VStack(alignment: alignment, spacing: -size * 0.24) {
            Text(first)
                .recapDisplay(size, tracking: tracking)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
            Group {
                if secondIsSerif {
                    Text(second).recapSerif(serifSize).foregroundStyle(accentStyle)
                } else {
                    Text(second).recapDisplay(size, tracking: tracking)
                }
            }
            .lineLimit(1)
            .minimumScaleFactor(0.5)
        }
        .multilineTextAlignment(alignment == .center ? .center : .leading)
    }

    /// Sin acento hereda el color del contenedor.
    private var accentStyle: AnyShapeStyle {
        accent.map { AnyShapeStyle($0) } ?? AnyShapeStyle(HierarchicalShapeStyle.primary)
    }
}

private struct RecapKicker: View {
    let text: String
    @Environment(\.recapCanvas) private var canvas

    var body: some View {
        Text(text.uppercased(with: RecapText.locale))
            .recapDisplay(14 * canvas.u, tracking: 0.14, weight: 700)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
    }
}

/// Relleno estándar de las pantallas (debajo de barras y cabecera).
private struct RecapPad: ViewModifier {
    @Environment(\.recapCanvas) private var canvas
    var leading: CGFloat? = nil

    func body(content: Content) -> some View {
        content
            .padding(.top, canvas.padTop)
            .padding(.bottom, canvas.padBottom)
            .padding(.leading, leading ?? canvas.padX)
            .padding(.trailing, canvas.padX)
            .frame(width: canvas.size.width, height: canvas.size.height, alignment: .topLeading)
    }
}

private extension View {
    func recapPad(leading: CGFloat? = nil) -> some View { modifier(RecapPad(leading: leading)) }
}

/// Fondo del intro (también para carga y errores): filas gigantes en contorno y grano.
struct RecapIntroBackdrop: View {
    @Environment(\.recapCanvas) private var canvas

    var body: some View {
        let u = canvas.u
        let size = 170 * u
        let rowHeight = size * 0.86
        let scaleY = canvas.size.height / 844
        let yearText = String(repeating: RecapText.yearString(YearRecapService.shared.year) + " ", count: 4)
        let yourYear = RecapText.t("yearRecap.intro.marquee").uppercased(with: RecapText.locale)
        ZStack(alignment: .topLeading) {
            RecapPalette.ink
            RecapMarqueeRow(text: yearText, fontSize: size)
                .offset(y: 60 * scaleY)
            RecapMarqueeRow(text: "MOMENTS MOMENTS ", fontSize: size, reversed: true)
                .offset(y: 205 * scaleY)
            RecapMarqueeRow(text: yearText, fontSize: size)
                .offset(y: canvas.size.height - 200 * scaleY - rowHeight)
            RecapMarqueeRow(text: Array(repeating: yourYear, count: 3).joined(separator: " ") + " ", fontSize: size, reversed: true, fill: RecapPalette.pink)
                .opacity(0.9)
                .offset(y: canvas.size.height - 40 * scaleY - rowHeight)
            RecapGrain()
        }
        .frame(width: canvas.size.width, height: canvas.size.height, alignment: .topLeading)
        .clipped()
    }
}

// MARK: - 0 · Intro

private struct RecapIntroSlide: View {
    let recap: YearRecap
    let avatar: UIImage?
    @Environment(\.recapCanvas) private var canvas

    var body: some View {
        let u = canvas.u
        ZStack {
            RecapIntroBackdrop()
            VStack(spacing: 20 * u) {
                ZStack {
                    RecapBlobRing()
                        .frame(width: 238 * u, height: 238 * u)
                    Circle()
                        .fill(RecapPalette.ink)
                        .frame(width: 200 * u, height: 200 * u)
                    RecapAvatar(image: avatar, urlString: recap.profileImageURL, fallbackText: recap.username, fontSize: 72 * u)
                        .frame(width: 188 * u, height: 188 * u)
                }
                .frame(width: 210 * u, height: 210 * u)
                .recapEntrance(.pop, delay: 0.2)

                RecapTwoLineTitle(
                    first: RecapText.t("yearRecap.intro.title1"),
                    second: RecapText.t("yearRecap.intro.title2"),
                    size: 54 * u,
                    serifSize: 60 * u,
                    accent: RecapPalette.lime,
                    alignment: .center
                )
                .foregroundStyle(.white)
                .recapEntrance(delay: 0.6)

                if !recap.username.isEmpty {
                    Text("@\(recap.username)")
                        .recapDisplay(15 * u, weight: 700)
                        .foregroundStyle(.white.opacity(0.8))
                        .recapEntrance(delay: 0.9)
                }
            }
            .padding(.horizontal, canvas.padX)
        }
        .frame(width: canvas.size.width, height: canvas.size.height)
    }
}

// MARK: - 1 · Números

private struct RecapNumbersSlide: View {
    let recap: YearRecap
    @Environment(\.recapCanvas) private var canvas

    var body: some View {
        let u = canvas.u
        let leadsWithStories = recap.stories.count > 0
        let hugeValue = leadsWithStories ? recap.stories.count : recap.moments.count
        let hugeLabel = RecapText.t(leadsWithStories ? "yearRecap.numbers.stories" : "yearRecap.numbers.moments")
        ZStack(alignment: .topLeading) {
            RecapPalette.lime
            RecapGrain()

            VStack(alignment: .leading, spacing: 0) {
                RecapKicker(text: RecapText.t("yearRecap.numbers.kicker"))
                    .recapEntrance()
                RecapCountUp(target: hugeValue)
                    .recapDisplay(230 * u, tracking: -0.08)
                    .foregroundStyle(RecapPalette.pink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.3)
                    .frame(height: 230 * 0.78 * u)
                    .padding(.top, 30 * u)
                    .recapEntrance(delay: 0.15)
                Text(hugeLabel)
                    .recapSerif(64 * u)
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    .padding(.top, -6 * u)
                    .recapEntrance(delay: 0.35)
                Spacer(minLength: 0)
                HStack(alignment: .top, spacing: 12 * u) {
                    if leadsWithStories {
                        chip(value: recap.moments.count, label: RecapText.t("yearRecap.numbers.moments"))
                            .recapEntrance(delay: 0.6)
                        chip(value: recap.activeDays, label: RecapText.t("yearRecap.numbers.days"))
                            .recapEntrance(delay: 0.75)
                    } else {
                        chip(value: recap.activeDays, label: RecapText.t("yearRecap.numbers.days"))
                            .recapEntrance(delay: 0.6)
                        chip(value: recap.longestStreak, label: RecapText.t("yearRecap.numbers.streak"))
                            .recapEntrance(delay: 0.75)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            .foregroundStyle(RecapPalette.ink)
            .recapPad()

            if let followers = recap.newFollowers, followers > 0 {
                RecapWobbleSticker(value: followers)
                    .frame(width: 132 * u, height: 132 * u)
                    .position(x: canvas.size.width - 22 * u - 66 * u, y: canvas.y(250) + 66 * u)
            }
        }
        .frame(width: canvas.size.width, height: canvas.size.height)
    }

    private func chip(value: Int, label: String) -> some View {
        let u = canvas.u
        return VStack(alignment: .leading, spacing: 4 * u) {
            RecapCountUp(target: value)
                .recapDisplay(52 * u, tracking: -0.05)
                .lineLimit(1)
                .minimumScaleFactor(0.4)
            Text(label)
                .font(RecapFont.display(15 * u, weight: 600))
                .opacity(0.85)
                .lineLimit(2)
                .minimumScaleFactor(0.8)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 16 * u)
        .padding(.top, 16 * u)
        .padding(.bottom, 14 * u)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 26 * u, style: .continuous).fill(RecapPalette.ink))
    }
}

/// Pegatina «+N seguidores nuevos»: entra con rebote y luego se balancea.
private struct RecapWobbleSticker: View {
    let value: Int
    @State private var wobble = false
    @Environment(\.recapCanvas) private var canvas
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let u = canvas.u
        ZStack {
            Circle().fill(RecapPalette.purple)
            VStack(spacing: 2 * u) {
                Text("+\(RecapText.number(value))")
                    .recapDisplay(34 * u, tracking: -0.02)
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                Text(RecapText.t("yearRecap.numbers.followers"))
                    .recapDisplay(15 * u, tracking: -0.02)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .minimumScaleFactor(0.7)
            }
            .foregroundStyle(.white)
            .padding(14 * u)
        }
        .rotationEffect(.degrees(wobble ? -8 : 12))
        .scaleEffect(wobble ? 1.05 : 1)
        .recapEntrance(.pop, delay: 0.9)
        .onAppear {
            guard !reduceMotion, !wobble else { return }
            withAnimation(.easeInOut(duration: 1.5).repeatForever(autoreverses: true).delay(1.6)) { wobble = true }
        }
    }
}

// MARK: - 2 · Tu mes

private struct RecapMonthSlide: View {
    let recap: YearRecap
    @Environment(\.recapCanvas) private var canvas

    var body: some View {
        let u = canvas.u
        let month = recap.resolvedTopMonth ?? 0
        let monthName = RecapText.monthName(month)
        let peak = max(recap.byMonth.max() ?? 1, 1)
        ZStack(alignment: .topLeading) {
            // En overlay para que el texto, más alto que la pantalla, no agrande el ZStack.
            RecapPalette.purple
                .overlay(alignment: .topLeading) {
                    RecapRotatedLayout(band: 120 * u) {
                        Text(monthName.uppercased(with: RecapText.locale))
                            .recapDisplay(150 * u, tracking: -0.06)
                            .foregroundStyle(RecapPalette.lime)
                            .fixedSize()
                            .rotationEffect(.degrees(90))
                    }
                    .offset(x: -6 * u, y: canvas.padTop - 4 * u)
                    .recapEntrance(.slideLeft, delay: 0.05)
                }
                .clipped()
            RecapGrain()

            VStack(alignment: .leading, spacing: 0) {
                RecapKicker(text: RecapText.t("yearRecap.month.kicker"))
                    .recapEntrance()
                (Text(RecapText.f("yearRecap.month.title", monthName) + " ")
                    .font(RecapFont.display(40 * u))
                 + Text(RecapText.t("yearRecap.month.titleAccent"))
                    .font(RecapFont.serif(44 * u))
                 + Text(" 🔥").font(RecapFont.display(40 * u)))
                    .tracking(-1.2 * u)
                    .lineSpacing(-6 * u)
                    .minimumScaleFactor(0.6)
                    .padding(.top, 8 * u)
                    .recapEntrance(delay: 0.2)
                Text(meta(peakCount: recap.byMonth[month]))
                    .font(RecapFont.display(16 * u, weight: 600))
                    .lineSpacing(2 * u)
                    .opacity(0.9)
                    .padding(.top, 12 * u)
                    .fixedSize(horizontal: false, vertical: true)
                    .recapEntrance(delay: 0.35)
                RecapMonthChart(values: recap.byMonth, hot: month, peak: peak)
                    .frame(height: 190 * u)
                    .padding(.top, 26 * u)
            }
            .foregroundStyle(.white)
            .recapPad(leading: 130 * u)

            if let first = recap.moments.first {
                RecapPolaroid(moment: first)
                    .frame(width: 170 * u)
                    .position(x: canvas.size.width - 22 * u - 85 * u, y: canvas.size.height - canvas.padBottom - 105 * u)
            }
        }
        .frame(width: canvas.size.width, height: canvas.size.height)
    }

    private func meta(peakCount: Int) -> String {
        var parts = [RecapText.f("yearRecap.month.count", RecapText.number(peakCount))]
        if let weekday = recap.activeWeekday, let hour = recap.activeHour {
            parts.append(RecapText.f("yearRecap.month.when", RecapText.weekdayName(weekday), RecapText.hour(hour)))
        }
        return parts.joined(separator: " ")
    }
}

private struct RecapMonthChart: View {
    let values: [Int]
    let hot: Int
    let peak: Int
    @Environment(\.recapCanvas) private var canvas

    var body: some View {
        let u = canvas.u
        GeometryReader { geo in
            let labelHeight = 14 * u
            let barSpace = max(geo.size.height - labelHeight - 6 * u, 10)
            HStack(alignment: .bottom, spacing: 5 * u) {
                ForEach(values.indices, id: \.self) { index in
                    VStack(spacing: 6 * u) {
                        Spacer(minLength: 0)
                        RecapGrowingBar(
                            height: max(10 * u, barSpace * max(0.04, CGFloat(values[index]) / CGFloat(peak))),
                            isHot: index == hot,
                            delay: 0.4 + Double(index) * 0.05
                        )
                        Text(RecapText.monthInitial(index))
                            .recapDisplay(11 * u)
                            .opacity(0.8)
                            .lineLimit(1)
                            .minimumScaleFactor(0.6)
                            .frame(height: labelHeight)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
        }
    }
}

private struct RecapGrowingBar: View {
    let height: CGFloat
    let isHot: Bool
    let delay: Double
    @State private var grown = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Capsule()
            .fill(isHot ? RecapPalette.lime : Color.white.opacity(0.28))
            .shadow(color: isHot ? RecapPalette.lime.opacity(0.7) : .clear, radius: 15)
            .frame(height: height)
            .scaleEffect(x: 1, y: grown ? 1 : 0.001, anchor: .bottom)
            .onAppear {
                guard !grown else { return }
                if reduceMotion { grown = true; return }
                withAnimation(.spring(response: 0.7, dampingFraction: 0.55).delay(delay)) { grown = true }
            }
    }
}

/// Polaroid del primer momento: cae girando y se queda inclinada.
private struct RecapPolaroid: View {
    let moment: YearRecap.MomentRef
    @State private var dropped = false
    @Environment(\.recapCanvas) private var canvas
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let u = canvas.u
        VStack(alignment: .leading, spacing: 0) {
            RecapThumbnail(urlString: moment.thumbnailURL)
                .frame(height: 150 * u)
                .frame(maxWidth: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
            Text(RecapText.t("yearRecap.month.first"))
                .recapSerif(19 * u)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .padding(.top, 6 * u)
            Text(caption)
                .recapDisplay(11 * u, weight: 700)
                .opacity(0.6)
                .lineLimit(1)
        }
        .foregroundStyle(RecapPalette.ink)
        .padding(.horizontal, 9 * u)
        .padding(.top, 9 * u)
        .padding(.bottom, 12 * u)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.white))
        .shadow(color: .black.opacity(0.35), radius: 20, y: 20)
        .rotationEffect(.degrees(dropped ? 6 : -20))
        .offset(y: dropped ? 0 : -60 * u)
        .opacity(dropped ? 1 : 0)
        .onAppear {
            guard !dropped else { return }
            if reduceMotion { dropped = true; return }
            withAnimation(.spring(response: 0.8, dampingFraction: 0.6).delay(1.4)) { dropped = true }
        }
    }

    private var caption: String {
        [RecapText.shortDay(moment.date), moment.location ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

/// Miniatura remota con fondo neutro mientras carga o si falta.
private struct RecapThumbnail: View {
    let urlString: String?

    var body: some View {
        ZStack {
            LinearGradient(colors: [RecapPalette.purple.opacity(0.35), RecapPalette.pink.opacity(0.35)], startPoint: .topLeading, endPoint: .bottomTrailing)
            if let urlString, let url = URL(string: urlString) {
                KFImage(url)
                    .cancelOnDisappear(true)
                    .fade(duration: 0.2)
                    .resizable()
                    .scaledToFill()
            }
        }
        .clipped()
    }
}

// MARK: - 3 · Lugares

private struct RecapPlacesSlide: View {
    let recap: YearRecap
    @Environment(\.recapCanvas) private var canvas

    var body: some View {
        let u = canvas.u
        ZStack(alignment: .topLeading) {
            Color.black
            RecapPlacesMap(pins: recap.places.pins, canvas: canvas)
            LinearGradient(
                stops: [
                    .init(color: .black, location: 0),
                    .init(color: .black.opacity(0.2), location: 0.34),
                    .init(color: .black.opacity(0.15), location: 0.55),
                    .init(color: .black, location: 0.82)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .allowsHitTesting(false)

            VStack(alignment: .leading, spacing: 0) {
                RecapCountUp(target: recap.places.distinct)
                    .recapDisplay(150 * u, tracking: -0.07)
                    .foregroundStyle(RecapPalette.lime)
                    .lineLimit(1)
                    .minimumScaleFactor(0.4)
                    .frame(height: 120 * u)
                    .recapEntrance()
                RecapTwoLineTitle(
                    first: RecapText.t("yearRecap.places.title1"),
                    second: RecapText.t("yearRecap.places.title2") + " 📍",
                    size: 42 * u,
                    serifSize: 46 * u,
                    tracking: -0.03,
                    accent: .white
                )
                .padding(.top, 4 * u)
                .recapEntrance(delay: 0.2)
                Spacer(minLength: 0)
                VStack(spacing: 10 * u) {
                    ForEach(Array(recap.places.top.prefix(3).enumerated()), id: \.offset) { index, place in
                        placeRow(rank: index + 1, place: place)
                            .recapEntrance(delay: 0.5 + Double(index) * 0.15)
                    }
                }
            }
            .foregroundStyle(.white)
            .recapPad()
            .allowsHitTesting(false)
        }
        .frame(width: canvas.size.width, height: canvas.size.height)
    }

    private func placeRow(rank: Int, place: YearRecap.Place) -> some View {
        let u = canvas.u
        return HStack(spacing: 14 * u) {
            Text("\(rank)")
                .recapDisplay(30 * u)
                .foregroundStyle(RecapPalette.lime)
                .frame(width: 26 * u, alignment: .leading)
            Text(place.name)
                .recapDisplay(20 * u)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            Spacer(minLength: 4)
            Text("\(RecapText.number(place.count))×")
                .recapDisplay(14 * u, weight: 700)
                .opacity(0.6)
        }
        .padding(.horizontal, 16 * u)
        .padding(.vertical, 12 * u)
        .background(
            RoundedRectangle(cornerRadius: 22 * u, style: .continuous)
                .fill(Color.white.opacity(0.1))
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 22 * u, style: .continuous))
        )
    }
}

/// Mapa oscuro, fijo, encuadrado para que los pines queden en la franja central libre.
private struct RecapPlacesMap: View {
    let pins: [YearRecap.Pin]
    let canvas: RecapCanvas

    private struct Point: Identifiable {
        let id: Int
        let coordinate: CLLocationCoordinate2D
    }

    var body: some View {
        let points = uniquePoints
        Map(initialPosition: .region(fittedRegion(for: points)), interactionModes: []) {
            ForEach(points) { point in
                Annotation("", coordinate: point.coordinate, anchor: .center) {
                    RecapPulsingPin()
                }
                .annotationTitles(.hidden)
            }
        }
        .mapStyle(.standard(elevation: .flat, emphasis: .muted, pointsOfInterest: .excludingAll, showsTraffic: false))
        .mapControlVisibility(.hidden)
        .environment(\.colorScheme, .dark)
        .saturation(1.2)
        .allowsHitTesting(false)
        .frame(width: canvas.size.width, height: canvas.size.height)
    }

    private var uniquePoints: [Point] {
        var seen = Set<String>()
        var result: [Point] = []
        for pin in pins {
            let key = String(format: "%.4f,%.4f", pin.lat, pin.lng)
            guard seen.insert(key).inserted else { continue }
            result.append(Point(id: result.count, coordinate: CLLocationCoordinate2D(latitude: pin.lat, longitude: pin.lng)))
            if result.count >= 60 { break }
        }
        return result
    }

    /// Equivale a `fitBounds` con 250 pt arriba, 300 abajo y 40 a los lados (zoom máximo ≈ 14).
    private func fittedRegion(for points: [Point]) -> MKCoordinateRegion {
        guard !points.isEmpty else {
            return MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: 40.4, longitude: -3.7), span: MKCoordinateSpan(latitudeDelta: 9, longitudeDelta: 9))
        }
        let lats = points.map(\.coordinate.latitude)
        let lngs = points.map(\.coordinate.longitude)
        let minLat = lats.min() ?? 0, maxLat = lats.max() ?? 0
        let minLng = lngs.min() ?? 0, maxLng = lngs.max() ?? 0
        let height = max(canvas.size.height, 1)
        let width = max(canvas.size.width, 1)
        let topPad = 250 / 844 * height
        let bottomPad = 300 / 844 * height
        let sidePad = 40 / 390 * width
        let bandFraction = max((height - topPad - bottomPad) / height, 0.2)
        let widthFraction = max((width - sidePad * 2) / width, 0.5)
        let latDelta = min(max((maxLat - minLat) / Double(bandFraction), 0.02), 120)
        let lngDelta = min(max((maxLng - minLng) / Double(widthFraction), 0.02), 300)
        // El centro de la franja libre queda algo por encima del centro de la pantalla.
        let bandCenterY = topPad + (height - topPad - bottomPad) / 2
        let shift = Double((bandCenterY - height / 2) / height) * latDelta
        let center = CLLocationCoordinate2D(latitude: (minLat + maxLat) / 2 + shift, longitude: (minLng + maxLng) / 2)
        return MKCoordinateRegion(center: center, span: MKCoordinateSpan(latitudeDelta: latDelta, longitudeDelta: lngDelta))
    }
}

// MARK: - 4 · Tu gente

private struct RecapPeopleSlide: View {
    let recap: YearRecap
    @State private var spin: Double = 0
    @Environment(\.recapCanvas) private var canvas
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let positions: [CGPoint] = [
        CGPoint(x: 0, y: 0), CGPoint(x: -118, y: -118), CGPoint(x: 118, y: -118), CGPoint(x: -118, y: 118), CGPoint(x: 118, y: 118)
    ]

    var body: some View {
        let u = canvas.u
        let center = CGPoint(x: canvas.size.width / 2, y: canvas.y(0.56 * 844))
        ZStack(alignment: .topLeading) {
            RecapPalette.pink
            RecapGrain()

            VStack(alignment: .leading, spacing: 0) {
                RecapTwoLineTitle(
                    first: RecapText.t("yearRecap.people.title1"),
                    second: RecapText.t("yearRecap.people.title2"),
                    size: 76 * u,
                    serifSize: 84 * u,
                    tracking: -0.05,
                    accent: RecapPalette.ink
                )
                .recapEntrance()
                Spacer(minLength: 0)
                Text(RecapText.t("yearRecap.people.private"))
                    .recapDisplay(14 * u, weight: 700)
                    .padding(.horizontal, 16 * u)
                    .padding(.vertical, 9 * u)
                    .background(Capsule().fill(Color.black.opacity(0.22)))
                    .frame(maxWidth: .infinity)
                    .recapEntrance(delay: 1.4)
            }
            .foregroundStyle(.white)
            .recapPad()

            Circle()
                .strokeBorder(Color.white.opacity(0.45), style: StrokeStyle(lineWidth: 2, dash: [7, 6]))
                .frame(width: 300 * u, height: 300 * u)
                .rotationEffect(.degrees(spin))
                .position(center)

            ForEach(Array(recap.topPeople.prefix(5).enumerated()), id: \.element.id) { index, person in
                RecapPersonBubble(person: person, isFirst: index == 0)
                    .recapEntrance(.pop, delay: 0.3 + Double(index) * 0.18)
                    .position(x: center.x + positions[index].x * u, y: center.y + positions[index].y * u)
            }
        }
        .frame(width: canvas.size.width, height: canvas.size.height)
        .onAppear {
            guard !reduceMotion, spin == 0 else { return }
            withAnimation(.linear(duration: 30).repeatForever(autoreverses: false)) { spin = 360 }
        }
    }
}

private struct RecapPersonBubble: View {
    let person: YearRecap.Person
    let isFirst: Bool
    @Environment(\.recapCanvas) private var canvas

    var body: some View {
        let u = canvas.u
        let side = (isFirst ? 136 : 84) * u
        let border = (isFirst ? 6 : 4) * u
        VStack(spacing: 6 * u) {
            ZStack(alignment: .topTrailing) {
                RecapAvatar(urlString: person.profileImageURL, fallbackText: person.username, fontSize: (isFirst ? 46 : 30) * u)
                    .frame(width: side - border * 2, height: side - border * 2)
                    .padding(border)
                    .background(Circle().fill(isFirst ? RecapPalette.lime : Color.white))
                if isFirst {
                    Text("#1")
                        .recapDisplay(22 * u)
                        .foregroundStyle(RecapPalette.ink)
                        .frame(width: 46 * u, height: 46 * u)
                        .background(Circle().fill(RecapPalette.lime))
                        .rotationEffect(.degrees(12))
                        .offset(x: 14 * u, y: -10 * u)
                }
            }
            Text("@\(person.username)")
                .recapDisplay(13 * u)
                .foregroundStyle(.white)
                .lineLimit(1)
                .padding(.horizontal, 9 * u)
                .padding(.vertical, 3 * u)
                .background(Capsule().fill(RecapPalette.ink))
                .frame(maxWidth: 150 * u)
        }
    }
}

// MARK: - 5 · Momento estrella

private struct RecapStarSlide: View {
    let recap: YearRecap
    @State private var landed = false
    @Environment(\.recapCanvas) private var canvas
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let u = canvas.u
        ZStack(alignment: .topLeading) {
            RecapPalette.cream
            RecapGrain()

            VStack(alignment: .leading, spacing: 0) {
                RecapTwoLineTitle(
                    first: RecapText.t("yearRecap.star.title1"),
                    second: RecapText.t("yearRecap.star.title2"),
                    size: 56 * u,
                    serifSize: 62 * u,
                    tracking: -0.045,
                    accent: RecapPalette.orange
                )
                .recapEntrance()

                if let top = recap.moments.top {
                    starCard(top)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 22 * u)
                }
                Spacer(minLength: 8 * u)
                HStack(alignment: .top, spacing: 10 * u) {
                    statBox(RecapCountUp(target: recap.moments.reactionsReceived), label: RecapText.t("yearRecap.star.received"))
                        .recapEntrance(delay: 1.1)
                    statBox(RecapCountUp(target: recap.reactionsGiven), label: RecapText.t("yearRecap.star.given"))
                        .recapEntrance(delay: 1.25)
                    statBox(Text(RecapText.signatureEmoji(recap.signatureReaction)), label: RecapText.t("yearRecap.star.favorite"))
                        .recapEntrance(delay: 1.4)
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            .foregroundStyle(RecapPalette.ink)
            .recapPad()

            RecapHeartsBurst(origin: CGPoint(x: canvas.size.width * 0.62, y: canvas.y(0.30 * 844)))
        }
        .frame(width: canvas.size.width, height: canvas.size.height)
    }

    private func starCard(_ top: YearRecap.MomentRef) -> some View {
        let u = canvas.u
        let caption = [top.location ?? "", RecapText.shortDay(top.date)].filter { !$0.isEmpty }.joined(separator: " · ")
        return VStack(alignment: .leading, spacing: 0) {
            RecapThumbnail(urlString: top.thumbnailURL)
                .frame(height: 300 * u)
                .frame(maxWidth: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
            Text(caption)
                .recapSerif(22 * u)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .padding(.top, 8 * u)
        }
        .padding(.horizontal, 12 * u)
        .padding(.top, 12 * u)
        .padding(.bottom, 16 * u)
        .frame(width: 270 * u)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.white))
        .shadow(color: RecapPalette.ink.opacity(0.25), radius: 30, y: 30)
        .overlay(alignment: .topTrailing) {
            ZStack {
                Circle().fill(RecapPalette.pink)
                VStack(spacing: 0) {
                    Text(RecapText.number(top.reactions))
                        .recapDisplay(40 * u)
                        .lineLimit(1)
                        .minimumScaleFactor(0.5)
                    Text(RecapText.t("yearRecap.star.reactions"))
                        .recapDisplay(13 * u)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                }
                .foregroundStyle(.white)
                .padding(10 * u)
            }
            .frame(width: 104 * u, height: 104 * u)
            .rotationEffect(.degrees(14))
            .offset(x: 22 * u, y: -22 * u)
            .recapEntrance(.pop, delay: 1.0)
        }
        .rotationEffect(.degrees(landed ? -3 : -14))
        .scaleEffect(landed ? 1 : 0.6)
        .opacity(landed ? 1 : 0)
        .onAppear {
            guard !landed else { return }
            if reduceMotion { landed = true; return }
            withAnimation(.spring(response: 0.8, dampingFraction: 0.6).delay(0.3)) { landed = true }
        }
    }

    private func statBox<V: View>(_ value: V, label: String) -> some View {
        let u = canvas.u
        return VStack(alignment: .leading, spacing: 2 * u) {
            value
                .recapDisplay(30 * u, tracking: -0.04)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
            Text(label)
                .recapDisplay(12 * u, weight: 700)
                .lineLimit(2)
                .minimumScaleFactor(0.8)
        }
        .padding(.horizontal, 12 * u)
        .padding(.vertical, 10 * u)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .overlay(RoundedRectangle(cornerRadius: 20 * u, style: .continuous).strokeBorder(RecapPalette.ink, lineWidth: 2))
    }
}

// MARK: - 6 · Echoes

private struct RecapEchoesSlide: View {
    let recap: YearRecap
    @Environment(\.recapCanvas) private var canvas

    var body: some View {
        let u = canvas.u
        ZStack {
            EllipticalGradient(
                stops: [
                    .init(color: RecapPalette.teal, location: 0),
                    .init(color: RecapPalette.blue, location: 0.7),
                    .init(color: RecapPalette.navy, location: 1)
                ],
                center: UnitPoint(x: 0.5, y: 0.4),
                startRadiusFraction: 0,
                endRadiusFraction: 1.05
            )
            RecapGrain()

            VStack(spacing: 0) {
                RecapKicker(text: RecapText.t("yearRecap.echoes.kicker"))
                    .recapEntrance()
                VStack(spacing: -52 * u * 0.24) {
                    Text(RecapText.t("yearRecap.echoes.title1"))
                    Text(RecapText.t("yearRecap.echoes.title2"))
                }
                .recapDisplay(52 * u, tracking: -0.04)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .multilineTextAlignment(.center)
                .padding(.top, 6 * u)
                .recapEntrance(delay: 0.15)

                ZStack {
                    RecapEchoRing(delay: 0)
                    RecapEchoRing(delay: 0.85)
                    RecapEchoRing(delay: 1.7)
                    RecapCountUp(target: recap.echoes.count, delay: 0.5)
                        .recapDisplay(150 * u, tracking: -0.06)
                        .lineLimit(1)
                        .minimumScaleFactor(0.4)
                        .padding(.horizontal, 20 * u)
                        .recapEntrance(.pop, delay: 0.4)
                }
                .frame(width: 250 * u, height: 250 * u)
                .padding(.top, 36 * u)
                .padding(.bottom, 18 * u)

                if !recap.echoes.places.isEmpty {
                    Text(recap.echoes.places.prefix(2).joined(separator: ", "))
                        .recapSerif(40 * u)
                        .lineLimit(2)
                        .minimumScaleFactor(0.5)
                        .multilineTextAlignment(.center)
                        .recapEntrance(delay: 0.7)
                }
                Spacer(minLength: 0)
                Text(RecapText.t("yearRecap.echoes.hint"))
                    .font(RecapFont.display(15 * u, weight: 600))
                    .lineSpacing(3 * u)
                    .multilineTextAlignment(.center)
                    .opacity(0.9)
                    .fixedSize(horizontal: false, vertical: true)
                    .recapEntrance(delay: 1.0)
            }
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity)
            .recapPad()
        }
        .frame(width: canvas.size.width, height: canvas.size.height)
    }
}

// MARK: - Banda sonora

private struct RecapSoundtrackSlide: View {
    let recap: YearRecap
    @State private var spin: Double = 0
    @Environment(\.recapCanvas) private var canvas
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let u = canvas.u
        let song = recap.stories.topSong
        ZStack(alignment: .topLeading) {
            RecapPalette.orange
            RecapGrain()

            VStack(alignment: .leading, spacing: 0) {
                RecapKicker(text: RecapText.t("yearRecap.song.kicker"))
                    .recapEntrance()
                RecapTwoLineTitle(
                    first: RecapText.t("yearRecap.song.title1"),
                    second: RecapText.t("yearRecap.song.title2"),
                    size: 56 * u,
                    serifSize: 62 * u,
                    tracking: -0.045,
                    accent: .white
                )
                .padding(.top, 8 * u)
                .recapEntrance(delay: 0.15)

                ZStack(alignment: .topTrailing) {
                    vinyl(artworkURL: song?.artworkURL)
                        .frame(width: 250 * u, height: 250 * u)
                        .frame(maxWidth: .infinity)
                        .recapEntrance(.pop, delay: 0.3)
                    if let count = song?.count, count > 0 {
                        ZStack {
                            Circle().fill(RecapPalette.purple)
                            VStack(spacing: 0) {
                                Text("×\(RecapText.number(count))")
                                    .recapDisplay(34 * u, tracking: -0.03)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.5)
                                Text(RecapText.t("yearRecap.song.uses"))
                                    .recapDisplay(13 * u)
                                    .multilineTextAlignment(.center)
                                    .lineLimit(2)
                                    .minimumScaleFactor(0.7)
                            }
                            .foregroundStyle(.white)
                            .padding(12 * u)
                        }
                        .frame(width: 116 * u, height: 116 * u)
                        .rotationEffect(.degrees(-10))
                        .recapEntrance(.pop, delay: 0.9)
                    }
                }
                .padding(.top, 26 * u)

                Spacer(minLength: 0)
                Text(song?.title ?? "")
                    .recapDisplay(40 * u, tracking: -0.04)
                    .lineLimit(2)
                    .minimumScaleFactor(0.5)
                    .recapEntrance(delay: 0.6)
                if let artist = song?.artist {
                    Text(artist)
                        .recapSerif(28 * u)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                        .padding(.top, 2 * u)
                        .recapEntrance(delay: 0.75)
                }
            }
            .foregroundStyle(RecapPalette.ink)
            .recapPad()
        }
        .frame(width: canvas.size.width, height: canvas.size.height)
        .onAppear {
            guard !reduceMotion, spin == 0 else { return }
            withAnimation(.linear(duration: 6).repeatForever(autoreverses: false)) { spin = 360 }
        }
    }

    private func vinyl(artworkURL: String?) -> some View {
        GeometryReader { geo in
            let side = min(geo.size.width, geo.size.height)
            ZStack {
                Circle().fill(RecapPalette.ink)
                ForEach(1..<7, id: \.self) { ring in
                    Circle()
                        .stroke(Color.white.opacity(0.06), lineWidth: 1)
                        .padding(side * 0.04 * CGFloat(ring))
                }
                ZStack {
                    RecapPalette.pink
                    Image(systemName: "music.note")
                        .font(.system(size: side * 0.12, weight: .bold))
                        .foregroundStyle(.white)
                    if let artworkURL, let url = URL(string: artworkURL) {
                        KFImage(url)
                            .cancelOnDisappear(true)
                            .resizable()
                            .scaledToFill()
                    }
                }
                .frame(width: side * 0.44, height: side * 0.44)
                .clipShape(Circle())
                Circle()
                    .fill(RecapPalette.cream)
                    .frame(width: side * 0.05, height: side * 0.05)
            }
            .frame(width: side, height: side)
            .rotationEffect(.degrees(spin))
            .shadow(color: .black.opacity(0.3), radius: 24, y: 16)
        }
    }
}

// MARK: - 7 · Personalidad

private struct RecapPersonalitySlide: View {
    let recap: YearRecap
    let onShare: () -> Void
    @Environment(\.recapCanvas) private var canvas

    var body: some View {
        let u = canvas.u
        ZStack {
            RecapPalette.ink
            RecapGrain()

            VStack(spacing: 0) {
                RecapText.brandedKicker("yearRecap.personality.kicker", brandColor: RecapPalette.lime)
                    .recapDisplay(14 * u, tracking: 0.14, weight: 700)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .recapEntrance()
                Spacer(minLength: 0)
                RecapFlipCard {
                    RecapPersonalityCardFront(recap: recap, unit: u)
                } back: {
                    RecapPersonalityCardBack(unit: u)
                }
                .frame(width: 300 * u, height: 470 * u)
                Button(action: onShare) {
                    Text(RecapText.t("yearRecap.personality.share") + " ↗")
                        .recapDisplay(16 * u)
                        .foregroundStyle(RecapPalette.ink)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .padding(.horizontal, 22 * u)
                        .padding(.vertical, 14 * u)
                        .background(Capsule().fill(RecapPalette.lime))
                }
                .buttonStyle(.momentsPress(haptic: .light))
                .padding(.top, 22 * u)
                .recapEntrance(delay: 1.8)
                Spacer(minLength: 0)
            }
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity)
            .recapPad()
        }
        .frame(width: canvas.size.width, height: canvas.size.height)
    }
}

/// Frente de la carta (también se usa para la imagen que se comparte).
struct RecapPersonalityCardFront: View {
    let recap: YearRecap
    let unit: CGFloat
    var animated = true

    var body: some View {
        let u = unit
        let personality = RecapPersonality(recap.personality)
        let shape = RoundedRectangle(cornerRadius: 28 * u, style: .continuous)
        ZStack {
            LinearGradient(
                stops: [
                    .init(color: Color(hex: "2A0F5C"), location: 0),
                    .init(color: Color(hex: "7A3CFF"), location: 0.4),
                    .init(color: RecapPalette.pink, location: 0.75),
                    .init(color: Color(hex: "FFB547"), location: 1)
                ],
                startPoint: UnitPoint(x: 0.25, y: 0),
                endPoint: UnitPoint(x: 0.75, y: 1)
            )
            RecapHoloSheen(animated: animated)

            VStack(spacing: 0) {
                Text(personality.emoji)
                    .font(.system(size: 110 * u))
                    .shadow(color: .black.opacity(0.3), radius: 10, y: 10)
                    .padding(.top, 22 * u)
                Text(personality.name.uppercased(with: RecapText.locale))
                    .recapDisplay(40 * u, tracking: -0.04)
                    .lineLimit(1)
                    .minimumScaleFactor(0.4)
                    .padding(.top, 10 * u)
                    .padding(.horizontal, 20 * u)
                Text(personality.tagline)
                    .font(RecapFont.display(15 * u, weight: 600))
                    .lineSpacing(3 * u)
                    .multilineTextAlignment(.center)
                    .opacity(0.95)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 12 * u)
                Spacer(minLength: 8 * u)
                RecapFlowLayout(spacing: 6 * u) {
                    ForEach(traits, id: \.self) { trait in
                        Text(trait)
                            .recapDisplay(12 * u)
                            .lineLimit(1)
                            .padding(.horizontal, 11 * u)
                            .padding(.vertical, 6 * u)
                            .background(Capsule().fill(Color.black.opacity(0.28)))
                    }
                }
            }
            .foregroundStyle(.white)
            .padding(24 * u)
        }
        .clipShape(shape)
    }

    private var traits: [String] {
        var result: [String] = []
        if recap.stories.count > 0 {
            result.append(RecapText.f("yearRecap.trait.stories", RecapText.number(recap.stories.count)))
        }
        if recap.stories.chains > 0 {
            result.append(RecapText.f("yearRecap.trait.chains", RecapText.number(recap.stories.chains)))
        }
        if let weekday = recap.activeWeekday, let hour = recap.activeHour {
            result.append("\(RecapText.weekdayName(weekday)) · \(RecapText.hour(hour))")
        }
        if let place = recap.topPlaceName {
            result.append(place)
        }
        return result
    }
}

struct RecapPersonalityCardBack: View {
    let unit: CGFloat

    var body: some View {
        ZStack {
            RecapStripes()
            Image("SplashLogoDark")
                .resizable()
                .scaledToFit()
                .frame(width: 120 * unit)
                .opacity(0.9)
        }
        .clipShape(RoundedRectangle(cornerRadius: 28 * unit, style: .continuous))
    }
}

/// Fila de etiquetas que salta de línea y se centra.
struct RecapFlowLayout: Layout {
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(width: proposal.width ?? .infinity, subviews: subviews)
        let height = rows.reduce(0) { $0 + $1.height } + spacing * CGFloat(max(rows.count - 1, 0))
        let width = rows.map(\.width).max() ?? 0
        return CGSize(width: proposal.width ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let rows = arrange(width: bounds.width, subviews: subviews)
        var y = bounds.minY
        for row in rows {
            var x = bounds.minX + (bounds.width - row.width) / 2
            for index in row.indices {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(at: CGPoint(x: x, y: y + (row.height - size.height) / 2), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private struct Row {
        var indices: [Int] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func arrange(width: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = []
        var current = Row()
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            let needed = current.indices.isEmpty ? size.width : current.width + spacing + size.width
            if needed > width, !current.indices.isEmpty {
                rows.append(current)
                current = Row()
            }
            current.width = current.indices.isEmpty ? size.width : current.width + spacing + size.width
            current.height = max(current.height, size.height)
            current.indices.append(index)
        }
        if !current.indices.isEmpty { rows.append(current) }
        return rows
    }
}

// MARK: - Versión corta

private struct RecapJustStartedSlide: View {
    let recap: YearRecap
    @Environment(\.recapCanvas) private var canvas

    var body: some View {
        let u = canvas.u
        ZStack(alignment: .topLeading) {
            RecapPalette.lime
            RecapGrain()

            VStack(alignment: .leading, spacing: 0) {
                RecapKicker(text: RecapText.f("yearRecap.tray.label", RecapText.yearString(recap.year)))
                    .recapEntrance()
                Spacer(minLength: 0)
                Text("🌱")
                    .font(.system(size: 120 * u))
                    .recapEntrance(.pop, delay: 0.25)
                RecapTwoLineTitle(
                    first: RecapText.t("yearRecap.light.title1"),
                    second: RecapText.t("yearRecap.light.title2"),
                    size: 48 * u,
                    serifSize: 56 * u,
                    tracking: -0.04,
                    accent: RecapPalette.purple
                )
                .padding(.top, 18 * u)
                .recapEntrance(delay: 0.5)
                Text(RecapText.t("yearRecap.light.body"))
                    .font(RecapFont.display(17 * u, weight: 600))
                    .lineSpacing(3 * u)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 16 * u)
                    .recapEntrance(delay: 0.75)
                Spacer(minLength: 0)
            }
            .foregroundStyle(RecapPalette.ink)
            .recapPad()
        }
        .frame(width: canvas.size.width, height: canvas.size.height)
    }
}

// MARK: - 8 · Tarjeta final

private struct RecapFinalSlide: View {
    let recap: YearRecap
    let avatar: UIImage?
    let onShareStory: () -> Void
    let onShareMore: () -> Void
    @Environment(\.recapCanvas) private var canvas

    var body: some View {
        let u = canvas.u
        ZStack {
            RecapPalette.ink
            RecapMeshBackground()

            VStack(spacing: 0) {
                RecapKicker(text: RecapText.t("yearRecap.final.kicker"))
                    .frame(maxWidth: .infinity)
                    .recapEntrance()
                RecapSummaryCard(recap: recap, avatar: avatar, unit: u)
                    .padding(.top, 12 * u)
                    .recapEntrance(.pop, delay: 0.2)
                Spacer(minLength: 12 * u)
                Button(action: onShareStory) {
                    Text(RecapText.t("yearRecap.share.stories"))
                        .recapDisplay(17 * u)
                        .foregroundStyle(RecapPalette.ink)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 17 * u)
                        .background(Capsule().fill(Color.white))
                }
                .buttonStyle(.momentsPress(haptic: .light))
                .recapEntrance(delay: 0.8)
                Button(action: onShareMore) {
                    Text(RecapText.t("yearRecap.share.more"))
                        .recapDisplay(14 * u, weight: 700)
                        .foregroundStyle(.white.opacity(0.85))
                        .padding(.vertical, 8 * u)
                        .frame(maxWidth: .infinity)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.momentsPress(scale: 0.97))
                .padding(.top, 2 * u)
                .recapEntrance(delay: 0.95)
            }
            .foregroundStyle(.white)
            .recapPad()
        }
        .frame(width: canvas.size.width, height: canvas.size.height)
        .clipped()
    }
}

/// Tarjeta del resumen. Solo datos propios: nada de nombres ni fotos de otras personas.
struct RecapSummaryCard: View {
    let recap: YearRecap
    let avatar: UIImage?
    let unit: CGFloat

    var body: some View {
        let u = unit
        let personality = RecapPersonality(recap.personality)
        let monthName = recap.resolvedTopMonth.map(RecapText.monthName) ?? "—"
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6 * u) {
                Image("SplashLogoLight")
                    .resizable()
                    .scaledToFit()
                    .frame(height: 22 * u)
                Text("Moments")
                    .recapDisplay(16 * u, tracking: -0.03)
                Spacer(minLength: 0)
                Text(RecapText.yearString(recap.year))
                    .recapDisplay(13 * u)
            }
            RecapTwoLineTitle(
                first: RecapText.t("yearRecap.card.title1"),
                second: RecapText.t("yearRecap.card.title2"),
                size: 44 * u,
                serifSize: 46 * u,
                tracking: -0.05,
                accent: RecapPalette.pink
            )
            .padding(.top, 14 * u)

            VStack(spacing: 8 * u) {
                HStack(spacing: 8 * u) {
                    tile(RecapText.number(recap.moments.count), RecapText.t("yearRecap.card.moments"), background: RecapPalette.lime)
                    tile(RecapText.number(recap.stories.count), RecapText.t("yearRecap.card.stories"))
                }
                .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8 * u) {
                    tile(RecapText.number(recap.activeDays), RecapText.t("yearRecap.card.days"))
                    tile(monthName, RecapText.t("yearRecap.card.month"), small: true, background: RecapPalette.purple, foreground: .white)
                }
                .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8 * u) {
                    tile(recap.topPlaceName ?? "—", RecapText.t("yearRecap.card.place"), small: true)
                    tile("\(personality.emoji) \(personality.name)", RecapText.t("yearRecap.card.personality"), small: true)
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.top, 16 * u)

            HStack(spacing: 10 * u) {
                RecapAvatar(image: avatar, fallbackText: recap.username, fontSize: 15 * u)
                    .frame(width: 34 * u, height: 34 * u)
                Text("@\(recap.username)")
                    .recapDisplay(15 * u)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                Spacer(minLength: 4)
                Text("momentsapp.app")
                    .recapDisplay(12 * u, weight: 700)
                    .opacity(0.55)
                    .lineLimit(1)
            }
            .padding(.top, 16 * u)
        }
        .foregroundStyle(RecapPalette.ink)
        .padding(22 * u)
        .background(RoundedRectangle(cornerRadius: 30 * u, style: .continuous).fill(RecapPalette.cream))
        .shadow(color: .black.opacity(0.45), radius: 35 * u, y: 30 * u)
    }

    private func tile(_ value: String, _ label: String, small: Bool = false, background: Color = RecapPalette.tile, foreground: Color = RecapPalette.ink) -> some View {
        let u = unit
        return VStack(alignment: .leading, spacing: 3 * u) {
            Text(value)
                .recapDisplay((small ? 19 : 30) * u, tracking: -0.05)
                .lineLimit(small ? 2 : 1)
                .minimumScaleFactor(0.55)
            Spacer(minLength: 0)
            Text(label)
                .recapDisplay(12 * u, weight: 700)
                .opacity(0.8)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .foregroundStyle(foreground)
        .padding(.horizontal, 12 * u)
        .padding(.vertical, 11 * u)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 18 * u, style: .continuous).fill(background))
    }
}
