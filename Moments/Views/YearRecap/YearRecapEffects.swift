import SwiftUI
import CoreText
import Kingfisher
import UIKit

// MARK: - Entradas animadas

enum RecapEntranceKind {
    /// Sube 40 pt con rebote.
    case rise
    /// Aparece desde pequeño y girado.
    case pop
    /// Entra desde la derecha.
    case slideLeft
}

private struct RecapEntrance: ViewModifier {
    let kind: RecapEntranceKind
    let delay: Double
    @State private var shown = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.recapCanvas) private var canvas

    func body(content: Content) -> some View {
        content
            .opacity(shown ? 1 : 0)
            .scaleEffect(shown ? 1 : (kind == .pop ? 0.2 : (kind == .rise ? 0.96 : 1)))
            .rotationEffect(.degrees(shown || kind != .pop ? 0 : -12))
            .offset(
                x: shown || kind != .slideLeft ? 0 : 260 * canvas.u,
                y: shown || kind != .rise ? 0 : 40 * canvas.u
            )
            .onAppear {
                guard !shown else { return }
                if reduceMotion {
                    withAnimation(.easeOut(duration: 0.3).delay(delay * 0.5)) { shown = true }
                    return
                }
                let animation: Animation
                switch kind {
                case .rise: animation = .spring(response: 0.75, dampingFraction: 0.72)
                case .pop: animation = .spring(response: 0.62, dampingFraction: 0.55)
                case .slideLeft: animation = .spring(response: 0.85, dampingFraction: 0.86)
                }
                withAnimation(animation.delay(delay)) { shown = true }
            }
    }
}

extension View {
    func recapEntrance(_ kind: RecapEntranceKind = .rise, delay: Double = 0) -> some View {
        modifier(RecapEntrance(kind: kind, delay: delay))
    }

    /// Tipografía display del resumen (Bricolage 800) con interletrado en em, como en el prototipo.
    func recapDisplay(_ size: CGFloat, tracking em: CGFloat = 0, weight: CGFloat = 800) -> some View {
        font(RecapFont.display(size, weight: weight)).tracking(size * em)
    }

    func recapSerif(_ size: CGFloat, tracking em: CGFloat = -0.01) -> some View {
        font(RecapFont.serif(size)).tracking(size * em)
    }
}

// MARK: - Contador

/// Número que cuenta hacia arriba con easeOutQuart (1,3 s).
struct RecapCountUp: View {
    let target: Int
    var delay: Double = 0.25
    @State private var value: Double = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        RecapCountingText(value: value)
            .onAppear {
                guard value == 0, target > 0 else { return }
                if reduceMotion {
                    value = Double(target)
                    return
                }
                withAnimation(.timingCurve(0.25, 1, 0.5, 1, duration: 1.3).delay(delay)) {
                    value = Double(target)
                }
            }
            .accessibilityLabel(RecapText.number(target))
    }
}

private struct RecapCountingText: View, Animatable {
    var value: Double
    var animatableData: Double {
        get { value }
        set { value = newValue }
    }

    var body: some View {
        Text(RecapText.number(Int(value.rounded())))
    }
}

// MARK: - Grano

/// Ruido de película: una textura generada una sola vez que se desplaza a saltos (4 por segundo).
struct RecapGrain: View {
    var opacity: Double = 0.16
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let tile: UIImage = {
        let side = 160
        var pixels = [UInt8](repeating: 0, count: side * side)
        var generator = SystemRandomNumberGenerator()
        for i in pixels.indices {
            pixels[i] = UInt8.random(in: 0...255, using: &generator)
        }
        let provider = CGDataProvider(data: Data(pixels) as CFData)
        guard let provider,
              let image = CGImage(
                width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: side,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: 0),
                provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
              ) else { return UIImage() }
        return UIImage(cgImage: image, scale: 2, orientation: .up)
    }()

    private static let steps: [CGSize] = [
        .zero, CGSize(width: -9, height: 6), CGSize(width: 6, height: -9), CGSize(width: -6, height: -3)
    ]

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.25)) { context in
            let step = reduceMotion ? 0 : Int(context.date.timeIntervalSinceReferenceDate * 4) % Self.steps.count
            GeometryReader { geo in
                Image(uiImage: Self.tile)
                    .resizable(resizingMode: .tile)
                    .frame(width: geo.size.width + 40, height: geo.size.height + 40)
                    .offset(x: -20 + Self.steps[step].width, y: -20 + Self.steps[step].height)
            }
        }
        .opacity(opacity)
        .blendMode(.overlay)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

// MARK: - Texto en contorno

/// Contornos de glifos con CoreText: SwiftUI no sabe trazar solo el borde de un texto.
enum RecapGlyphPath {
    struct Glyphs {
        let path: CGPath
        let size: CGSize
    }

    private static var cache: [String: Glyphs] = [:]

    static func make(_ string: String, size: CGFloat, tracking em: CGFloat) -> Glyphs {
        let key = "\(string)|\(Int(size * 10))|\(em)"
        if let cached = cache[key] { return cached }
        let font = RecapFont.displayCTFont(size)
        let attributed = NSAttributedString(string: string, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTKernAttributeName as String): size * em
        ])
        let line = CTLineCreateWithAttributedString(attributed)
        let path = CGMutablePath()
        let ascent = CTFontGetAscent(font)
        let descent = CTFontGetDescent(font)
        let runs = (CTLineGetGlyphRuns(line) as? [CTRun]) ?? []
        for run in runs {
            let attributes = CTRunGetAttributes(run) as NSDictionary
            let runFontValue = attributes[kCTFontAttributeName as String]
            let runFont = runFontValue.map { $0 as! CTFont } ?? font
            let count = CTRunGetGlyphCount(run)
            guard count > 0 else { continue }
            var glyphs = [CGGlyph](repeating: 0, count: count)
            var positions = [CGPoint](repeating: .zero, count: count)
            CTRunGetGlyphs(run, CFRange(location: 0, length: 0), &glyphs)
            CTRunGetPositions(run, CFRange(location: 0, length: 0), &positions)
            for index in 0..<count {
                guard let glyph = CTFontCreatePathForGlyph(runFont, glyphs[index], nil) else { continue }
                // CoreText dibuja con el eje Y hacia arriba; la línea base queda en `ascent`.
                let transform = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: positions[index].x, ty: ascent - positions[index].y)
                path.addPath(glyph, transform: transform)
            }
        }
        let width = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
        let result = Glyphs(path: path, size: CGSize(width: max(width, 1), height: ascent + descent))
        cache[key] = result
        return result
    }
}

private struct RecapPathShape: Shape {
    let path: CGPath
    func path(in rect: CGRect) -> Path { Path(path) }
}

/// Fila gigante que se desplaza sin fin (14 s por vuelta), en contorno o rellena.
struct RecapMarqueeRow: View {
    let text: String
    let fontSize: CGFloat
    var reversed = false
    var fill: Color? = nil
    var stroke: Color = .white.opacity(0.16)
    var duration: Double = 14
    @State private var phase: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let glyphs = RecapGlyphPath.make(text, size: fontSize, tracking: -0.06)
        let segment = glyphs.size.width + 30 * fontSize / 170
        HStack(spacing: 0) {
            ForEach(0..<3, id: \.self) { _ in
                glyphShape(glyphs)
                    .frame(width: segment, height: fontSize * 0.86, alignment: .leading)
            }
        }
        .fixedSize()
        .offset(x: reversed ? -segment + phase * segment : -phase * segment)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: fontSize * 0.86)
        .onAppear {
            guard !reduceMotion, phase == 0 else { return }
            withAnimation(.linear(duration: duration).repeatForever(autoreverses: false)) { phase = 1 }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private func glyphShape(_ glyphs: RecapGlyphPath.Glyphs) -> some View {
        Group {
            if let fill {
                RecapPathShape(path: glyphs.path).fill(fill)
            } else {
                RecapPathShape(path: glyphs.path).stroke(stroke, lineWidth: 2)
            }
        }
        .frame(width: glyphs.size.width, height: glyphs.size.height)
        .frame(height: fontSize * 0.86)
    }
}

// MARK: - Gota con degradado cónico

/// Borde orgánico que cambia de forma (6 s) y gira (9 s) detrás de la foto.
struct RecapBlobShape: Shape {
    var phase: Double
    var animatableData: Double {
        get { phase }
        set { phase = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let radius = min(rect.width, rect.height) / 2
        var path = Path()
        let steps = 96
        for step in 0...steps {
            let t = Double(step) / Double(steps) * .pi * 2
            // Coeficientes enteros: la forma es periódica y el bucle no da saltos.
            let wobble = 0.93 + 0.045 * sin(2 * t + phase) + 0.03 * sin(3 * t - 2 * phase) + 0.02 * cos(t + phase)
            let point = CGPoint(x: center.x + CGFloat(cos(t) * wobble) * radius, y: center.y + CGFloat(sin(t) * wobble) * radius)
            if step == 0 { path.move(to: point) } else { path.addLine(to: point) }
        }
        path.closeSubpath()
        return path
    }
}

struct RecapBlobRing: View {
    @State private var phase: Double = 0
    @State private var spin: Double = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        RecapBlobShape(phase: phase)
            .fill(RecapPalette.ringGradient)
            .rotationEffect(.degrees(spin))
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(.linear(duration: 6).repeatForever(autoreverses: false)) { phase = .pi * 2 }
                withAnimation(.linear(duration: 9).repeatForever(autoreverses: false)) { spin = 360 }
            }
    }
}

// MARK: - Avatares

/// Foto remota o inicial sobre color; para el propio usuario se pasa la imagen ya descargada.
struct RecapAvatar: View {
    var image: UIImage? = nil
    var urlString: String? = nil
    var fallbackText: String = ""
    var fallbackColor: Color = RecapPalette.purple
    var fontSize: CGFloat = 30

    var body: some View {
        ZStack {
            fallbackColor
            Text(initial)
                .recapDisplay(fontSize)
                .foregroundStyle(.white)
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else if let urlString, let url = URL(string: urlString) {
                KFImage(url)
                    .cancelOnDisappear(true)
                    .fade(duration: 0.2)
                    .resizable()
                    .scaledToFill()
            }
        }
        .clipShape(Circle())
    }

    private var initial: String {
        String(fallbackText.trimmingCharacters(in: CharacterSet(charactersIn: "@ ")).prefix(1)).uppercased()
    }
}

// MARK: - Texto vertical

/// Gira el contenido 90° y le da el tamaño girado; `band` fija el ancho visible (line-height del prototipo).
struct RecapRotatedLayout: Layout {
    var band: CGFloat?

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let size = subviews.first?.sizeThatFits(.unspecified) ?? .zero
        return CGSize(width: band ?? size.height, height: size.width)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let subview = subviews.first else { return }
        let size = subview.sizeThatFits(.unspecified)
        subview.place(at: CGPoint(x: bounds.midX, y: bounds.midY), anchor: .center, proposal: ProposedViewSize(size))
    }
}

// MARK: - Corazones

/// Explosión de 22 emojis desde un punto, una vez por aparición.
struct RecapHeartsBurst: View {
    struct Particle: Identifiable {
        let id: Int
        let emoji: String
        let dx: CGFloat
        let dy: CGFloat
        let rotation: Double
        let delay: Double
    }

    let origin: CGPoint
    @State private var particles: [Particle] = []
    @State private var fired = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.recapCanvas) private var canvas

    var body: some View {
        ZStack {
            ForEach(particles) { particle in
                Text(particle.emoji)
                    .font(.system(size: 26 * canvas.u))
                    .modifier(RecapHeartFlight(progress: fired ? 1 : 0, dx: particle.dx, dy: particle.dy, rotation: particle.rotation))
                    .animation(.easeOut(duration: 1.6).delay(particle.delay), value: fired)
                    .position(origin)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onAppear {
            guard !reduceMotion, particles.isEmpty else { return }
            let emojis = ["❤️", "💖", "✨", "🔥"]
            particles = (0..<22).map { index in
                Particle(
                    id: index,
                    emoji: emojis[index % emojis.count],
                    dx: CGFloat.random(in: -160...160) * canvas.u,
                    dy: CGFloat.random(in: -300 ... -40) * canvas.u,
                    rotation: Double.random(in: -45...45),
                    delay: 1 + Double.random(in: 0...0.4)
                )
            }
            DispatchQueue.main.async { fired = true }
        }
    }
}

private struct RecapHeartFlight: ViewModifier, Animatable {
    var progress: Double
    let dx: CGFloat
    let dy: CGFloat
    let rotation: Double

    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        content
            .scaleEffect(0.4 + 0.9 * progress)
            .rotationEffect(.degrees(rotation * progress))
            .offset(x: dx * progress, y: dy * progress)
            .opacity(progress <= 0.001 ? 0 : 1 - progress)
    }
}

// MARK: - Anillos de eco

struct RecapEchoRing: View {
    let delay: Double
    @State private var expanded = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Circle()
            .stroke(Color.white.opacity(0.75), lineWidth: 3)
            .scaleEffect(expanded ? 1.35 : 0.35)
            .opacity(expanded ? 0 : 1)
            .onAppear {
                guard !reduceMotion, !expanded else { return }
                withAnimation(.easeOut(duration: 2.6).repeatForever(autoreverses: false).delay(delay)) { expanded = true }
            }
    }
}

// MARK: - Pin del mapa

struct RecapPulsingPin: View {
    @State private var pulse = false

    var body: some View {
        ZStack {
            Circle()
                .fill(RecapPalette.pink.opacity(0.7))
                .frame(width: 18, height: 18)
                .scaleEffect(pulse ? 3.4 : 1)
                .opacity(pulse ? 0 : 0.7)
            Circle()
                .fill(RecapPalette.pink)
                .overlay(Circle().stroke(Color.white, lineWidth: 3))
                .frame(width: 18, height: 18)
        }
        .onAppear {
            withAnimation(.easeOut(duration: 1.8).repeatForever(autoreverses: false)) { pulse = true }
        }
    }
}

// MARK: - Degradado de malla

/// Cuatro manchas difuminadas que giran y respiran (10 s, ida y vuelta).
struct RecapMeshBackground: View {
    var animated = true
    @State private var moved = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width * 1.6
            let h = geo.size.height * 1.6
            ZStack {
                blob(RecapPalette.pink, x: 0.2, y: 0.3, r: 0.4, w: w, h: h)
                blob(RecapPalette.purple, x: 0.8, y: 0.2, r: 0.4, w: w, h: h)
                blob(RecapPalette.orange, x: 0.6, y: 0.8, r: 0.45, w: w, h: h)
                blob(RecapPalette.lime, x: 0.2, y: 0.85, r: 0.35, w: w, h: h)
            }
            .frame(width: w, height: h)
            .blur(radius: 30)
            .rotationEffect(.degrees(moved ? 25 : 0))
            .scaleEffect(moved ? 1.15 : 1)
            .position(x: geo.size.width / 2, y: geo.size.height / 2)
        }
        .allowsHitTesting(false)
        .onAppear {
            guard animated, !reduceMotion, !moved else { return }
            withAnimation(.easeInOut(duration: 10).repeatForever(autoreverses: true)) { moved = true }
        }
    }

    private func blob(_ color: Color, x: CGFloat, y: CGFloat, r: CGFloat, w: CGFloat, h: CGFloat) -> some View {
        // radial-gradient(r% r% at x y, color, transparent 70%)
        Ellipse()
            .fill(RadialGradient(colors: [color, color.opacity(0)], center: .center, startRadius: 0, endRadius: 0.7 * r * w))
            .frame(width: 1.4 * r * w, height: 1.4 * r * h)
            .position(x: x * w, y: y * h)
    }
}

// MARK: - Carta

/// Brillo holográfico: una franja clara que gira encima del frente de la carta.
struct RecapHoloSheen: View {
    var animated = true
    @State private var spin: Double = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geo in
            let side = max(geo.size.width, geo.size.height) * 2.2
            AngularGradient(
                stops: [
                    .init(color: .clear, location: 0),
                    .init(color: .clear, location: 0.40),
                    .init(color: .white.opacity(0.45), location: 0.48),
                    .init(color: .clear, location: 0.56),
                    .init(color: .clear, location: 1)
                ],
                center: .center
            )
            .frame(width: side, height: side)
            .rotationEffect(.degrees(spin))
            .position(x: geo.size.width / 2, y: geo.size.height / 2)
        }
        .blendMode(.overlay)
        .allowsHitTesting(false)
        .onAppear {
            guard animated, !reduceMotion else { return }
            withAnimation(.linear(duration: 5).repeatForever(autoreverses: false)) { spin = 360 }
        }
    }
}

/// Rayas diagonales del reverso (45°, 18 pt).
struct RecapStripes: View {
    var body: some View {
        Canvas { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(RecapPalette.purple))
            let period: CGFloat = 36
            let total = size.width + size.height
            var x: CGFloat = -size.height
            while x < total {
                var stripe = Path()
                stripe.move(to: CGPoint(x: x + period / 2, y: 0))
                stripe.addLine(to: CGPoint(x: x + period, y: 0))
                stripe.addLine(to: CGPoint(x: x + period - size.height, y: size.height))
                stripe.addLine(to: CGPoint(x: x + period / 2 - size.height, y: size.height))
                stripe.closeSubpath()
                context.fill(stripe, with: .color(RecapPalette.stripe))
                x += period
            }
        }
    }
}

/// Giro 3D de la carta: muestra el reverso hasta los 90° y luego el frente.
struct RecapFlipCard<Front: View, Back: View>: View {
    var flipped = true
    @ViewBuilder let front: () -> Front
    @ViewBuilder let back: () -> Back
    @State private var angle: Double = 180
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        RecapFlipBody(angle: flipped ? angle : 0, front: front, back: back)
            .onAppear {
                guard flipped, angle != 0 else { return }
                if reduceMotion {
                    angle = 0
                    return
                }
                withAnimation(.spring(response: 1.1, dampingFraction: 0.62).delay(0.5)) { angle = 0 }
            }
    }
}

private struct RecapFlipBody<Front: View, Back: View>: View, Animatable {
    var angle: Double
    let front: () -> Front
    let back: () -> Back

    var animatableData: Double {
        get { angle }
        set { angle = newValue }
    }

    var body: some View {
        let normalized = abs(angle.truncatingRemainder(dividingBy: 360))
        let showsBack = normalized > 90 && normalized < 270
        ZStack {
            if showsBack {
                back().rotation3DEffect(.degrees(180), axis: (x: 0, y: 1, z: 0))
            } else {
                front()
            }
        }
        .rotation3DEffect(.degrees(angle), axis: (x: 0, y: 1, z: 0), perspective: 0.45)
        .scaleEffect(0.9 + 0.1 * (1 - min(abs(angle), 180) / 180))
    }
}
