import SwiftUI
import UIKit

/// Texto tapado que solo se lee bajo el dedo, como con una linterna. Nunca se revela entero.
struct HiddenTextView: View {
    let text: String
    var fontSize: CGFloat = 24
    var font: TextMomentFont = .normal
    var color: TextMomentColor = .automatic
    /// Ancho de la zona visible; el alto es proporcional.
    var lensWidth: CGFloat = 150
    /// Segundos que tarda en volver a taparse lo que deja atrás el dedo.
    var trailDuration: Double = 0.85
    /// En miniaturas la tinta va quieta y no se puede leer.
    var isInteractive = true

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var lens = HiddenTextLens()

    private var label: some View {
        Text(text)
            .font(font.font(size: fontSize))
            .foregroundStyle(color.color(for: colorScheme))
            .lineSpacing(fontSize * 0.3)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(inkMargin)
    }

    /// Aire alrededor del texto para que la tinta no se corte en los bordes.
    private var inkMargin: CGFloat { fontSize * 0.6 }

    var body: some View {
        ZStack {
            HiddenTextInk(color: color.color(for: colorScheme), isAnimated: isInteractive && !reduceMotion)
                .mask { inkMask }
                .overlay { lensLayer.blendMode(.destinationOut) }
                .compositingGroup()

            label.mask { lensLayer }
        }
        .contentShape(Rectangle())
        .gesture(HiddenTextLensGesture(
            onBegan: { point in
                lens.begin(at: point)
                HapticManager.shared.vanishPullStep()
            },
            onMoved: { point in
                if lens.move(to: point) { HapticManager.shared.vanishPullStep() }
            },
            onEnded: { lens.end(trailDuration: trailDuration) }
        ))
        .allowsHitTesting(isInteractive)
        .padding(-inkMargin)
        // Con VoiceOver no se puede pasar el dedo: se lee el texto entero.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(text)
    }

    /// Texto desenfocado. Se superpone para que el polvo brille y no se noten los huecos entre palabras.
    private var inkMask: some View {
        ZStack {
            ForEach(0..<3, id: \.self) { _ in
                label.blur(radius: fontSize * 0.36)
            }
        }
        .scaleEffect(y: 1.04)
    }

    private var lensLayer: some View {
        TimelineView(.animation(paused: !lens.isRunning)) { timeline in
            Canvas { context, _ in
                lens.draw(in: &context, now: timeline.date, width: lensWidth, trailDuration: trailDuration)
            }
        }
        .allowsHitTesting(false)
    }
}

// MARK: - Linterna

@Observable
@MainActor
final class HiddenTextLens {
    private struct Sample {
        let point: CGPoint
        let date: Date
    }

    private(set) var isRunning = false
    @ObservationIgnored private var samples: [Sample] = []
    @ObservationIgnored private var head: CGPoint?
    @ObservationIgnored private var beganAt = Date.distantPast
    @ObservationIgnored private var travelled: CGFloat = 0
    @ObservationIgnored private var stopTask: Task<Void, Never>?

    func begin(at point: CGPoint) {
        stopTask?.cancel()
        samples.removeAll()
        travelled = 0
        beganAt = .now
        head = point
        isRunning = true
    }

    /// Devuelve true cada cierto recorrido, para marcarlo con una vibración.
    func move(to point: CGPoint) -> Bool {
        guard let last = head else { return false }
        let distance = hypot(point.x - last.x, point.y - last.y)
        // Puntos intermedios: un gesto rápido no deja huecos en la estela.
        let steps = max(1, Int(distance / 14))
        for step in 0..<steps {
            let t = CGFloat(step) / CGFloat(steps)
            samples.append(Sample(
                point: CGPoint(x: last.x + (point.x - last.x) * t, y: last.y + (point.y - last.y) * t),
                date: .now
            ))
        }
        if samples.count > 120 { samples.removeFirst(samples.count - 120) }
        head = point
        travelled += distance
        guard travelled > 44 else { return false }
        travelled = 0
        return true
    }

    func end(trailDuration: Double) {
        guard let last = head else { return }
        samples.append(Sample(point: last, date: .now))
        head = nil
        stopTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(trailDuration + 0.1))
            guard !Task.isCancelled else { return }
            self?.samples.removeAll()
            self?.isRunning = false
        }
    }

    func draw(in context: inout GraphicsContext, now: Date, width: CGFloat, trailDuration: Double) {
        guard isRunning else { return }
        for sample in samples {
            let age = now.timeIntervalSince(sample.date) / max(trailDuration, 0.01)
            guard age < 1 else { continue }
            let strength = 1 - max(0, age)
            spot(at: sample.point, width: width * (0.55 + 0.45 * strength), opacity: strength * strength * 0.5, in: &context)
        }
        if let head {
            let opening = min(1, max(0, now.timeIntervalSince(beganAt) / 0.16))
            spot(at: head, width: width * opening, opacity: 1, in: &context)
        }
    }

    private func spot(at finger: CGPoint, width: CGFloat, opacity: Double, in context: inout GraphicsContext) {
        guard width > 1 else { return }
        // Algo por encima del dedo, para que no tape lo que se está leyendo.
        let center = CGPoint(x: finger.x, y: finger.y - 34)
        var layer = context
        layer.translateBy(x: center.x, y: center.y)
        layer.scaleBy(x: 1, y: 0.3)
        let radius = width / 2
        layer.fill(
            Path(ellipseIn: CGRect(x: -radius, y: -radius, width: width, height: width)),
            with: .radialGradient(
                Gradient(stops: [
                    .init(color: .black.opacity(opacity), location: 0),
                    .init(color: .black.opacity(opacity), location: 0.62),
                    .init(color: .clear, location: 1),
                ]),
                center: .zero, startRadius: 0, endRadius: radius
            )
        )
    }
}

// MARK: - Tinta

/// Polvo que ocupa el sitio del texto sin dejar leerlo: motas muy finas que saltan un instante,
/// cada una en su dirección, y enseguida renacen en otro sitio.
struct HiddenTextInk: View {
    let color: Color
    let isAnimated: Bool
    var framesPerSecond: Double = 60
    var backingOpacity: Double = 0.14

    private static let opacityLevels = 4

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / framesPerSecond, paused: !isAnimated)) { timeline in
            Canvas { context, size in
                context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(color.opacity(backingOpacity)))
                let time = isAnimated ? timeline.date.timeIntervalSinceReferenceDate : 0
                let count = min(4_000, Int(size.width * size.height / 16))
                var levels = [Path](repeating: Path(), count: Self.opacityLevels)
                for index in 0..<count {
                    let mote = HiddenTextMote(index: index, time: time)
                    let level = min(Self.opacityLevels - 1, Int(mote.opacity * Double(Self.opacityLevels)))
                    levels[level].addRect(CGRect(
                        x: mote.x * size.width + mote.driftX - mote.diameter / 2,
                        y: mote.y * size.height + mote.driftY - mote.diameter / 2,
                        width: mote.diameter,
                        height: mote.diameter
                    ))
                }
                for (level, path) in levels.enumerated() {
                    let opacity = (Double(level) + 0.6) / Double(Self.opacityLevels)
                    context.fill(path, with: .color(color.opacity(opacity)))
                }
            }
        }
        .allowsHitTesting(false)
    }
}

/// Una mota en un instante. Al apagarse vuelve a nacer en otro sitio y con otro rumbo.
private struct HiddenTextMote {
    let x, y, driftX, driftY, diameter, opacity: Double

    init(index: Int, time: Double) {
        var random = MoteRandom(state: UInt64(index) &* 0x9E37_79B9_7F4A_7C15)
        let lifetime = 0.3 + 0.35 * random.next()
        let age = time / lifetime + random.next()
        let cycle = floor(age)
        let progress = age - cycle

        random = MoteRandom(state: random.state ^ (UInt64(cycle) &* 0xD1B5_4A32_D192_ED03))
        x = random.next()
        y = random.next()
        let angle = random.next() * 2 * .pi
        let distance = (12 + 5 * random.next()) * lifetime * (progress - 0.5)
        driftX = cos(angle) * distance
        driftY = sin(angle) * distance
        // La mayoría son diminutas; unas pocas, algo mayores y más vivas.
        let weight = random.next()
        diameter = 0.45 + 0.75 * weight * weight
        opacity = (0.4 + 0.6 * random.next()) * min(1, (1 - progress) / 0.25)
    }
}

private struct MoteRandom {
    var state: UInt64

    mutating func next() -> Double {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return Double((z ^ (z >> 31)) >> 11) / 9_007_199_254_740_992
    }
}

// MARK: - Gesto

/// Pulsación breve: al encenderse gana al scroll; un deslizamiento rápido sigue moviendo el feed.
private struct HiddenTextLensGesture: UIGestureRecognizerRepresentable {
    let onBegan: (CGPoint) -> Void
    let onMoved: (CGPoint) -> Void
    let onEnded: () -> Void

    func makeUIGestureRecognizer(context: Context) -> UILongPressGestureRecognizer {
        let recognizer = UILongPressGestureRecognizer()
        recognizer.minimumPressDuration = 0.14
        recognizer.allowableMovement = 8
        return recognizer
    }

    func handleUIGestureRecognizerAction(_ recognizer: UILongPressGestureRecognizer, context: Context) {
        let point = context.converter.localLocation
        switch recognizer.state {
        case .began: onBegan(point)
        case .changed: onMoved(point)
        case .ended, .cancelled, .failed: onEnded()
        default: break
        }
    }
}
