import AVFoundation
import FirebaseAuth
import ImageIO
import SwiftUI
import UIKit

/// Recoge lo que llega desde «Compartir en Moments» (extensión de compartir) y lo
/// convierte en medios listos para el creador o para enviar por mensaje.
@MainActor
final class SharedInboxCoordinator: ObservableObject {
    static let shared = SharedInboxCoordinator()

    struct SharedFile: Identifiable {
        let id = UUID()
        let url: URL
        let kind: SharedInboxManifest.Item.Kind
        let thumbnail: UIImage
    }

    struct Request: Identifiable {
        let id: String
        let target: SharedInboxManifest.Target
        let media: [CreatorMedia]
        let files: [SharedFile]
    }

    @Published var request: Request?
    @Published private(set) var isPreparing = false
    @Published var failureMessage: String?

    private var handledIds: Set<String> = []

    private init() {}

    /// `glowsy://share?id=…&target=…`. Devuelve true si el enlace era nuestro.
    @discardableResult
    func handle(url: URL) -> Bool {
        guard url.host == SharedInbox.urlHost else { return false }
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        guard let id = items.first(where: { $0.name == "id" })?.value, !id.isEmpty else { return true }
        let target = items.first(where: { $0.name == "target" })?.value.flatMap(SharedInboxManifest.Target.init(rawValue:))
        SharedInbox.clearPending(id: id)
        open(id: id, target: target)
        return true
    }

    /// Por si el enlace no llegó a abrir la app: lo pendiente se abre al volver a ella.
    func checkPending() {
        guard let id = SharedInbox.takePendingId() else {
            SharedInbox.purge()
            return
        }
        open(id: id, target: nil)
    }

    func finish() {
        if let request {
            let folder = Self.workingFolder(for: request.id)
            // El creador puede seguir subiendo en segundo plano: se limpia más tarde.
            DispatchQueue.main.asyncAfter(deadline: .now() + 600) {
                try? FileManager.default.removeItem(at: folder)
            }
        }
        request = nil
    }

    private func open(id: String, target: SharedInboxManifest.Target?) {
        guard !handledIds.contains(id), Auth.auth().currentUser != nil else { return }
        guard let manifest = SharedInbox.readManifest(id: id),
              let resolvedTarget = target ?? manifest.target,
              let source = SharedInbox.folderURL(for: id) else {
            SharedInbox.remove(id: id)
            return
        }
        handledIds.insert(id)
        isPreparing = true

        Task {
            let request = await Self.prepare(manifest: manifest, target: resolvedTarget, source: source)
            SharedInbox.remove(id: id)
            SharedInbox.purge()
            isPreparing = false
            guard let request, !(request.media.isEmpty && request.files.isEmpty) else {
                failureMessage = NSLocalizedString("sharedInbox.error", comment: "")
                return
            }
            // Si había otro creador abierto, se cierra antes de presentar el nuevo.
            NotificationCenter.default.post(name: .sharedInboxWillPresent, object: nil)
            try? await Task.sleep(nanoseconds: 350_000_000)
            self.request = request
        }
    }

    // MARK: - Preparación

    private static func workingFolder(for id: String) -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("SharedInbox", isDirectory: true)
            .appendingPathComponent(id, isDirectory: true)
    }

    private static func prepare(
        manifest: SharedInboxManifest,
        target: SharedInboxManifest.Target,
        source: URL
    ) async -> Request? {
        // Copia al sandbox de la app: el contenedor compartido se vacía enseguida.
        let folder = workingFolder(for: manifest.id)
        let fileManager = FileManager.default
        try? fileManager.removeItem(at: folder)
        do {
            try fileManager.createDirectory(at: folder.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fileManager.copyItem(at: source, to: folder)
        } catch {
            return nil
        }

        var files: [SharedFile] = []
        for item in manifest.items.prefix(SharedInbox.maxItems) {
            let url = folder.appendingPathComponent(item.file)
            guard fileManager.fileExists(atPath: url.path) else { continue }
            let thumbnail: UIImage?
            switch item.kind {
            case .image: thumbnail = downsampledImage(at: url, maxPixel: 2160)
            case .video: thumbnail = await videoFrame(at: url)
            }
            guard let thumbnail else { continue }
            files.append(SharedFile(url: url, kind: item.kind, thumbnail: thumbnail))
        }

        var media: [CreatorMedia] = []
        switch target {
        case .moment:
            media = await momentMedia(from: files)
        case .story:
            if let first = files.first {
                media = [await storyMedia(from: first)]
            }
        case .message:
            break
        }
        return Request(id: manifest.id, target: target, media: media, files: files)
    }

    private static func momentMedia(from files: [SharedFile]) async -> [CreatorMedia] {
        var result: [CreatorMedia] = []
        // Todas las fotos de un carrusel comparten el formato de la primera.
        var lockAspect: CGFloat?
        for file in files {
            let image = file.thumbnail.momentsOrientedUp()
            let originalAspect = image.size.width / max(image.size.height, 1)
            let cardAspect = lockAspect ?? MomentFeedCrop.feedCardAspect(from: originalAspect)
            if lockAspect == nil { lockAspect = cardAspect }
            let cropRect = MomentFeedCrop.cropRect(
                CGRect(origin: .zero, size: image.size),
                toAspect: cardAspect,
                in: image.size
            )
            let framed = image.cropped(to: cropRect)
            let cardRatio = CreatorMedia.AspectRatio.fromFeedPostRatio(cardAspect)
            let isVideo = file.kind == .video
            var media = CreatorMedia(
                id: UUID().uuidString,
                image: framed,
                videoURL: isVideo ? file.url : nil,
                type: isVideo ? .video : .image,
                aspectRatio: cardRatio,
                recommendedAspectRatio: cardRatio,
                hasEdits: true,
                videoDuration: isVideo ? await duration(of: file.url) : nil,
                videoFileSize: isVideo ? fileSize(of: file.url) : nil,
                isAIGenerated: await AIContentProvenance.detect(fileURL: file.url)
            )
            media.immersiveImage = image
            media.immersiveAspectRatio = .custom(originalAspect)
            media.feedCrop = MomentFeedCrop.normalizedFeedCrop(
                cropRect,
                in: image.size,
                cardAspect: framed.size.width / max(framed.size.height, 1)
            )
            result.append(media)
        }
        return result
    }

    private static func storyMedia(from file: SharedFile) async -> CreatorMedia {
        let isVideo = file.kind == .video
        return CreatorMedia(
            id: UUID().uuidString,
            image: file.thumbnail,
            videoURL: isVideo ? file.url : nil,
            type: isVideo ? .video : .image,
            aspectRatio: .nineBySixteen,
            recommendedAspectRatio: .nineBySixteen,
            videoDuration: isVideo ? await duration(of: file.url) : nil,
            isAIGenerated: await AIContentProvenance.detect(fileURL: file.url)
        )
    }

    /// Foto ya orientada y reducida (las de cámara pueden pasar de 8000 px).
    private static func downsampledImage(at url: URL, maxPixel: CGFloat) -> UIImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: image)
    }

    private static func videoFrame(at url: URL) async -> UIImage? {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 1920, height: 1920)
        guard let frame = try? await generator.image(at: CMTime(seconds: 0.1, preferredTimescale: 600)).image else {
            return nil
        }
        return UIImage(cgImage: frame)
    }

    private static func duration(of url: URL) async -> Double? {
        guard let time = try? await AVURLAsset(url: url).load(.duration) else { return nil }
        let seconds = CMTimeGetSeconds(time)
        return seconds.isFinite ? seconds : nil
    }

    private static func fileSize(of url: URL) -> Int64? {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value
    }
}

extension NSNotification.Name {
    static let sharedInboxWillPresent = NSNotification.Name("sharedInboxWillPresent")
}

// MARK: - Destino

struct SharedInboxDestinationView: View {
    let request: SharedInboxCoordinator.Request
    let onClose: () -> Void

    @State private var isCreatingStory: Bool

    init(request: SharedInboxCoordinator.Request, onClose: @escaping () -> Void) {
        self.request = request
        self.onClose = onClose
        _isCreatingStory = State(initialValue: request.target == .story)
    }

    private var showCreator: Binding<Bool> {
        Binding(get: { true }, set: { isOpen in if !isOpen { onClose() } })
    }

    var body: some View {
        switch request.target {
        case .moment:
            CreatorView(
                isCreatingStory: $isCreatingStory,
                showCreatorView: showCreator,
                initialMedia: request.media,
                initialMediaIsMoment: true
            )
        case .story:
            SharedInboxStoryDestination(media: request.media, isCreatingStory: $isCreatingStory, onClose: onClose)
        case .message:
            SharedInboxMessageComposer(files: request.files, onClose: onClose)
        }
    }
}

/// Historia: si el vídeo pasa de 60 s, primero se elige trocearlo en partes o recortarlo,
/// igual que al elegirlo desde la galería de historias.
private struct SharedInboxStoryDestination: View {
    let media: [CreatorMedia]
    @Binding var isCreatingStory: Bool
    let onClose: () -> Void

    @State private var readyMedia: [CreatorMedia]?
    @State private var showingTrimEditor = false

    init(media: [CreatorMedia], isCreatingStory: Binding<Bool>, onClose: @escaping () -> Void) {
        self.media = media
        self._isCreatingStory = isCreatingStory
        self.onClose = onClose
        let needsDecision = Self.longVideo(in: media) != nil
        _readyMedia = State(initialValue: needsDecision ? nil : media)
    }

    private static func longVideo(in media: [CreatorMedia]) -> (CreatorMedia, Double)? {
        guard let first = media.first, first.type == .video, first.videoURL != nil,
              let duration = first.videoDuration,
              duration > StoryVideoProcessingService.maxStorySegmentDuration else { return nil }
        return (first, duration)
    }

    var body: some View {
        if let readyMedia {
            CreatorView(
                isCreatingStory: $isCreatingStory,
                showCreatorView: Binding(get: { true }, set: { isOpen in if !isOpen { onClose() } }),
                initialMedia: readyMedia,
                openInStoryMode: true
            )
        } else if let long = Self.longVideo(in: media) {
            let video = long.0
            let duration = long.1
            ZStack {
                Color.black.ignoresSafeArea()
                Image(uiImage: video.image)
                    .resizable()
                    .scaledToFill()
                    .ignoresSafeArea()
                    .blur(radius: 30)
                    .opacity(0.6)

                StoryLongVideoDecisionOverlay(
                    duration: duration,
                    partCount: Int(ceil(duration / StoryVideoProcessingService.maxStorySegmentDuration)),
                    canAutoSplit: duration <= StoryVideoProcessingService.maxAutoSplitDuration,
                    thumbnail: video.image,
                    onConfirmSplit: {
                        readyMedia = [video.with(storyVideoMode: .autoSplit, videoDuration: duration)]
                    },
                    onEdit: { showingTrimEditor = true },
                    onCancel: onClose
                )
            }
            .fullScreenCover(isPresented: $showingTrimEditor) {
                if let videoURL = video.videoURL {
                    StoryVideoTrimEditorView(
                        videoURL: videoURL,
                        duration: duration,
                        onCancel: { showingTrimEditor = false },
                        onComplete: { trimmed in
                            var trimmed = trimmed
                            trimmed.isAIGenerated = video.isAIGenerated
                            showingTrimEditor = false
                            readyMedia = [trimmed]
                        }
                    )
                }
            }
        }
    }
}

// MARK: - Enviar por mensaje

struct SharedInboxMessageComposer: View {
    let files: [SharedInboxCoordinator.SharedFile]
    let onClose: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(files) { file in
                        ZStack(alignment: .bottomLeading) {
                            Image(uiImage: file.thumbnail)
                                .resizable()
                                .scaledToFill()
                                .frame(width: 64, height: 84)
                                .clipped()
                            if file.kind == .video {
                                Image(systemName: "play.fill")
                                    .font(.system(size: 10, weight: .bold))
                                    .foregroundStyle(.white)
                                    .padding(5)
                                    .background(Circle().fill(Color.black.opacity(0.55)))
                                    .padding(5)
                            }
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                }
                .padding(.horizontal, 20)
            }
            .padding(.top, 20)
            .padding(.bottom, 4)

            ShareRecipientsPickerSheet(
                titleKey: "share.sendTo",
                showsBackButton: false,
                flexibleListHeight: true,
                onDismiss: onClose,
                onSend: { selectedUsers, conversations in
                    let recipients = selectedUsers.sorted()
                    guard !recipients.isEmpty else { return }
                    let singleName = recipients.count == 1
                        ? conversations.first(where: { $0.otherParticipantId == recipients[0] })?.otherParticipantUsername
                        : nil
                    // Se cierra al momento; el progreso y el resultado van en el aviso superior.
                    Self.send(files: files, to: recipients, singleName: singleName)
                    onClose()
                }
            )
        }
        .background(ProfileMomentZoomNavigation.canvasBackground(for: colorScheme).ignoresSafeArea())
    }

    @MainActor
    private static func send(files: [SharedInboxCoordinator.SharedFile], to recipientIds: [String], singleName: String?) {
        guard let senderId = Auth.auth().currentUser?.uid else { return }
        let toasts = InAppNotificationService.shared
        toasts.showActionToast(InAppActionToast(
            systemImage: "paperplane",
            prefix: NSLocalizedString("sharedInbox.message.sending", comment: ""),
            holds: true,
            showsProgress: true
        ))

        Task { @MainActor in
            let payloads = loadPayloads(files)
            let coordinator = MessageRequestService()
            var failed = 0
            var requestOnly = 0
            for userId in recipientIds {
                do {
                    let route = try await coordinator.resolveRoute(to: userId, interaction: .general)
                    let conversationId: String
                    switch route {
                    case .conversation(let id):
                        conversationId = id
                    case .conversationDraft(let threadId):
                        conversationId = try await coordinator.activateConversationDraft(to: userId, threadId: threadId)
                    case .incomingRequest(let threadId, _):
                        conversationId = try await coordinator.acceptIncomingThread(threadId: threadId).conversationId
                    case .outgoingRequest:
                        // Las solicitudes solo admiten texto: sin chat abierto no se mandan fotos.
                        requestOnly += 1
                        continue
                    }
                    let batchId = payloads.count > 1 ? UUID().uuidString : nil
                    for payload in payloads {
                        try await sendMedia(payload, conversationId: conversationId, senderId: senderId, batchId: batchId)
                    }
                } catch {
                    failed += 1
                }
            }

            let sent = recipientIds.count - failed - requestOnly
            if failed == 0, requestOnly == 0 {
                HapticManager.shared.success()
                if let singleName, !singleName.isEmpty {
                    // «Enviado a %@»: el nombre va en negrita y en el orden de cada idioma.
                    let parts = NSLocalizedString("sharedInbox.message.sentTo", comment: "")
                        .components(separatedBy: "%@")
                    toasts.showActionToast(InAppActionToast(
                        systemImage: "checkmark",
                        prefix: parts.first ?? "",
                        emphasis: "@\(singleName)",
                        suffix: parts.count > 1 ? parts[1] : ""
                    ))
                } else {
                    toasts.showActionToast(InAppActionToast(
                        systemImage: "checkmark",
                        prefix: sent == 1
                            ? NSLocalizedString("share.send.success.title", comment: "")
                            : String(format: NSLocalizedString("sharedInbox.message.sentToCount", comment: ""), sent)
                    ))
                }
            } else {
                HapticManager.shared.error()
                let message = (requestOnly > 0 && failed == 0)
                    ? NSLocalizedString("sharedInbox.message.requestOnly", comment: "")
                    : String(
                        format: NSLocalizedString("messaging.forward.partialFailure", comment: ""),
                        failed + requestOnly,
                        recipientIds.count
                    )
                toasts.showActionToast(InAppActionToast(
                    systemImage: "exclamationmark.triangle.fill",
                    prefix: message,
                    duration: 4,
                    isError: true
                ))
            }
        }
    }

    private struct Payload {
        let type: MessageType
        let data: Data
    }

    private static func loadPayloads(_ files: [SharedInboxCoordinator.SharedFile]) -> [Payload] {
        files.compactMap { file in
            switch file.kind {
            case .image:
                return file.thumbnail.jpegData(compressionQuality: 0.8).map { Payload(type: .image, data: $0) }
            case .video:
                return (try? Data(contentsOf: file.url, options: .mappedIfSafe)).map { Payload(type: .video, data: $0) }
            }
        }
    }

    private static func sendMedia(_ payload: Payload, conversationId: String, senderId: String, batchId: String?) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            ChatService.shared.sendMediaMessage(
                conversationId: conversationId,
                senderId: senderId,
                type: payload.type,
                mediaData: payload.data,
                mediaBatchId: batchId
            ) { result in
                continuation.resume(with: result.map { _ in () })
            }
        }
    }
}
