import SwiftUI
import UIKit

/// Texto tapado que solo se lee bajo el dedo, como con una linterna. Nunca se revela entero.
struct HiddenTextView: View {
    let text: String
    var fontSize: CGFloat = 24
    /// Ancho de la zona visible; el alto es proporcional.
    var lensWidth: CGFloat = 170
    /// Segundos que tarda en volver a taparse lo que deja atrás el dedo.
    var trailDuration: Double = 0.45

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var lens = HiddenTextLens()

    private var label: some View {
        Text(text)
            .font(.system(size: fontSize, weight: .semibold))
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
            HiddenTextInk(isAnimated: !reduceMotion)
                .mask { label.blur(radius: fontSize * 0.2).scaleEffect(y: 1.04) }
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
        .padding(-inkMargin)
        // Con VoiceOver no se puede pasar el dedo: se lee el texto entero.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(text)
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
        let center = CGPoint(x: finger.x, y: finger.y - 30)
        var layer = context
        layer.translateBy(x: center.x, y: center.y)
        layer.scaleBy(x: 1, y: 0.46)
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

/// Partículas que ocupan el sitio del texto sin dejar leerlo.
private struct HiddenTextInk: View {
    let isAnimated: Bool

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 20, paused: !isAnimated)) { timeline in
            Canvas { context, size in
                context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.primary.opacity(0.2)))
                let time = isAnimated ? timeline.date.timeIntervalSinceReferenceDate : 0
                let count = min(1_400, Int(size.width * size.height / 38))
                var dots = Path()
                for index in 0..<count {
                    let seed = Double(index)
                    let x = Self.fraction(sin(seed * 12.9898) * 43_758.5453)
                    let y = Self.fraction(sin(seed * 78.233) * 12_543.1234)
                    let phase = time * (0.7 + x) + seed
                    let radius = 0.6 + 0.6 * (0.5 + 0.5 * sin(phase * 2))
                    dots.addEllipse(in: CGRect(
                        x: x * size.width + sin(phase) * 3,
                        y: y * size.height + cos(phase * 0.8) * 3,
                        width: radius * 2,
                        height: radius * 2
                    ))
                }
                context.fill(dots, with: .color(.primary.opacity(0.75)))
            }
        }
        .allowsHitTesting(false)
    }

    private static func fraction(_ value: Double) -> Double { value - floor(value) }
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

// MARK: - Prueba en el feed

#if DEBUG
/// Prototipo: textos de muestra y ajustes para decidir el tacto. No se publica nada.
struct HiddenTextPrototypeSection: View {
    @State private var lensWidth: CGFloat = 170
    @State private var trailDuration = 0.45

    var body: some View {
        VStack(alignment: .leading, spacing: 30) {
            sample(name: "derek", hidden: false, text: "Hoy he salido a pasear sin música y se me había olvidado lo bien que suena la calle.")
            sample(name: "lazynius", hidden: true, text: "Llevo tres semanas queriendo decirte que me gustas.")
            sample(name: "moments", hidden: true, text: "A veces hago como que no he visto el mensaje, pero es que me quedo pensando qué contestar y al final se me hace tarde. No es que no me importe, es justo al revés.")

            VStack(spacing: 10) {
                HStack {
                    Text(verbatim: "Tamaño \(Int(lensWidth))").frame(width: 100, alignment: .leading)
                    Slider(value: $lensWidth, in: 90...280)
                }
                HStack {
                    Text(verbatim: String(format: "Estela %.2f s", trailDuration)).frame(width: 100, alignment: .leading)
                    Slider(value: $trailDuration, in: 0...1.5)
                }
            }
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private func sample(name: String, hidden: Bool, text: String) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Circle()
                    .fill(Color.primary.opacity(0.1))
                    .frame(width: 40, height: 40)
                    .overlay { Text(verbatim: String(name.prefix(1)).uppercased()).font(.system(size: 16, weight: .bold)) }
                Text(verbatim: name).font(.system(size: 16, weight: .semibold))
                Spacer()
            }
            if hidden {
                HiddenTextView(text: text, lensWidth: lensWidth, trailDuration: trailDuration)
            } else {
                Text(verbatim: text)
                    .font(.system(size: 24, weight: .semibold))
                    .lineSpacing(7)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
#endif
