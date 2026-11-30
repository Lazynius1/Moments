import SwiftUI
import FirebaseAuth
import UIKit

// MARK: - Entrada (carga, error y reproductor)

/// Contenido del `.fullScreenCover` del resumen anual.
struct YearRecapView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var phase: Phase = .loading
    @State private var loadTask: Task<Void, Never>?

    private enum Phase {
        case loading
        case loaded(YearRecap)
        case unavailable
        case failed
    }

    var body: some View {
        GeometryReader { geo in
            let canvas = makeCanvas(geo)
            ZStack {
                RecapPalette.ink
                switch phase {
                case .loading:
                    YearRecapLoadingView(onClose: close)
                case .loaded(let recap):
                    YearRecapPlayerView(recap: recap, onClose: close)
                case .unavailable:
                    YearRecapMessageView(
                        title: RecapText.t("yearRecap.unavailable.title"),
                        message: RecapText.t("yearRecap.unavailable.message"),
                        retry: nil,
                        onClose: close
                    )
                case .failed:
                    YearRecapMessageView(
                        title: RecapText.t("yearRecap.error.title"),
                        message: RecapText.t("yearRecap.error.message"),
                        retry: { load(refresh: false) },
                        onClose: close
                    )
                }
            }
            .frame(width: canvas.size.width, height: canvas.size.height)
            .environment(\.recapCanvas, canvas)
            .environment(\.colorScheme, .dark)
        }
        .ignoresSafeArea()
        .statusBarHidden(true)
        .onAppear {
            RecapFont.registerIfNeeded()
            // El feed sigue montado debajo: sin esto su vídeo activo sonaría con la música.
            GlobalVideoManager.shared.beginPlaybackHold()
            if case .loading = phase { load(refresh: false) }
        }
        .onDisappear {
            loadTask?.cancel()
            GlobalVideoManager.shared.endPlaybackHold()
        }
    }

    private func makeCanvas(_ geo: GeometryProxy) -> RecapCanvas {
        let window = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first { $0.isKeyWindow }?.safeAreaInsets ?? .zero
        return RecapCanvas(
            size: geo.size,
            safeTop: max(geo.safeAreaInsets.top, window.top),
            safeBottom: max(geo.safeAreaInsets.bottom, window.bottom)
        )
    }

    private func load(refresh: Bool) {
        loadTask?.cancel()
        phase = .loading
        loadTask = Task { @MainActor in
            do {
                let recap = try await YearRecapService.shared.fetchRecap(refresh: refresh)
                guard !Task.isCancelled else { return }
                withAnimation(.easeInOut(duration: 0.35)) {
                    phase = recap.map { .loaded($0) } ?? .unavailable
                }
            } catch {
                guard !Task.isCancelled else { return }
                withAnimation(.easeInOut(duration: 0.3)) { phase = .failed }
            }
        }
    }

    private func close() {
        loadTask?.cancel()
        dismiss()
    }
}

// MARK: - Reloj y estado del reproductor

@MainActor
final class YearRecapPlayback: ObservableObject {
    let slides: [YearRecapSlide]
    @Published private(set) var index = 0
    @Published private(set) var isPaused = false
    /// La última pantalla ya se llenó: la barra deja de redibujarse.
    @Published private(set) var isSettled = false

    private var pauseReasons = Set<String>()
    private var accumulated: TimeInterval = 0
    private var resumedAt: Date?
    private var advanceTask: Task<Void, Never>?
    private var started = false

    init(slides: [YearRecapSlide]) {
        self.slides = slides.isEmpty ? [.intro, .final] : slides
    }

    var current: YearRecapSlide { slides[index] }

    func start() {
        guard !started else { return }
        started = true
        resetClock()
    }

    func stop() {
        advanceTask?.cancel()
        advanceTask = nil
        resumedAt = nil
        started = false
    }

    func next() {
        guard index < slides.count - 1 else {
            // La última pantalla se queda llena y quieta: ahí están los botones de compartir.
            accumulated = current.duration
            resumedAt = nil
            advanceTask?.cancel()
            isSettled = true
            return
        }
        go(to: index + 1)
    }

    func previous() {
        go(to: max(index - 1, 0))
    }

    func go(to newIndex: Int) {
        guard slides.indices.contains(newIndex) else { return }
        withAnimation(.easeInOut(duration: 0.35)) { index = newIndex }
        resetClock()
    }

    func pause(_ reason: String) {
        let wasPaused = !pauseReasons.isEmpty
        pauseReasons.insert(reason)
        guard !wasPaused else { return }
        if let resumedAt { accumulated += Date().timeIntervalSince(resumedAt) }
        resumedAt = nil
        advanceTask?.cancel()
        isPaused = true
    }

    func resume(_ reason: String) {
        guard pauseReasons.remove(reason) != nil, pauseReasons.isEmpty else { return }
        isPaused = false
        guard started else { return }
        resumedAt = Date()
        scheduleAdvance()
    }

    /// Progreso de la pantalla actual (0…1) en un instante dado.
    func progress(at date: Date) -> Double {
        var elapsed = accumulated
        if let resumedAt { elapsed += date.timeIntervalSince(resumedAt) }
        return min(max(elapsed / current.duration, 0), 1)
    }

    private func resetClock() {
        accumulated = 0
        isSettled = false
        advanceTask?.cancel()
        guard started else { return }
        if pauseReasons.isEmpty {
            resumedAt = Date()
            scheduleAdvance()
        } else {
            resumedAt = nil
        }
    }

    private func scheduleAdvance() {
        advanceTask?.cancel()
        let remaining = max(current.duration - accumulated, 0)
        let expected = index
        advanceTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(remaining * 1_000_000_000))
            guard let self, !Task.isCancelled, self.index == expected, self.pauseReasons.isEmpty else { return }
            self.next()
        }
    }
}

// MARK: - Reproductor

struct YearRecapPlayerView: View {
    let recap: YearRecap
    let onClose: () -> Void

    @StateObject private var playback: YearRecapPlayback
    @StateObject private var music = YearRecapMusic()
    @State private var avatar: UIImage?
    @State private var dragOffset: CGFloat = 0
    @State private var pressStart: Date?
    @State private var holdTask: Task<Void, Never>?
    @State private var isHolding = false
    /// Se presenta por item: la portada solo se abre cuando la imagen ya existe (con isPresented
    /// el contenido podía evaluarse antes de tener la imagen y quedaba en negro).
    @State private var storyMedia: CreatorMedia?
    @State private var activityImage: YearRecapActivityItem?
    @State private var isPreparingShare = false
    @Environment(\.recapCanvas) private var canvas
    @Environment(\.scenePhase) private var scenePhase

    init(recap: YearRecap, onClose: @escaping () -> Void) {
        self.recap = recap
        self.onClose = onClose
        _playback = StateObject(wrappedValue: YearRecapPlayback(slides: YearRecapSlide.sequence(for: recap)))
    }

    var body: some View {
        ZStack(alignment: .top) {
            slideStage
                .contentShape(Rectangle())
                .gesture(pressGesture)

            YearRecapChrome(
                playback: playback,
                music: music,
                avatar: avatar,
                recap: recap,
                onClose: close
            )

            if isPreparingShare {
                ProgressView()
                    .tint(.white)
                    .scaleEffect(1.3)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.black.opacity(0.35))
                    .transition(.opacity)
            }
        }
        .frame(width: canvas.size.width, height: canvas.size.height)
        .clipShape(RoundedRectangle(cornerRadius: dragOffset > 0 ? 36 : 0, style: .continuous))
        .scaleEffect(1 - min(dragOffset / max(canvas.size.height, 1), 1) * 0.12)
        .offset(y: dragOffset)
        .onAppear {
            playback.start()
            music.start()
        }
        .onDisappear {
            holdTask?.cancel()
            playback.stop()
            music.stop()
        }
        .task {
            avatar = await YearRecapService.loadImage(recap.profileImageURL)
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .active {
                playback.resume("background")
                music.resume()
            } else {
                playback.pause("background")
                music.suspend()
            }
        }
        .fullScreenCover(item: $storyMedia, onDismiss: {
            // El creador suelta la retención de vídeo al cerrarse; el resumen sigue abierto.
            GlobalVideoManager.shared.beginPlaybackHold()
            playback.resume("share")
            music.resume()
        }) { media in
            CreatorView(
                isCreatingStory: .constant(true),
                showCreatorView: Binding(
                    get: { storyMedia != nil },
                    set: { if !$0 { storyMedia = nil } }
                ),
                initialMedia: [media],
                openInStoryMode: true
            )
        }
        .sheet(item: $activityImage, onDismiss: {
            playback.resume("share")
        }) { item in
            QRShareSheet(activityItems: [item.image])
                .presentationDetents([.medium, .large])
                .ignoresSafeArea()
        }
    }

    private var slideStage: some View {
        ZStack {
            YearRecapSlideView(
                slide: playback.current,
                recap: recap,
                avatar: avatar,
                onShareStory: { share(.summary, destination: .story) },
                onShareMore: { share(.summary, destination: .system) },
                onSharePersonality: { share(.personality, destination: .story) }
            )
            .id(playback.index)
            .transition(.opacity)
        }
        .frame(width: canvas.size.width, height: canvas.size.height)
        .clipped()
    }

    // MARK: Gestos

    /// Un solo gesto: toque (35 % izquierda atrás, 65 % derecha adelante), mantener para pausar
    /// y deslizar hacia abajo para cerrar.
    private var pressGesture: some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .local)
            .onChanged { value in
                if pressStart == nil {
                    pressStart = Date()
                    holdTask?.cancel()
                    holdTask = Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 220_000_000)
                        guard !Task.isCancelled else { return }
                        isHolding = true
                        playback.pause("hold")
                    }
                }
                let dy = value.translation.height
                // Margen para que el temblor de un toque no cuente como arrastre.
                if dy > 10, dy > abs(value.translation.width) {
                    dragOffset = dy - 10
                    if !isHolding {
                        holdTask?.cancel()
                        isHolding = true
                        playback.pause("hold")
                    }
                }
            }
            .onEnded { value in
                holdTask?.cancel()
                let wasHolding = isHolding
                isHolding = false
                pressStart = nil
                let dy = value.translation.height
                let moved = hypot(value.translation.width, dy)
                if dy > 120 || value.predictedEndTranslation.height > 320 {
                    close()
                    return
                }
                withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { dragOffset = 0 }
                playback.resume("hold")
                guard !wasHolding, moved < 12 else { return }
                // La franja superior es de la cabecera (barras, cerrar, sonido).
                guard value.location.y > canvas.safeTop + 56 else { return }
                if value.location.x < canvas.size.width * 0.35 {
                    playback.previous()
                } else {
                    playback.next()
                }
            }
    }

    private func close() {
        holdTask?.cancel()
        playback.stop()
        music.stop()
        onClose()
    }

    // MARK: Compartir

    private func share(_ kind: YearRecapShareKind, destination: YearRecapShareDestination) {
        guard !isPreparingShare else { return }
        playback.pause("share")
        withAnimation(.easeOut(duration: 0.2)) { isPreparingShare = true }
        Task { @MainActor in
            let ownAvatar: UIImage?
            if let avatar {
                ownAvatar = avatar
            } else {
                ownAvatar = await YearRecapService.loadImage(recap.profileImageURL)
            }
            let image = YearRecapShareRenderer.render(kind, recap: recap, avatar: ownAvatar)
            withAnimation(.easeOut(duration: 0.2)) { isPreparingShare = false }
            guard let image else {
                HapticManager.shared.notification(.error)
                playback.resume("share")
                return
            }
            switch destination {
            case .story:
                music.suspend()
                storyMedia = CreatorMedia(
                    id: UUID().uuidString,
                    image: image,
                    videoURL: nil,
                    type: .image,
                    aspectRatio: .nineBySixteen,
                    recommendedAspectRatio: .nineBySixteen
                )
            case .system:
                activityImage = YearRecapActivityItem(image: image)
            }
        }
    }
}

struct YearRecapActivityItem: Identifiable {
    let id = UUID()
    let image: UIImage
}

enum YearRecapShareDestination {
    case story
    case system
}

// MARK: - Cabecera

private struct YearRecapChrome: View {
    @ObservedObject var playback: YearRecapPlayback
    @ObservedObject var music: YearRecapMusic
    let avatar: UIImage?
    let recap: YearRecap
    let onClose: () -> Void
    @Environment(\.recapCanvas) private var canvas

    private var tint: Color { playback.current.usesDarkChrome ? RecapPalette.ink : .white }

    var body: some View {
        VStack(spacing: 10) {
            YearRecapProgressBars(playback: playback, tint: tint)

            HStack(spacing: 8) {
                RecapAvatar(image: avatar, urlString: recap.profileImageURL, fallbackText: recap.username, fontSize: 12)
                    .frame(width: 28, height: 28)
                    .overlay(Circle().stroke(tint, lineWidth: 1.5))
                Text(RecapText.f("yearRecap.tray.label", RecapText.yearString(recap.year)))
                    .recapDisplay(13, weight: 700)
                    .foregroundStyle(tint)
                Spacer(minLength: 0)
                chromeButton(
                    systemName: music.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill",
                    label: RecapText.t(music.isMuted ? "yearRecap.a11y.unmute" : "yearRecap.a11y.mute")
                ) {
                    music.toggleMute()
                }
                chromeButton(systemName: "xmark", label: RecapText.t("yearRecap.a11y.close"), action: onClose)
            }
        }
        .padding(.top, canvas.safeTop + 6)
        .padding(.horizontal, 14)
        .animation(.easeInOut(duration: 0.3), value: playback.current.usesDarkChrome)
    }

    private func chromeButton(systemName: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(tint)
                .frame(width: 32, height: 32)
                .background(
                    Circle().fill(playback.current.usesDarkChrome ? RecapPalette.ink.opacity(0.12) : Color.black.opacity(0.25))
                )
                .background(Circle().fill(.ultraThinMaterial).opacity(playback.current.usesDarkChrome ? 0 : 1))
                .contentShape(Circle())
        }
        .buttonStyle(.momentsPressIcon)
        .accessibilityLabel(label)
    }
}

private struct YearRecapProgressBars: View {
    @ObservedObject var playback: YearRecapPlayback
    let tint: Color

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: playback.isPaused || playback.isSettled)) { context in
            let progress = playback.progress(at: context.date)
            HStack(spacing: 4) {
                ForEach(playback.slides.indices, id: \.self) { index in
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(tint.opacity(playback.current.usesDarkChrome ? 0.18 : 0.28))
                            Capsule()
                                .fill(tint)
                                .frame(width: geo.size.width * fill(for: index, progress: progress))
                        }
                    }
                    .frame(height: 3)
                }
            }
        }
        .accessibilityHidden(true)
    }

    private func fill(for index: Int, progress: Double) -> CGFloat {
        if index < playback.index { return 1 }
        if index > playback.index { return 0 }
        return CGFloat(progress)
    }
}

// MARK: - Carga y errores

struct YearRecapLoadingView: View {
    let onClose: () -> Void
    @Environment(\.recapCanvas) private var canvas

    var body: some View {
        ZStack {
            RecapIntroBackdrop()
            VStack(spacing: 18) {
                ProgressView()
                    .tint(RecapPalette.lime)
                    .scaleEffect(1.4)
                Text(RecapText.t("yearRecap.loading"))
                    .recapDisplay(17 * canvas.u, weight: 700)
                    .foregroundStyle(.white.opacity(0.9))
                    .modifier(RecapShimmer())
            }
            closeButton
        }
    }

    private var closeButton: some View {
        VStack {
            HStack {
                Spacer()
                RecapCloseButton(action: onClose)
            }
            Spacer()
        }
        .padding(.top, canvas.safeTop + 19)
        .padding(.horizontal, 14)
    }
}

struct YearRecapMessageView: View {
    let title: String
    let message: String
    let retry: (() -> Void)?
    let onClose: () -> Void
    @Environment(\.recapCanvas) private var canvas

    var body: some View {
        ZStack {
            RecapIntroBackdrop()
            VStack(spacing: 14 * canvas.u) {
                Text(title)
                    .recapDisplay(30 * canvas.u, tracking: -0.03)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.white)
                Text(message)
                    .font(RecapFont.display(16 * canvas.u, weight: 600))
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.white.opacity(0.8))
                if let retry {
                    Button(action: retry) {
                        Text(RecapText.t("yearRecap.error.retry"))
                            .recapDisplay(17 * canvas.u)
                            .foregroundStyle(RecapPalette.ink)
                            .padding(.horizontal, 28)
                            .padding(.vertical, 15)
                            .background(Capsule().fill(RecapPalette.lime))
                    }
                    .buttonStyle(.momentsPress(haptic: .light))
                    .padding(.top, 8)
                }
            }
            .padding(.horizontal, 36)
            VStack {
                HStack {
                    Spacer()
                    RecapCloseButton(action: onClose)
                }
                Spacer()
            }
            .padding(.top, canvas.safeTop + 19)
            .padding(.horizontal, 14)
        }
    }
}

private struct RecapCloseButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 32, height: 32)
                .background(Circle().fill(Color.black.opacity(0.25)))
                .background(Circle().fill(.ultraThinMaterial))
        }
        .buttonStyle(.momentsPressIcon)
        .accessibilityLabel(RecapText.t("yearRecap.a11y.close"))
    }
}

/// Brillo que recorre el texto mientras carga.
private struct RecapShimmer: ViewModifier {
    @State private var phase: CGFloat = -1
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .overlay {
                GeometryReader { geo in
                    LinearGradient(colors: [.clear, .white.opacity(0.85), .clear], startPoint: .leading, endPoint: .trailing)
                        .frame(width: geo.size.width * 0.5)
                        .offset(x: phase * geo.size.width * 1.5)
                }
                .mask(content)
                .allowsHitTesting(false)
            }
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(.linear(duration: 1.6).repeatForever(autoreverses: false)) { phase = 1 }
            }
    }
}
