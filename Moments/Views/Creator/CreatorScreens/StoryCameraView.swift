import SwiftUI
import AVFoundation
import Photos
import UIKit

// MARK: - Story Camera View
struct StoryCameraView: View {
    @State private var audioSession = MomentsAudioSessionLease()
    @State private var audioActivationTask: Task<Void, Never>?
    @Binding var selectedMediaItems: [CreatorMedia]
    @Binding var currentFlow: CreatorView.CreatorFlow
    @Binding var showCreatorView: Bool
    @Binding var startsInTextMode: Bool
    @Binding var isModeBarHidden: Bool
    @Binding var isModeBarOverCamera: Bool

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.momentsDivisionRegions) private var momentsDivisionRegions
    @Environment(\.momentsToolbarVerticalEdge) private var toolbarVerticalEdge
    /// `onHingeChange`: `.unknown` es iPhone. El cerrado del Duo es `.closed`.
    @State private var hingePose: StoryCameraHingePose = .unknown
    private var safeAreaTintColor: Color {
        colorScheme == .dark ? Color(hex: "0B1215") : Color(hex: "FAF9F6")
    }
    private var topControlForegroundColor: Color {
        colorScheme == .dark ? .white : Color.black.opacity(0.82)
    }
    private var topControlStrokeColor: Color {
        colorScheme == .dark ? Color.white.opacity(0.12) : Color.black.opacity(0.08)
    }

    @State private var showingGallery = false
    @State private var cameraPosition: AVCaptureDevice.Position = .back
    @State private var flashMode: AVCaptureDevice.FlashMode = .off
    @State private var isRecording = false
    @State private var recordingTimer: Timer?
    @State private var recordingDuration: TimeInterval = 0
    @State private var zoomLevel: CGFloat = 1.0
    @State private var lastZoomLevel: CGFloat = 1.0
    @State private var capturePhotoTrigger = false
    @State private var centerStageEnabled = true
    @State private var centerStageAvailable = false
    @State private var lastGalleryImage: UIImage?
    @StateObject private var orientationManager = OrientationManager.shared
    @StateObject private var cameraKit = CameraKitController()
    @State private var usingCameraKit = false

    private var deviceOrientation: UIDeviceOrientation {
        orientationManager.orientation
    }

    private var rotationAngle: Double {
        switch deviceOrientation {
        case .landscapeLeft: return 90
        case .landscapeRight: return -90
        case .portraitUpsideDown: return 180
        default: return 0
        }
    }

    /// Duo con bisagra. `.unknown` es iPhone y no entra aquí.
    private var usesDuoSystemChrome: Bool {
        hingePose != .unknown
    }

    /// Libro horizontal (bisagra vertical): cámara | galería. Parcial y del todo abierto.
    /// En vertical los dos modos van a pantalla completa.
    private var openHingeIsSideBySide: Bool {
        guard hingePose == .partiallyOpen || hingePose == .fullyOpen else { return false }
        if let division = momentsDivisionRegions.first(where: { $0.width > 1 && $0.height > 1 }) {
            return division.height >= division.width
        }
        return toolbarVerticalEdge != nil
    }

    var body: some View {
        closedAwareCamera
            .modifier(StoryCameraHingeObserver(pose: $hingePose))
    }

    @ViewBuilder
    private var closedAwareCamera: some View {
        if usesDuoSystemChrome {
            NavigationStack {
                cameraShell
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar(.visible, for: .navigationBar)
                    .toolbar { closedDuoCameraToolbar }
            }
        } else {
            cameraShell
        }
    }

    private var cameraShell: some View {
        CameraAccessBoundary(requiresMicrophone: true, onCancel: { showCreatorView = false }) {
            if openHingeIsSideBySide, #available(iOS 27.1, *) {
                ArrangementView {
                    cameraContent
                } secondary: {
                    StoryGalleryPicker(onSelect: { media in
                        selectedMediaItems = [media]
                        currentFlow = .storyEditing
                    }, inline: true)
                }
                .arrangementViewStyle(.split.axes(.horizontal))
            } else {
                cameraContent
            }
        }
        // La pantalla de permisos tiene sus propios botones abajo.
        .onAppear { isModeBarHidden = !hasCameraAccess }
        .onDisappear { isModeBarHidden = false }
    }

    private var hasCameraAccess: Bool {
        AVCaptureDevice.authorizationStatus(for: .video) == .authorized
            && AVAudioApplication.shared.recordPermission == .granted
    }

    private var cameraContent: some View {
        GeometryReader { proxy in
            let adaptiveLayout = storyAdaptiveCanvasLayout(
                in: proxy.size,
                safeAreaInsets: UIEdgeInsets(
                    top: proxy.safeAreaInsets.top,
                    left: proxy.safeAreaInsets.leading,
                    bottom: proxy.safeAreaInsets.bottom,
                    right: proxy.safeAreaInsets.trailing
                ),
                divisionRegions: momentsDivisionRegions,
                prefersSideControls: false
            )
            let captureRect: CGRect = {
                if hingePose == .unknown {
                    return adaptiveLayout.canvasRect
                }
                if hingePose == .closed {
                    return closedDuoCaptureRect(in: proxy)
                }
                return duoPaneCaptureRect(in: proxy)
            }()
            let placesControlsOnCanvas = usesDuoSystemChrome
            let modeBarY = proxy.size.height - CreatorModeDial.centerFromBottom
            // El disparador (radio 44) cabe entero en el visor y nunca pisa la barra de modos.
            let captureButtonY = min(
                captureRect.maxY - (placesControlsOnCanvas ? 72 : 56),
                modeBarY - CreatorModeDial.barHeight / 2 - 52
            )
            let controlY = placesControlsOnCanvas ? captureButtonY : modeBarY
            let modeBarOverlapsCanvas = captureRect.maxY > modeBarY - CreatorModeDial.barHeight / 2

            ZStack {
                safeAreaTintColor
                    .ignoresSafeArea()

                // Camera preview: tu cámara nativa por defecto; Camera Kit solo cuando hay lente activa.
                Group {
                    if usingCameraKit {
                        CameraKitPreviewRepresentable(
                            previewView: cameraKit.previewView,
                            canvasSize: captureRect.size,
                            onViewportUpdate: { size in
                            cameraKit.updateViewport(forCanvasSize: size)
                            }
                        )
                    } else {
                        CameraPreviewRepresentable(
                            cameraPosition: $cameraPosition,
                            flashMode: $flashMode,
                            isRecording: $isRecording,
                            zoomLevel: $zoomLevel,
                            capturePhotoTrigger: $capturePhotoTrigger,
                            centerStageEnabled: $centerStageEnabled,
                            centerStageAvailable: $centerStageAvailable,
                            prefersMaximumCaptureQuality: true,
                            enablesCenterStageControls: true,
                            deviceOrientation: deviceOrientation,
                            onImageCaptured: { image in handleCapturedImage(image) },
                            onVideoCaptured: { videoURL in handleCapturedVideo(videoURL) }
                        )
                    }
                }
                .frame(width: captureRect.width, height: captureRect.height)
                .clipShape(RoundedRectangle(cornerRadius: storyViewerCanvasCornerRadius, style: .continuous))
                .position(x: captureRect.midX, y: captureRect.midY)
                .gesture(
                    MagnifyGesture()
                        .onChanged { value in
                            let newZoom = lastZoomLevel * value.magnification
                            zoomLevel = min(max(newZoom, 1.0), 5.0)
                            if usingCameraKit { cameraKit.setZoom(zoomLevel) }
                        }
                        .onEnded { value in
                            lastZoomLevel = zoomLevel
                        }
                )

                if !usesDuoSystemChrome {
                    topControlsOverlay
                        .frame(width: captureRect.width, height: captureRect.height, alignment: .top)
                        .position(x: captureRect.midX, y: captureRect.midY)

                    textModeButtonOverlay
                        .position(x: captureRect.maxX - 26, y: captureRect.midY)
                }

                // Bottom controls
                recordingStatusView
                    .position(x: captureRect.midX, y: captureButtonY - 98)

                bottomSideControls
                    .frame(
                        width: placesControlsOnCanvas
                            ? max(captureRect.width - 28, 120)
                            : ((!openHingeIsSideBySide && adaptiveLayout.usesSupplementaryControls)
                                ? max(adaptiveLayout.controlsRect.width - 24, 120)
                                // Botones a los extremos: el centro es de la barra de modos.
                                : proxy.size.width)
                    )
                    .position(
                        x: placesControlsOnCanvas
                            ? captureRect.midX
                            : ((!openHingeIsSideBySide && adaptiveLayout.usesSupplementaryControls) ? adaptiveLayout.controlsRect.midX : captureRect.midX),
                        y: placesControlsOnCanvas
                            ? controlY
                            : ((!openHingeIsSideBySide && adaptiveLayout.usesSupplementaryControls) ? adaptiveLayout.controlsRect.midY : controlY)
                    )
                    // Prioridad de toque sobre el UICollectionView de LensReel (ancho completo, declarado después),
                    // que puede robar toques en el margen entre ambos aunque no tenga contenido visible ahí.
                    .zIndex(1)

                // Filtros AR desactivados mientras solo haya lentes demo (ver SnapCameraKitConfiguration.isFeatureEnabled).
                // LensReel siempre se muestra: incluye el botón de disparo (overlay), no solo el carrusel de lentes.
                // Con el flag desactivado, cameraKit.lenses queda vacío (prepareLenses() no llega a cargarlas),
                // así que el carrusel solo ofrece "sin filtro" y el disparador sigue funcionando con la cámara nativa.
                LensReel(
                    lenses: SnapCameraKitConfiguration.isFeatureEnabled ? cameraKit.lenses : [],
                    isRecording: $isRecording,
                    onSelect: { lens in
                        guard SnapCameraKitConfiguration.isFeatureEnabled else { return }
                        if let lens {
                            if usingCameraKit {
                                cameraKit.selectLens(lens)
                            } else {
                                // Sin filtro -> con filtro: ocultar nativa (se para sola) y encender CK, aplicando la lente al arrancar.
                                usingCameraKit = true
                                cameraKit.activateCamera(applyingLens: lens)
                            }
                        } else {
                            // Volver a "sin filtro": apagar CK y volver a la cámara nativa.
                            cameraKit.selectLens(nil)
                            cameraKit.deactivateCamera()
                            usingCameraKit = false
                        }
                    },
                    onCapturePhoto: { takePhoto() },
                    onStartVideo: { startRecording() },
                    onStopVideo: { stopRecording() }
                )
                .frame(width: captureRect.width)
                .position(x: captureRect.midX, y: captureButtonY)
            }
            .onChange(of: modeBarOverlapsCanvas, initial: true) { _, overlaps in
                isModeBarOverCamera = overlaps
            }
        }
        .sheet(isPresented: $showingGallery) {
            StoryGalleryPicker { media in
                selectedMediaItems = [media]
                currentFlow = .storyEditing
            }
        }

        .onAppear {
            isModeBarHidden = false
            loadLastGalleryImage()
            orientationManager.startTracking()
            cameraKit.onCapturedPhoto = { image in handleCapturedImage(image) }
            cameraKit.onCapturedVideo = { url in handleCapturedVideo(url) }
            cameraKit.prepareLenses()
        }
        .onReceive(NotificationCenter.default.publisher(for: MomentsAudioSession.interruptionNotification)) { _ in
            stopRecording(); audioActivationTask?.cancel(); audioSession.deactivate()
        }
        .onDisappear {
            stopRecording()
            orientationManager.stopTracking()
            cameraKit.stop()
            audioActivationTask?.cancel()
            audioSession.deactivate()
        }
        .onChange(of: isRecording) { _, recording in
            isModeBarHidden = recording
            DuoCameraAccessoryCoordinator.shared.updateRecording(
                recording,
                duration: recordingDuration
            )
        }
        .onChange(of: recordingDuration) { _, duration in
            DuoCameraAccessoryCoordinator.shared.updateRecording(
                isRecording,
                duration: duration
            )
        }
    }

    /// Abierto: el 9:16 usa la pantalla (o la mitad, en horizontal) sin restar
    /// otra vez el safe area. Así el obturador cabe dentro.
    private func duoPaneCaptureRect(in proxy: GeometryProxy) -> CGRect {
        let inset: CGFloat = 8
        return creatorMomentsAspectRect(
            aspectRatio: creatorMomentsCaptureAspectRatio,
            in: CGRect(
                x: inset,
                y: inset,
                width: max(proxy.size.width - inset * 2, 1),
                height: max(proxy.size.height - inset * 2, 1)
            )
        )
    }
    private func closedDuoCaptureRect(in proxy: GeometryProxy) -> CGRect {
        let windowInsets = storyCameraWindowInsets()
        let viewport = storyCameraViewportSize(for: proxy)
        let horizontalInsets = proxy.safeAreaInsets.leading + proxy.safeAreaInsets.trailing
        let canvasSize = CGSize(
            width: max(viewport.width - horizontalInsets, 1),
            height: viewport.height
        )
        return creatorMomentsCaptureRect(
            in: canvasSize,
            topInset: windowInsets.top,
            bottomInset: windowInsets.bottom
        ).offsetBy(dx: proxy.safeAreaInsets.leading, dy: 0)
    }

    private func storyCameraWindowInsets() -> UIEdgeInsets {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        return scene?.windows.first { $0.isKeyWindow }?.safeAreaInsets ?? .zero
    }

    private func storyCameraViewportSize(for proxy: GeometryProxy) -> CGSize {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        guard let bounds = scene?.windows.first(where: { $0.isKeyWindow })?.bounds else {
            return proxy.size
        }
        return CGSize(
            width: max(proxy.size.width, bounds.width),
            height: max(proxy.size.height, bounds.height)
        )
    }

    @ToolbarContentBuilder
    private var closedDuoCameraToolbar: some ToolbarContent {
        if #available(iOS 27.1, *) {
            ToolbarItem(placement: .cancellationAction) {
                Button {
                    showCreatorView = false
                } label: {
                    Label("common.close", systemImage: "xmark")
                }
            }
            ToolbarItemGroup(placement: .primaryAction) {
                Button(action: toggleFlash) {
                    Label("Flash", systemImage: flashIcon)
                }
                Button(action: openTextStoryMode) {
                    Label("Aa", systemImage: "textformat")
                }
            }
            .axisBehavior(.verticalPreferred)
        }
    }

    private var flashIcon: String {
        switch flashMode {
        case .off: return "bolt.slash"
        case .on: return "bolt.fill"
        case .auto: return "bolt.badge.a"
        @unknown default: return "bolt.slash"
        }
    }

    private var topControlsOverlay: some View {
        VStack {
            HStack(spacing: 10) {
                roundControlButton(systemImage: "xmark", action: {
                    showCreatorView = false
                })
                .rotationEffect(.degrees(rotationAngle))
                .animation(MotionPolicy.animation(MotionPolicy.Spring.toggle, value: rotationAngle), value: rotationAngle)

                Spacer()

                if cameraPosition == .front && centerStageAvailable {
                    roundControlButton(
                        systemImage: centerStageEnabled
                            ? "person.fill.viewfinder"
                            : "person.crop.rectangle",
                        action: {
                            centerStageEnabled.toggle()
                        }
                    )
                    .rotationEffect(.degrees(rotationAngle))
                    .animation(MotionPolicy.animation(MotionPolicy.Spring.toggle, value: rotationAngle), value: rotationAngle)
                    .accessibilityLabel(
                        NSLocalizedString(
                            centerStageEnabled
                                ? "creator.camera.centerStage.on"
                                : "creator.camera.centerStage.off",
                            comment: "Center Stage accessibility"
                        )
                    )
                }

                roundControlButton(systemImage: flashIcon, action: {
                    toggleFlash()
                })
                .rotationEffect(.degrees(rotationAngle))
                .animation(MotionPolicy.animation(MotionPolicy.Spring.toggle, value: rotationAngle), value: rotationAngle)
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)

            Spacer()
        }
    }

    private var recordingStatusView: some View {
        ZStack {
            if isRecording {
                HStack(spacing: 8) {
                    Circle()
                        .fill(Color.red)
                        .frame(width: 10, height: 10)
                        .scaleEffect(1.0)
                        .animation(.easeInOut(duration: 0.5).repeatForever(), value: isRecording)

                    Text(formatTime(recordingDuration))
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(.white)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(Color.black.opacity(0.5))
                .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            }
        }
        .frame(height: 36)
    }

    private var bottomSideControls: some View {
        HStack {
            if !openHingeIsSideBySide {
                galleryButton
                    .rotationEffect(.degrees(rotationAngle))
                    .animation(MotionPolicy.animation(MotionPolicy.Spring.toggle, value: rotationAngle), value: rotationAngle)
            }

            Spacer()

            switchCameraButton
                .rotationEffect(.degrees(rotationAngle))
                .animation(MotionPolicy.animation(MotionPolicy.Spring.toggle, value: rotationAngle), value: rotationAngle)
        }
        .padding(.horizontal, 18)
    }

    private var captureButtonOverlay: some View {
        CaptureButton(
            isRecording: $isRecording,
            onTap: {
                takePhoto()
            },
            onLongPressStart: { startRecording() },
            onLongPressEnd: { stopRecording() }
        )
    }

    private var textModeButtonOverlay: some View {
        Button(action: openTextStoryMode) {
            Text("Aa")
                .font(.system(size: 20, weight: .semibold, design: .rounded))
                .foregroundStyle(topControlForegroundColor)
                .frame(width: 48, height: 48)
                .background {
                    Color.clear
                        .momentsChromeGlass(in: Circle(), interactive: true, style: .tinted)
                }
                .overlay(
                    Circle()
                        .stroke(topControlStrokeColor, lineWidth: 1)
                )
        }
    }

    private var galleryButton: some View {
        Button(action: {
            showingGallery = true
        }) {
            if let lastImage = lastGalleryImage {
                Image(uiImage: lastImage)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: 48, height: 48)
                    .clipShape(Circle())
                    .overlay(
                        Circle()
                            .stroke(Color.white.opacity(0.18), lineWidth: 1)
                    )
            } else {
                ZStack {
                    Circle()
                        .fill(Color.white.opacity(0.14))
                    Image(systemName: "photo.stack")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(topControlForegroundColor)
                }
                .frame(width: 48, height: 48)
                .clipShape(Circle())
                .background {
                    Color.clear
                        .momentsChromeGlass(in: Circle(), interactive: true, style: .tinted)
                }
                .overlay(
                    Circle()
                        .stroke(Color.white.opacity(0.18), lineWidth: 1)
                )
            }
        }
    }

    private var switchCameraButton: some View {
        Button(action: {
            switchCamera()
        }) {
            Image(systemName: "arrow.triangle.2.circlepath.camera")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(topControlForegroundColor)
                .frame(width: 48, height: 48)
                .background {
                    Color.clear
                        .momentsChromeGlass(in: Circle(), interactive: true, style: .tinted)
                }
                .overlay(
                    Circle()
                        .stroke(topControlStrokeColor, lineWidth: 1)
                )
        }
    }

    private func roundControlButton(systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(topControlForegroundColor)
                .frame(width: 42, height: 42)
                .background {
                    Color.clear
                        .momentsChromeGlass(in: Circle(), interactive: true, style: .tinted)
                }
                .overlay(
                    Circle()
                        .stroke(topControlStrokeColor, lineWidth: 1)
                )
        }
    }

    private func toggleFlash() {
        switch flashMode {
        case .off: flashMode = .on
        case .on: flashMode = .auto
        case .auto: flashMode = .off
        @unknown default: flashMode = .off
        }
    }

    private func switchCamera() {
        MotionPolicy.withOptionalAnimation(MotionPolicy.Spring.toast) {
            cameraPosition = cameraPosition == .back ? .front : .back
            // Reset zoom when switching cameras
            zoomLevel = 1.0
            lastZoomLevel = 1.0
            if cameraPosition == .back {
                centerStageAvailable = false
            } else {
                // Default ON al entrar a frontal; la preview confirmará si el hardware lo soporta.
                centerStageEnabled = true
            }
        }
        if usingCameraKit {
            cameraKit.setCameraPosition(cameraPosition)
            cameraKit.setZoom(1.0)
        }
    }

    private func takePhoto() {
        if usingCameraKit {
            cameraKit.capturePhoto()
        } else {
            capturePhotoTrigger.toggle()
        }
    }

    private func startRecording() {
        audioActivationTask?.cancel()
        audioActivationTask = Task { @MainActor in
            guard await audioSession.activate(category: .playAndRecord, mode: .videoRecording),
                  !Task.isCancelled else { return }
            isRecording = true
            recordingDuration = 0
            startRecordingTimer()
            if usingCameraKit { cameraKit.startRecording() }
        }
    }

    private func stopRecording() {
        audioActivationTask?.cancel()
        if isRecording {
            isRecording = false
            recordingTimer?.invalidate()
            recordingTimer = nil
            if usingCameraKit { cameraKit.stopRecording() }
        }
        audioSession.deactivate()
    }

    private func startRecordingTimer() {
        recordingTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { _ in
            recordingDuration += 0.1
            // Tope real del auto-split (5 partes × 60s); pasar de 60s ya no corta,
            // el vídeo se publica dividido en partes automáticamente.
            if recordingDuration >= StoryVideoProcessingService.maxAutoSplitDuration {
                stopRecording()
            }
        }
    }

    private func formatTime(_ time: TimeInterval) -> String {
        let minutes = Int(time) / 60
        let seconds = Int(time) % 60
        return String(format: "%d:%02d", minutes, seconds)
    }

    private func handleCapturedImage(_ image: UIImage) {
        startsInTextMode = false
        let detectedRatio = CreatorMedia.AspectRatio.fromRatio(image.size.width / image.size.height)
        let processedMedia = CreatorMedia(
            id: UUID().uuidString,
            image: image,
            videoURL: nil,
            type: .image,
            aspectRatio: detectedRatio,
            recommendedAspectRatio: detectedRatio
        )
        selectedMediaItems = [processedMedia]
        currentFlow = .storyEditing
    }

    private func handleCapturedVideo(_ videoURL: URL) {
        // Generate thumbnail from video
        let asset = AVURLAsset(url: videoURL)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true

        Task {
            do {
                let (cgImage, _) = try await generator.image(at: .zero)
                let thumbnail = UIImage(cgImage: cgImage)
                let videoDuration = (try? await StoryVideoProcessingService.shared.duration(for: videoURL)) ?? 0

                let detectedRatio = CreatorMedia.AspectRatio.fromRatio(thumbnail.size.width / thumbnail.size.height)
                let needsAutoSplit = videoDuration > StoryVideoProcessingService.maxStorySegmentDuration

                await MainActor.run {
                    startsInTextMode = false
                    let processedMedia = CreatorMedia(
                        id: UUID().uuidString,
                        image: thumbnail,
                        videoURL: videoURL,
                        type: .video,
                        aspectRatio: detectedRatio,
                        recommendedAspectRatio: detectedRatio,
                        storyVideoMode: needsAutoSplit ? .autoSplit : .normal,
                        videoDuration: videoDuration > 0 ? videoDuration : nil
                    )
                    selectedMediaItems = [processedMedia]
                    currentFlow = .storyEditing
                }
            } catch {
            }
        }
    }

    private func openTextStoryMode() {
        startsInTextMode = true
        selectedMediaItems = []
        currentFlow = .storyEditing
    }

    private func loadLastGalleryImage() {
        // ✅ Cargar la última imagen de la galería en background
        Task {
            let fetchOptions = PHFetchOptions()
            fetchOptions.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
            fetchOptions.fetchLimit = 1

            let fetchResult = PHAsset.fetchAssets(with: .image, options: fetchOptions)

            if let lastAsset = fetchResult.firstObject {
                let manager = PHImageManager.default()
                let options = PHImageRequestOptions()
                options.deliveryMode = .fastFormat
                options.isSynchronous = false

                manager.requestImage(
                    for: lastAsset,
                    targetSize: CGSize(width: 120, height: 120),
                    contentMode: .aspectFill,
                    options: options
                ) { image, _ in
                    DispatchQueue.main.async {
                        self.lastGalleryImage = image
                    }
                }
            }
        }
    }
}

private enum StoryCameraHingePose {
    case unknown
    case closed
    case partiallyOpen
    case fullyOpen
}

/// `.unknown` (sin bisagra) es iPhone y no cambia el chrome.
private struct StoryCameraHingeObserver: ViewModifier {
    @Binding var pose: StoryCameraHingePose

    func body(content: Content) -> some View {
        if #available(iOS 27.1, *) {
            content.onHingeChange { _, context in
                switch context.hinge?.status {
                case .partiallyOpen:
                    pose = .partiallyOpen
                case .fullyOpen:
                    pose = .fullyOpen
                case .closed:
                    pose = .closed
                default:
                    pose = .unknown
                }
            }
        } else {
            content
        }
    }
}
