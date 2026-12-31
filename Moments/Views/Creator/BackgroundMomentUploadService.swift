// BackgroundMomentUploadService.swift
import Foundation
import FirebaseAuth
import FirebaseFirestore
import SwiftUI
import ActivityKit
import AVFoundation
import UIKit
import FirebaseStorage

// MARK: - 📱 MODELO DE MOMENTO EN PROGRESO
@MainActor
class UploadingMoment: ObservableObject, Identifiable {
    let id = UUID()
    let tempId: String
    let userId: String
    let content: String
    var mediaItems: [ProcessedMedia]
    let taggedUsers: [String]?
    let mentionedUsers: [String]?
    let location: String?
    let locationCoordinate: Moment.LocationCoordinate?  // ✅ NUEVO: Coordenadas de ubicación
    let audienceSetting: CaptionAndDetailsView.AudienceSetting
    let customViewers: [String]?
    let customListId: String?
    let aspectRatio: String
    let createdAt: Date
    let disableComments: Bool
    let hideLikeCounts: Bool
    let allowSharing: Bool
    // Etiqueta IA: solo se escribe cuando aiGenerated es true
    let aiGenerated: Bool
    let aiLabelSource: String?
    let scheduledDate: Date?
    let hiddenLayers: [HiddenLayerDraft]
    /// Momento de texto: sin medios, solo se escribe el documento.
    let textMoment: TextMomentContent?
    /// ID de Firestore reservado antes de subir media (rutas Storage bajo users/{uid}/moments/{id}/).
    let plannedMomentId: String

    @Published var uploadProgress: Double = 0.0
    @Published var status: UploadStatus = .uploading
    @Published var errorMessage: String?
    @Published var momentId: String? // 🔥 Nuevo: Para almacenar el ID real de Firestore

    // 🔥 PARA MOSTRAR EN EL FEED
    @Published var thumbnailImage: UIImage?
    @Published var mediaCount: Int = 1
    @Published var currentMediaIndex: Int = 0
    @Published var currentMediaThumbnailImage: UIImage?

    init(
        userId: String,
        content: String,
        mediaItems: [ProcessedMedia],
        taggedUsers: [String]?,
        mentionedUsers: [String]? = nil,
        location: String?,
        locationCoordinate: Moment.LocationCoordinate? = nil,  // ✅ NUEVO: Coordenadas de ubicación
        audienceSetting: CaptionAndDetailsView.AudienceSetting,
        customViewers: [String]?,
        customListId: String?,
        aspectRatio: String,
        disableComments: Bool = false,
        hideLikeCounts: Bool = false,
        allowSharing: Bool = true,
        aiGenerated: Bool = false,
        aiLabelSource: String? = nil,
        scheduledDate: Date? = nil,
        hiddenLayers: [HiddenLayerDraft] = [],
        textMoment: TextMomentContent? = nil,
        tempId: String? = nil,
        plannedMomentId: String? = nil
    ) {
        self.tempId = tempId ?? "temp_\(UUID().uuidString)"
        self.plannedMomentId = plannedMomentId ?? UUID().uuidString
        self.userId = userId
        self.content = content
        self.mediaItems = mediaItems
        self.taggedUsers = taggedUsers
        self.mentionedUsers = mentionedUsers
        self.location = location
        self.locationCoordinate = locationCoordinate  // ✅ NUEVO: Asignar coordenadas
        self.audienceSetting = audienceSetting
        self.customViewers = customViewers
        self.customListId = customListId
        self.aspectRatio = aspectRatio
        self.createdAt = Date()

        // Configurar thumbnail y conteo
        self.thumbnailImage = mediaItems.first?.image
        self.mediaCount = mediaItems.count
        self.currentMediaThumbnailImage = mediaItems.first?.image
        self.disableComments = disableComments
        self.hideLikeCounts = hideLikeCounts
        self.allowSharing = allowSharing
        self.aiGenerated = aiGenerated
        self.aiLabelSource = aiGenerated ? aiLabelSource : nil
        self.scheduledDate = scheduledDate
        self.hiddenLayers = hiddenLayers
        self.textMoment = textMoment
    }
}

enum UploadStatus {
    case initializing // 🔄 Iniciando...
    case compressing
    case uploading
    case processing
    case completed
    case failed
    case moderated // 🚨 Nuevo: Oculto por moderación

    var displayText: String {
        switch self {
        case .initializing: return NSLocalizedString("creator.upload.initializing", comment: "Initializing upload status")
        case .compressing: return NSLocalizedString("creator.upload.compressing", comment: "Compressing video status")
        case .uploading: return NSLocalizedString("creator.upload.uploading", comment: "Uploading files status")
        case .processing: return NSLocalizedString("creator.upload.processing", comment: "Processing upload status")
        case .completed, .moderated: return NSLocalizedString("creator.upload.completed", comment: "Published status")
        case .failed: return NSLocalizedString("creator.upload.failed", comment: "Upload failed status")
        }
    }

    var shouldShowInFeed: Bool {
        switch self {
        case .initializing, .compressing, .uploading, .processing: return true
        case .completed, .moderated: return false // Se reemplaza por el momento real
        case .failed: return true // Para permitir reintentos
        }
    }
}

enum MomentVideoUploadPreparationError: LocalizedError {
    case compressedVideoTooLarge(size: Int64)

    var errorDescription: String? {
        switch self {
        case .compressedVideoTooLarge(let size):
            return String(
                format: NSLocalizedString("momentVideo.fileTooLargeAfterCompression.message", comment: "Moment video remains too large after local compression"),
                ByteCountFormatter.string(fromByteCount: size, countStyle: .file),
                ByteCountFormatter.string(fromByteCount: CreatorMedia.maxMomentVideoUploadSizeBytes, countStyle: .file)
            )
        }
    }
}

// MARK: - 📦 PERSISTENCE PAYLOADS
struct MomentUploadPayload: Codable {
    let plannedMomentId: String?
    let content: String
    let mediaPaths: [CachedMediaItem]
    let hiddenLayers: [CachedHiddenLayerDraft]?
    let taggedUsers: [String]?
    let mentionedUsers: [String]?
    let location: String?
    let locationCoordinate: Moment.LocationCoordinate?
    let audienceSetting: String
    let customViewers: [String]?
    let customListId: String?
    let aspectRatio: String
    let disableComments: Bool
    let hideLikeCounts: Bool
    let allowSharing: Bool
    // Opcionales para poder leer payloads antiguos
    let aiGenerated: Bool?
    let aiLabelSource: String?
    let scheduledDate: Date?
    var textMoment: TextMomentContent?
    /// Cuenta que lo creó: no se retoma desde otra sesión.
    var userId: String?
}

struct CachedMediaItem: Codable {
    let type: String
    let localFileName: String
    let thumbnailFileName: String?
    let aspectRatio: String?
    let feedCrop: MediaItemFeedCrop?
    let videoDuration: Double?
    let videoFileSize: Int64?
    let videoResolution: String?
    let tagsData: Data?
}

struct CachedHiddenLayerDraft: Codable {
    let id: String
    let type: String
    let anchorX: Double
    let anchorY: Double
    let width: Double
    let height: Double
    let shape: String
    let zIndex: Int
    let text: String
    let caption: String
    let imageOffsetX: Double
    let imageOffsetY: Double
    let imageScale: Double
    let imageFrameStyle: String
    let localImageFileName: String?
    let localAudioFileName: String?
    let duration: Double?
    let textStyle: String
    let presentationStyle: String
    let unlockMode: String
    let unlockAt: Date?
    let authorTimezoneIdentifier: String?
}

// MARK: - 🔥 SERVICIO PRINCIPAL
@MainActor
class BackgroundMomentUploadService: ObservableObject {
    static let shared = BackgroundMomentUploadService()

    @Published var uploadingMoments: [UploadingMoment] = []
    @Published var isProcessing = false
    weak var feedViewModel: FeedViewModel?

    // ✅ NUEVO: Live Activity para Dynamic Island
    private var liveActivity: Activity<MomentUploadActivityAttributes>?

    /// Tareas Swift de `processUpload` por `tempId` (cancelación cooperativa).
    private var runningUploadTasks: [String: Task<Void, Never>] = [:]

    private init() {}

    // MARK: - 📤 FUNCIÓN PRINCIPAL: Iniciar upload en background
    func uploadMoment(
        content: String,
        mediaItems: [ProcessedMedia],
        taggedUsers: [String]?,
        mentionedUsers: [String]? = nil,
        location: String?,
        locationCoordinate: Moment.LocationCoordinate? = nil,  // ✅ NUEVO: Coordenadas de ubicación
        audienceSetting: CaptionAndDetailsView.AudienceSetting,
        customViewers: [String]?,
        customListId: String?,
        aspectRatio: String,
        disableComments: Bool = false,
        hideLikeCounts: Bool = false,
        allowSharing: Bool = true,
        aiGenerated: Bool = false,
        aiLabelSource: String? = nil,
        scheduledDate: Date? = nil,
        hiddenLayers: [HiddenLayerDraft] = [],
        textMoment: TextMomentContent? = nil,
        recoveryActionId: String? = nil,
        shouldPersistAction: Bool = true,
        plannedMomentId: String? = nil
    ) -> UploadingMoment? {

        guard let userId = Auth.auth().currentUser?.uid else { return nil }

        feedViewModel?.pauseListenersForUpload()

        // Crear momento temporal
        let uploadingMoment = UploadingMoment(
            userId: userId,
            content: content,
            mediaItems: mediaItems,
            taggedUsers: taggedUsers,
            mentionedUsers: mentionedUsers,
            location: location,
            locationCoordinate: locationCoordinate,  // ✅ NUEVO: Pasar coordenadas
            audienceSetting: audienceSetting,
            customViewers: customViewers,
            customListId: customListId,
            aspectRatio: aspectRatio,
            disableComments: disableComments,
            hideLikeCounts: hideLikeCounts,
            allowSharing: allowSharing,
            aiGenerated: aiGenerated,
            aiLabelSource: aiLabelSource,
            scheduledDate: scheduledDate,
            hiddenLayers: hiddenLayers,
            textMoment: textMoment,
            tempId: recoveryActionId,
            plannedMomentId: plannedMomentId
        )

        // Agregar al feed inmediatamente
        if mediaItems.contains(where: { $0.type == .video }) {
            uploadingMoment.status = .compressing
        }
        self.uploadingMoments.append(uploadingMoment)
        self.isProcessing = true

        // ✅ NUEVO: Iniciar Live Activity
        Task { @MainActor in
            await startLiveActivity(for: uploadingMoment)
        }

        // ✅ NUEVO: Solicitar tiempo de ejecución en background
        var backgroundTaskID: UIBackgroundTaskIdentifier = .invalid
        backgroundTaskID = UIApplication.shared.beginBackgroundTask(withName: "MomentUpload") {
            // End the task if time expires
            UIApplication.shared.endBackgroundTask(backgroundTaskID)
            backgroundTaskID = .invalid
        }

        // Procesar en background
        let uploadTask = Task {
            do {
                try await self.prepareVideosForMomentUpload(uploadingMoment)
            } catch {
                uploadingMoment.status = .failed
                uploadingMoment.errorMessage = error.localizedDescription
                self.runningUploadTasks.removeValue(forKey: uploadingMoment.tempId)
                if backgroundTaskID != .invalid {
                    UIApplication.shared.endBackgroundTask(backgroundTaskID)
                    backgroundTaskID = .invalid
                }
                return
            }

            // 1. Persistir acción en disco por si la app muere
            if shouldPersistAction {
                do {
                    try await self.persistAction(uploadingMoment)
                } catch {
                    uploadingMoment.status = .failed
                    uploadingMoment.errorMessage = NSLocalizedString(
                        "creator.upload.persistenceFailed",
                        comment: "Upload recovery data could not be saved"
                    )
                    self.deleteActionFiles(id: uploadingMoment.tempId)
                    self.runningUploadTasks.removeValue(forKey: uploadingMoment.tempId)
                    if backgroundTaskID != .invalid {
                        UIApplication.shared.endBackgroundTask(backgroundTaskID)
                        backgroundTaskID = .invalid
                    }
                    return
                }
            }

            // 2. Ejecutar upload
            await self.processUpload(uploadingMoment)

            // 3. Limpiar acción y archivos al terminar (éxito o error fatal)
            if uploadingMoment.status == .completed || uploadingMoment.status == .moderated {
                await MainActor.run {
                    LocalPersistenceService.shared.deleteAction(id: uploadingMoment.tempId)
                    self.deleteActionFiles(id: uploadingMoment.tempId)
                }
            }

            await MainActor.run {
                self.runningUploadTasks.removeValue(forKey: uploadingMoment.tempId)
            }

            // ✅ Terminar la tarea de background cuando finalice
            if backgroundTaskID != .invalid {
                UIApplication.shared.endBackgroundTask(backgroundTaskID)
                backgroundTaskID = .invalid
            }
        }
        runningUploadTasks[uploadingMoment.tempId] = uploadTask

        return uploadingMoment
    }

    // MARK: - 🔄 PROCESAMIENTO COMPLETO
    private func processUpload(_ uploadingMoment: UploadingMoment) async {
        if Task.isCancelled { return }

        do {
            await MainActor.run {
                if uploadingMoment.momentId == nil {
                    uploadingMoment.momentId = uploadingMoment.plannedMomentId
                }
            }

            // Los archivos ya esperan a la red al subir; un texto solo escribe en Firestore.
            if uploadingMoment.textMoment != nil {
                try await waitForConnection()
            }

            // PASO 1: Upload archivos (0% - 70%)
            let mediaUrls = try await uploadMediaFiles(uploadingMoment)

            // PASO 2: Crear momento en Firestore (70% - 90%)
            await updateProgress(uploadingMoment, progress: 0.8, status: .processing)
            let momentId = try await createMomentInFirestore(uploadingMoment, mediaUrls: mediaUrls)
            uploadingMoment.momentId = momentId

            // PASO 2.5: Capas ocultas opcionales. Si fallan, no bloquean el post principal.
            await updateProgress(uploadingMoment, progress: 0.88, status: .processing)
            let uploadedHiddenLayers = await uploadHiddenLayersIfNeeded(
                uploadingMoment: uploadingMoment,
                momentId: momentId
            )

            // ✅ NUEVO: Enviar notificaciones a usuarios etiquetados
            if let taggedUsers = uploadingMoment.taggedUsers, !taggedUsers.isEmpty {
                for taggedUserId in Set(taggedUsers) {
                    // Evitar notificarse a sí mismo
                    if taggedUserId != uploadingMoment.userId {
                        Task { @MainActor in
                            NotificationService.shared.sendPhotoTagNotification(
                                to: taggedUserId,
                                momentId: momentId,
                                momentAuthorId: uploadingMoment.userId,
                                momentAuthorUsername: UserDefaults.standard.string(forKey: "current_username"),
                                momentTitle: uploadingMoment.content.trimmingCharacters(in: .whitespacesAndNewlines)
                            )
                        }
                    }
                }
            }

            if let mentionedUsers = uploadingMoment.mentionedUsers, !mentionedUsers.isEmpty {
                let explicitTags = Set(uploadingMoment.taggedUsers ?? [])
                for mentionedUserId in Set(mentionedUsers) where mentionedUserId != uploadingMoment.userId && !explicitTags.contains(mentionedUserId) {
                    Task { @MainActor in
                        NotificationService.shared.sendMomentMentionNotification(
                            to: mentionedUserId,
                            momentId: momentId,
                            momentAuthorId: uploadingMoment.userId,
                            momentAuthorUsername: UserDefaults.standard.string(forKey: "current_username"),
                            commentText: uploadingMoment.content,
                            senderUsername: UserDefaults.standard.string(forKey: "current_username")
                        )
                    }
                }
            }

            // PASO 3: Moderación silenciosa en paralelo, sin esperar a delays cosméticos
            Task.detached(priority: .background) {
                async let contentModeration: Void = self.moderateContentSilently(
                    momentId: momentId,
                    uploadingMoment: uploadingMoment,
                    mediaUrls: mediaUrls
                )

                async let hiddenLayersModeration: Void = self.moderateHiddenLayersSilently(
                    momentId: momentId,
                    uploadingMoment: uploadingMoment,
                    layers: uploadedHiddenLayers
                )

                _ = await (contentModeration, hiddenLayersModeration)
            }

            // PASO 4: Completado (90% - 100%)
            await updateProgress(uploadingMoment, progress: 1.0, status: .completed)

            // ✅ NUEVO: Actualizar Live Activity a estado "completed" y esperar unos segundos antes de cerrar
            await updateLiveActivityAsync(progress: 1.0, status: "completed")
            // Esperar 3 segundos para mostrar el emoji antes de cerrar
            try? await Task.sleep(nanoseconds: 3_000_000_000) // 3 segundos
            await endLiveActivityAsync()

            // ✅ NUEVO: Reanudar listeners con delay para evitar conflictos
            try? await Task.sleep(nanoseconds: 1_000_000_000) // 1 segundo
            self.feedViewModel?.resumeListenersAfterUpload()

            // PASO 5: Remover del feed después de 2 segundos (reducido)
            try? await Task.sleep(nanoseconds: 2_000_000_000) // 2 segundos
            self.removeUploadingMoment(uploadingMoment)

            // 🔥 TRIGGER ECHO DETECTION
            EchoService.shared.checkForEchoOverlap(
                momentId: momentId,
                userId: uploadingMoment.userId
            )

        } catch {
            if error is CancellationError || Task.isCancelled { return }

            await updateProgress(uploadingMoment, progress: 0.0, status: .failed, error: error.localizedDescription)

            // ✅ NUEVO: Reanudar listeners incluso si falló
            try? await Task.sleep(nanoseconds: 500_000_000) // 0.5 segundos
            self.feedViewModel?.resumeListenersAfterUpload()
        }

        self.isProcessing = self.uploadingMoments.contains {
            $0.status == .compressing || $0.status == .uploading || $0.status == .processing
        }
    }

    /// Mismo margen que da Storage a una subida; después queda en la cola hasta que vuelva la conexión.
    private func waitForConnection() async throws {
        let deadline = Date().addingTimeInterval(600)
        while !NetworkMonitor.shared.isConnected {
            guard Date() < deadline else {
                throw NSError(domain: "MomentUpload", code: NSURLErrorNotConnectedToInternet, userInfo: [
                    NSLocalizedDescriptionKey: NSLocalizedString("auth.error.network", comment: "")
                ])
            }
            try await Task.sleep(nanoseconds: 1_000_000_000)
        }
    }

    // ✅ FUNCIÓN NUEVA: Configurar referencia al FeedViewModel
    func setFeedViewModel(_ feedViewModel: FeedViewModel) {
        self.feedViewModel = feedViewModel
    }

    // MARK: - 📁 UPLOAD DE ARCHIVOS
    private func uploadMediaFiles(_ uploadingMoment: UploadingMoment) async throws -> [MediaItem] {

        var uploadedItems: [MediaItem] = []
        let storageService = StorageService() // Asume que StorageService está definido
        let totalFiles = uploadingMoment.mediaItems.count

        for (index, media) in uploadingMoment.mediaItems.enumerated() {
            if Task.isCancelled { throw CancellationError() }

            await MainActor.run {
                uploadingMoment.currentMediaIndex = index
                uploadingMoment.currentMediaThumbnailImage = media.image
            }

            let baseProgress = Double(index) / Double(totalFiles) * 0.7
            let fileProgressSpan = 0.7 / Double(totalFiles)
            let videoPosterSource = media.immersiveImage ?? media.image
            let hasValidVideoThumbnail = media.type == .video &&
                videoPosterSource.storageUploadJPEGData(compressionQuality: 0.75, maxPixelDimension: 720) != nil
            let thumbnailProgressShare = hasValidVideoThumbnail ? 0.1 : 0.0
            let mediaProgressShare = 1.0 - thumbnailProgressShare
            await updateProgress(uploadingMoment, progress: baseProgress)

            let momentId = uploadingMoment.plannedMomentId
            let mediaId = StoragePathBuilder.storageSafeSegment(media.id)
            let uploadContext = FeedMediaUploadContext.moment(momentId: momentId, mediaId: mediaId)

            let finalMediaItem = UploadMediaItem(
                type: media.type == .image ? .image : .video,
                image: media.type == .image ? (media.immersiveImage ?? media.image) : nil,
                videoURL: media.type == .video ? media.videoURL : nil
            )

            var finalVideoFileSize = media.videoFileSize
            if media.type == .video, let videoURL = media.videoURL {
                finalVideoFileSize = try? fileSize(at: videoURL)
            }

            var thumbnailUrlString: String? = nil
            if hasValidVideoThumbnail {
                thumbnailUrlString = try await withCheckedThrowingContinuation { continuation in
                    storageService.uploadMomentThumbnail(
                        userId: uploadingMoment.userId,
                        momentId: momentId,
                        image: videoPosterSource,
                        mediaId: "\(mediaId)_thumb",
                        progress: { [weak uploadingMoment] progress in
                            guard let uploadingMoment else { return }
                            let totalProgress = baseProgress + (fileProgressSpan * thumbnailProgressShare * progress)
                            Task { @MainActor in
                                await self.updateProgress(uploadingMoment, progress: totalProgress, status: .uploading)
                            }
                        },
                        completion: { result in
                            continuation.resume(with: result)
                        }
                    )
                }
            }

            let urlString = try await withCheckedThrowingContinuation { continuation in
                storageService.uploadMedia(
                    userId: uploadingMoment.userId,
                    mediaItem: finalMediaItem,
                    context: uploadContext,
                    progress: { [weak uploadingMoment] progress in
                        guard let uploadingMoment else { return }
                        let mediaStart = baseProgress + (fileProgressSpan * thumbnailProgressShare)
                        let totalProgress = mediaStart + (fileProgressSpan * mediaProgressShare * progress)
                        Task { @MainActor in
                            await self.updateProgress(uploadingMoment, progress: totalProgress, status: .uploading)
                        }
                    },
                    completion: { result in
                        continuation.resume(with: result)
                    }
                )
            }

            if media.type == .video, let videoURL = media.videoURL {
                finalVideoFileSize = try? fileSize(at: videoURL)
            }

            let mediaItemType: MediaItem.MediaType = media.type == .image ? .image : .video
            let shouldProcessVideo = mediaItemType == .video &&
                (finalVideoFileSize ?? 0) > CreatorMedia.maxMomentVideoReadySizeBytes
            let publishedAspect: String = {
                if mediaItemType == .image {
                    let source = media.immersiveImage ?? media.image
                    let ratio = source.size.width / max(source.size.height, 1)
                    return CreatorMedia.AspectRatio.custom(ratio).displayName
                }
                return (media.immersiveAspectRatio ?? media.aspectRatio).displayName
            }()
            uploadedItems.append(MediaItem(
                id: mediaId,
                type: mediaItemType,
                url: urlString,
                aspectRatio: publishedAspect,
                feedCrop: media.feedCrop,
                thumbnailUrl: thumbnailUrlString, // ✅ Usar el URL del thumbnail recién subido
                videoDuration: media.videoDuration,
                videoFileSize: finalVideoFileSize,
                videoResolution: media.videoResolution,
                videoProcessingStatus: mediaItemType == .video ? (shouldProcessVideo ? .pending : .ready) : nil,
                originalVideoUrl: shouldProcessVideo ? urlString : nil,
                tags: media.tags // ✅ Etiquetas espaciales
            ))

            // Progreso por archivo completado
            let fileProgress = Double(index + 1) / Double(totalFiles) * 0.7
            await updateProgress(uploadingMoment, progress: fileProgress)
        }

        return uploadedItems
    }

    private func uploadHiddenLayersIfNeeded(
        uploadingMoment: UploadingMoment,
        momentId: String
    ) async -> [MomentHiddenLayer] {
        let readyDrafts = uploadingMoment.hiddenLayers
            .filter(\.isReadyToPublish)
            .prefix(3)

        guard !readyDrafts.isEmpty else { return [] }

        var uploadedLayers: [MomentHiddenLayer] = []
        let storageService = StorageService()

        for (index, draft) in readyDrafts.enumerated() {
            do {
                let layer = try await buildHiddenLayer(
                    from: draft,
                    index: index,
                    userId: uploadingMoment.userId,
                    momentId: momentId,
                    storageService: storageService
                )
                uploadedLayers.append(layer)
            } catch {
                continue
            }
        }

        guard !uploadedLayers.isEmpty else {
            await withCheckedContinuation { continuation in
                FirestoreService.shared.updateMomentHiddenLayerSummary(
                    userId: uploadingMoment.userId,
                    momentId: momentId,
                    count: 0
                ) { _ in
                    continuation.resume()
                }
            }
            return []
        }

        await withCheckedContinuation { continuation in
            FirestoreService.shared.saveHiddenLayers(
                userId: uploadingMoment.userId,
                momentId: momentId,
                layers: uploadedLayers
            ) { error in
                if error != nil {
                    FirestoreService.shared.updateMomentHiddenLayerSummary(
                        userId: uploadingMoment.userId,
                        momentId: momentId,
                        count: 0
                    ) { _ in
                        continuation.resume()
                    }
                } else {
                    continuation.resume()
                }
            }
        }

        return uploadedLayers
    }

    private func buildHiddenLayer(
        from draft: HiddenLayerDraft,
        index: Int,
        userId: String,
        momentId: String,
        storageService: StorageService
    ) async throws -> MomentHiddenLayer {
        var mediaURL: String?
        var thumbnailURL: String?
        var moderationState: MomentHiddenLayer.ModerationState = .visible

        switch draft.type {
        case .text:
            break
        case .image:
            guard let image = draft.localImage else { throw StorageError.invalidData }
            let resizedImage = resizeHiddenLayerImage(image)
            mediaURL = try await withCheckedThrowingContinuation { continuation in
                storageService.uploadHiddenLayerImage(
                    userId: userId,
                    momentId: momentId,
                    layerId: draft.id,
                    image: resizedImage
                ) { result in
                    continuation.resume(with: result)
                }
            }
            thumbnailURL = mediaURL
            moderationState = .pending
        case .audio:
            guard let audioURL = draft.localAudioURL else { throw StorageError.invalidData }
            mediaURL = try await withCheckedThrowingContinuation { continuation in
                storageService.uploadHiddenLayerAudio(
                    userId: userId,
                    momentId: momentId,
                    layerId: draft.id,
                    audioURL: audioURL
                ) { result in
                    continuation.resume(with: result)
                }
            }
            moderationState = .visible
        }

        return MomentHiddenLayer(
            id: draft.id,
            type: draft.type,
            anchorX: min(0.94, max(0.06, draft.anchorX)),
            anchorY: min(0.94, max(0.06, draft.anchorY)),
            width: min(0.55, max(0.12, draft.width)),
            height: min(0.42, max(0.10, draft.height)),
            shape: draft.shape,
            zIndex: index,
            text: draft.type == .text ? String(draft.text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(120)) : nil,
            mediaURL: mediaURL,
            thumbnailURL: thumbnailURL,
            duration: draft.duration,
            caption: draft.type == .image ? String(draft.caption.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40)) : nil,
            imageOffsetX: draft.type == .image ? draft.imageOffsetX : nil,
            imageOffsetY: draft.type == .image ? draft.imageOffsetY : nil,
            imageScale: draft.type == .image ? draft.imageScale : nil,
            imageFrameStyle: draft.type == .image ? draft.imageFrameStyle : nil,
            textStyle: draft.textStyle,
            presentationStyle: draft.presentationStyle,
            hintStyle: draft.hintStyle,
            unlockMode: draft.unlockMode,
            unlockAt: draft.unlockMode == .scheduled ? draft.unlockAt : nil,
            authorTimezoneIdentifier: draft.authorTimezoneIdentifier,
            moderationState: moderationState
        )
    }

    private func resizeHiddenLayerImage(_ image: UIImage, maxLongSide: CGFloat = 900) -> UIImage {
        let size = image.size
        guard size.width > 0, size.height > 0 else { return image }

        let longSide = max(size.width, size.height)
        guard longSide > maxLongSide else { return image }

        let scale = maxLongSide / longSide
        let targetSize = CGSize(width: size.width * scale, height: size.height * scale)
        return UIGraphicsImageRenderer(size: targetSize).image { _ in
            image.draw(in: CGRect(origin: .zero, size: targetSize))
        }
    }

    private func prepareVideoURLForMomentUpload(
        _ media: ProcessedMedia,
        uploadingMoment: UploadingMoment,
        baseProgress: Double
    ) async throws -> URL {
        guard let videoURL = media.videoURL else {
            throw StorageError.invalidData
        }

        await updateProgress(uploadingMoment, progress: baseProgress, status: .processing)
        let compressedURL = try await VideoCompressionService.shared.prepareVideoForUpload(
            inputURL: videoURL,
            preset: .moment
        )
        await updateProgress(uploadingMoment, progress: baseProgress, status: .uploading)
        return compressedURL
    }

    private func fileSize(at url: URL) throws -> Int64 {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        return attributes[.size] as? Int64 ?? 0
    }

    // MARK: - 🎥 COMPRESIÓN DE VIDEO
    private func compressVideo(inputURL: URL) async throws -> URL {
        let asset = AVURLAsset(url: inputURL)

        // 1. Crear URL de destino
        let tempDir = FileManager.default.temporaryDirectory
        let outputURL = tempDir.appendingPathComponent("compressed_\(UUID().uuidString).mp4")

        // 2. Configurar Export Session (Preset Medium Quality = 720p/1080p H.264 balanceado)
        guard let exportSession = AVAssetExportSession(asset: asset, presetName: AVAssetExportPreset1280x720) else {
            throw NSError(domain: "CompressionError", code: -1, userInfo: [NSLocalizedDescriptionKey: "No se pudo crear export session"])
        }

        exportSession.shouldOptimizeForNetworkUse = true

        // 3. Exportar con la nueva API de iOS 18+
        try await exportSession.export(to: outputURL, as: .mp4)
        return outputURL
    }

    // MARK: - 📝 CREAR MOMENTO EN FIRESTORE
    // 🔥 MODIFICADO: Ahora devuelve el momentId real de Firestore
    private func createMomentInFirestore(_ uploadingMoment: UploadingMoment, mediaUrls: [MediaItem]) async throws -> String {
        let firestoreService = FirestoreService() // Asume que FirestoreService está definido

        return try await withCheckedThrowingContinuation { continuation in
            if uploadingMoment.audienceSetting == .custom && uploadingMoment.customListId != nil {
                // Lista personalizada
                firestoreService.createMomentWithCustomList(
                    userId: uploadingMoment.userId,
                    content: uploadingMoment.content,
                    mediaItems: mediaUrls,
                    customListId: uploadingMoment.customListId!,
                    taggedUsers: uploadingMoment.taggedUsers,
                    mentionedUsers: uploadingMoment.mentionedUsers,
                    location: uploadingMoment.location,
                    locationCoordinate: uploadingMoment.locationCoordinate,
                    aspectRatio: uploadingMoment.aspectRatio,
                    disableComments: uploadingMoment.disableComments,
                    hideLikeCounts: uploadingMoment.hideLikeCounts,
                    allowSharing: uploadingMoment.allowSharing,
                    aiGenerated: uploadingMoment.aiGenerated,
                    aiLabelSource: uploadingMoment.aiLabelSource,
                    scheduledDate: uploadingMoment.scheduledDate,
                    momentId: uploadingMoment.plannedMomentId,
                    textMoment: uploadingMoment.textMoment
                ) { momentId, error in // 🔥 Captura el momentId
                    if let error = error {
                        continuation.resume(throwing: error)
                    } else if let momentId = momentId { // Asegúrate de que momentId no sea nulo
                        continuation.resume(returning: momentId)
                    } else {
                        continuation.resume(throwing: NSError(domain: "FirestoreError", code: 0, userInfo: [NSLocalizedDescriptionKey: "Moment ID not returned from createMomentWithCustomList"]))
                    }
                }
            } else {
                // Audiencia predefinida
                // La conversión a string ya la tienes en convertAudienceSettingToString

                firestoreService.createMomentWithVisibility(
                    userId: uploadingMoment.userId,
                    content: uploadingMoment.content,
                    mediaItems: mediaUrls,
                    taggedUsers: uploadingMoment.taggedUsers,
                    mentionedUsers: uploadingMoment.mentionedUsers,
                    location: uploadingMoment.location,
                    audienceSetting: uploadingMoment.audienceSetting,
                    locationCoordinate: uploadingMoment.locationCoordinate,
                    customViewers: uploadingMoment.customViewers,
                    aspectRatio: uploadingMoment.aspectRatio,
                    disableComments: uploadingMoment.disableComments,
                    hideLikeCounts: uploadingMoment.hideLikeCounts,
                    allowSharing: uploadingMoment.allowSharing,
                    aiGenerated: uploadingMoment.aiGenerated,
                    aiLabelSource: uploadingMoment.aiLabelSource,
                    scheduledDate: uploadingMoment.scheduledDate,
                    momentId: uploadingMoment.plannedMomentId,
                    textMoment: uploadingMoment.textMoment
                ) { momentId, error in // 🔥 Captura el momentId
                    if let error = error {
                        continuation.resume(throwing: error)
                    } else if let momentId = momentId { // Asegúrate de que momentId no sea nulo
                        continuation.resume(returning: momentId)
                    } else {
                        continuation.resume(throwing: NSError(domain: "FirestoreError", code: 0, userInfo: [NSLocalizedDescriptionKey: "Moment ID not returned from createMomentWithVisibility"]))
                    }
                }
            }
        }
    }

    // MARK: - 🛡️ MODERACIÓN SILENCIOSA
    // MARK: - 🛡️ MODERACIÓN SILENCIOSA
    private func moderateContentSilently(
        momentId: String,
        uploadingMoment: UploadingMoment,
        mediaUrls: [MediaItem]
    ) async {

        for mediaUrl in mediaUrls {
            await withCheckedContinuation { continuation in
                MediaModerationService.shared.moderateMedia(
                    mediaURL: mediaUrl.url,
                    mediaType: mediaUrl.type == .image ? .image : .video,
                    userId: uploadingMoment.userId,
                    contentId: momentId, // Usar momentId correctamente
                    contentType: .moment, // Especificar que es un momento
                    mediaItemId: mediaUrl.id
                ) { result in
                    switch result {
                    case .approved:
                        // Content approved - no action needed
                        break

                    case .deleted(_, _):
                        if let index = self.uploadingMoments.firstIndex(where: { $0.id == uploadingMoment.id }) {
                            self.uploadingMoments[index].status = .moderated
                        }

                    case .warning(_, _):
                        // Content has warning - no action needed
                        break

                    case .error(_):
                        // Technical error - no action needed
                        break
                    }

                    continuation.resume()
                }
            }
        }

    }

    private func moderateHiddenLayersSilently(
        momentId: String,
        uploadingMoment: UploadingMoment,
        layers: [MomentHiddenLayer]
    ) async {
        var hiddenLayerCount = 0

        for layer in layers {
            guard layer.type == .image, let mediaURL = layer.mediaURL else { continue }

            await withCheckedContinuation { continuation in
                MediaModerationService.shared.moderateMedia(
                    mediaURL: mediaURL,
                    mediaType: .image,
                    userId: uploadingMoment.userId,
                    contentId: momentId,
                    contentType: .moment,
                    mediaItemId: "hiddenLayer_\(layer.id)"
                ) { result in
                    switch result {
                    case .approved, .warning:
                        FirestoreService.shared.markHiddenLayerVisible(
                            userId: uploadingMoment.userId,
                            momentId: momentId,
                            layerId: layer.id
                        ) { _ in }
                    case .deleted(let reason, let category):
                        hiddenLayerCount += 1
                        FirestoreService.shared.hideHiddenLayer(
                            userId: uploadingMoment.userId,
                            momentId: momentId,
                            layerId: layer.id,
                            reason: reason,
                            category: category
                        ) { _ in }
                    case .error:
                        FirestoreService.shared.markHiddenLayerVisible(
                            userId: uploadingMoment.userId,
                            momentId: momentId,
                            layerId: layer.id
                        ) { _ in }
                    }
                    continuation.resume()
                }
            }
        }

        if hiddenLayerCount > 0 {
            createHiddenLayerModerationNotification(
                userId: uploadingMoment.userId,
                momentId: momentId,
                moderatedLayerCount: hiddenLayerCount
            )
        }
    }

    private func createHiddenLayerModerationNotification(
        userId: String,
        momentId: String,
        moderatedLayerCount: Int
    ) {
        let notificationId = "moderation_hidden_layer_\(momentId)_\(Int(Date().timeIntervalSince1970))"
        let notificationRef = Firestore.firestore()
            .collection("users")
            .document(userId)
            .collection("notifications")
            .document(notificationId)

        notificationRef.setData([
            "type": "mediaModeration",
            "senderId": "system_moderation",
            "senderUsername": "Moments",
            "momentId": momentId,
            "moderationType": "partial",
            "moderationScope": "postHiddenLayer",
            "moderatedMediaCount": moderatedLayerCount,
            "totalMediaCount": moderatedLayerCount,
            "timestamp": FieldValue.serverTimestamp(),
            "isPending": true
        ]) { _ in }
    }

    // MARK: - 🔄 HELPERS
    private func updateProgress(_ moment: UploadingMoment, progress: Double, status: UploadStatus? = nil, error: String? = nil) async {
        if let index = uploadingMoments.firstIndex(where: { $0.id == moment.id }) {
            uploadingMoments[index].uploadProgress = progress
            if let status = status {
                uploadingMoments[index].status = status
            }
            if let error = error {
                uploadingMoments[index].errorMessage = error
            }
        }

        // ✅ NUEVO: Actualizar Live Activity
        let statusString: String
        if let status = status {
            switch status {
            case .initializing:
                statusString = "uploading"
            case .compressing:
                statusString = "compressing"
            case .uploading:
                statusString = "uploading"
            case .processing:
                statusString = "processing"
            case .completed:
                statusString = "completed"
            case .failed:
                statusString = "failed"
            case .moderated:
                statusString = "processing" // Tratar moderated como processing para la Live Activity
            }
        } else {
            statusString = progress < 0.7 ? "uploading" : "processing"
        }
        updateLiveActivity(progress: progress, status: statusString)
    }

    @MainActor
    private func removeUploadingMoment(_ moment: UploadingMoment) {
        uploadingMoments.removeAll { $0.id == moment.id }
        isProcessing = uploadingMoments.contains {
            $0.status == .compressing || $0.status == .uploading || $0.status == .processing
        }
    }

    // MARK: - 🔄 REINTENTAR UPLOAD FALLIDO
    func retryUpload(_ moment: UploadingMoment) {
        guard moment.status == .failed else { return }

        moment.status = moment.mediaItems.contains(where: { $0.type == .video }) ? .compressing : .uploading
        moment.uploadProgress = 0.0
        moment.errorMessage = nil
        moment.currentMediaIndex = 0
        moment.currentMediaThumbnailImage = moment.mediaItems.first?.image
        self.isProcessing = true

        let retryTask = Task {
            do {
                try await self.prepareVideosForMomentUpload(moment)
                await self.processUpload(moment)
            } catch {
                moment.status = .failed
                moment.errorMessage = error.localizedDescription
            }
            // Igual que la subida original: si terminó, fuera de la cola de recuperación
            // (si no, la siguiente sincronización la volvía a publicar).
            if moment.status == .completed || moment.status == .moderated {
                LocalPersistenceService.shared.deleteAction(id: moment.tempId)
                self.deleteActionFiles(id: moment.tempId)
            }
            self.runningUploadTasks.removeValue(forKey: moment.tempId)
        }
        runningUploadTasks[moment.tempId] = retryTask
    }

    // MARK: - 🗑️ CANCELAR UPLOAD
    func cancelUpload(_ moment: UploadingMoment) {
        let storagePrefix = "users/\(moment.userId)/moments/\(moment.plannedMomentId)/"
        runningUploadTasks[moment.tempId]?.cancel()
        runningUploadTasks.removeValue(forKey: moment.tempId)
        MediaUploadService.shared.cancelUploads(withPathPrefix: storagePrefix)
        // Cancelado: que no lo retome la cola de recuperación al abrir o al reconectar.
        LocalPersistenceService.shared.deleteAction(id: moment.tempId)
        self.deleteActionFiles(id: moment.tempId)
        self.removeUploadingMoment(moment)
    }

    // MARK: - 🔄 HELPER: Convertir AudienceSetting a String
    private func convertAudienceSettingToString(_ setting: CaptionAndDetailsView.AudienceSetting) -> String {
        switch setting {
        case .everyone: return "everyone"
        case .mutuals: return "mutuals"
        case .bestFriends: return "bestFriends"
        case .custom: return "custom"
        case .onlyMe: return "onlyMe"
        }
    }

    // MARK: - ✅ LIVE ACTIVITY FUNCTIONS
    private func startLiveActivity(for uploadingMoment: UploadingMoment) async {
        // Determinar tipo de media
        let hasVideo = uploadingMoment.mediaItems.contains { $0.type == .video }
        let hasImage = uploadingMoment.mediaItems.contains { $0.type == .image }
        let mediaType: String
        if hasVideo && hasImage {
            mediaType = "mixed"
        } else if hasVideo {
            mediaType = "video"
        } else {
            mediaType = "image"
        }

        let previewImageFileName = uploadingMoment.thumbnailImage.flatMap {
            LiveActivityThumbnailStore.save($0, id: uploadingMoment.tempId)
        }

        let attributes = MomentUploadActivityAttributes(
            momentId: uploadingMoment.tempId,
            mediaType: mediaType,
            mediaCount: uploadingMoment.mediaItems.count,
            previewImageFileName: previewImageFileName
        )

        let initialContentState = MomentUploadActivityAttributes.ContentState(
            progress: 0.0,
            status: "uploading"
        )

        do {
            let content = ActivityContent(state: initialContentState, staleDate: nil)
            let activity = try Activity<MomentUploadActivityAttributes>.request(
                attributes: attributes,
                content: content,
                pushType: nil
            )
            await MainActor.run {
                liveActivity = activity
            }
        } catch {
            // Error al iniciar Live Activity - puede ser que el tipo no esté disponible en el widget extension
        }
    }

    private func updateLiveActivity(progress: Double, status: String) {
        guard let activity = liveActivity else {
            return
        }

        let updatedState = MomentUploadActivityAttributes.ContentState(
            progress: progress,
            status: status
        )

        Task {
            let content = ActivityContent(state: updatedState, staleDate: nil)
            await activity.update(content)
        }
    }

    private func updateLiveActivityAsync(progress: Double, status: String) async {
        guard let activity = liveActivity else {
            return
        }

        let updatedState = MomentUploadActivityAttributes.ContentState(
            progress: progress,
            status: status
        )

        let content = ActivityContent(state: updatedState, staleDate: nil)
        await activity.update(content)
    }

    private func endLiveActivity() {
        guard let activity = liveActivity else {
            return
        }

        Task {
            await activity.end(nil, dismissalPolicy: .after(Date().addingTimeInterval(3)))
            try? await Task.sleep(nanoseconds: 3_500_000_000)
            LiveActivityThumbnailStore.remove(id: activity.attributes.momentId)
        }

        liveActivity = nil
    }

    private func endLiveActivityAsync() async {
        guard let activity = liveActivity else {
            return
        }

        await activity.end(nil, dismissalPolicy: .after(Date().addingTimeInterval(3)))
        Task {
            try? await Task.sleep(nanoseconds: 3_500_000_000)
            LiveActivityThumbnailStore.remove(id: activity.attributes.momentId)
        }

        await MainActor.run {
            liveActivity = nil
        }
    }

    func cleanupStaleUploadActivities() async {
        for activity in Activity<MomentUploadActivityAttributes>.activities {
            if let current = liveActivity, current.id == activity.id {
                continue
            }

            await activity.end(nil, dismissalPolicy: .immediate)
        }
    }

    // MARK: - 💾 PERSISTENCE & RECOVERY

    private var pendingUploadsDir: URL {
        let paths = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)
        return paths[0].appendingPathComponent("pending_uploads")
    }

    private func prepareVideosForMomentUpload(_ uploadingMoment: UploadingMoment) async throws {
        let videoIndices = uploadingMoment.mediaItems.indices.filter {
            uploadingMoment.mediaItems[$0].type == .video
        }
        guard !videoIndices.isEmpty else { return }

        await updateProgress(uploadingMoment, progress: 0.04, status: .compressing)

        for (offset, index) in videoIndices.enumerated() {
            if Task.isCancelled { throw CancellationError() }
            guard let videoURL = uploadingMoment.mediaItems[index].videoURL else { continue }

            let compressed = try await VideoCompressionService.shared.prepareVideoForUpload(
                inputURL: videoURL,
                preset: .moment
            )
            let size = try? fileSize(at: compressed)
            uploadingMoment.mediaItems[index] = uploadingMoment.mediaItems[index].with(
                videoURL: compressed,
                videoFileSize: size
            )

            let progress = 0.04 + (0.12 * Double(offset + 1) / Double(videoIndices.count))
            await updateProgress(uploadingMoment, progress: progress, status: .compressing)
        }

        await updateProgress(uploadingMoment, progress: 0.16, status: .uploading)
    }

    /// Prepara una acción persistente antes de iniciar el upload
    func persistAction(_ uploadingMoment: UploadingMoment) async throws {
                // 1. Asegurar que existe el directorio
                if !FileManager.default.fileExists(atPath: self.pendingUploadsDir.path) {
                    try FileManager.default.createDirectory(at: self.pendingUploadsDir, withIntermediateDirectories: true)
                }

                // 2. Guardar archivos de media en disco
                var cachedMediaItems: [CachedMediaItem] = []
                for media in uploadingMoment.mediaItems {
                    let cachedItem = try await self.saveMediaToDisk(media, actionId: uploadingMoment.tempId)
                    cachedMediaItems.append(cachedItem)
                }

                var cachedHiddenLayers: [CachedHiddenLayerDraft] = []
                for layer in uploadingMoment.hiddenLayers {
                    let cachedLayer = try await self.saveHiddenLayerToDisk(layer, actionId: uploadingMoment.tempId)
                    cachedHiddenLayers.append(cachedLayer)
                }

                // 3. Crear payload
                let payload = MomentUploadPayload(
                    plannedMomentId: uploadingMoment.plannedMomentId,
                    content: uploadingMoment.content,
                    mediaPaths: cachedMediaItems,
                    hiddenLayers: cachedHiddenLayers,
                    taggedUsers: uploadingMoment.taggedUsers,
                    mentionedUsers: uploadingMoment.mentionedUsers,
                    location: uploadingMoment.location,
                    locationCoordinate: uploadingMoment.locationCoordinate,
                    audienceSetting: self.convertAudienceSettingToString(uploadingMoment.audienceSetting),
                    customViewers: uploadingMoment.customViewers,
                    customListId: uploadingMoment.customListId,
                    aspectRatio: uploadingMoment.aspectRatio,
                    disableComments: uploadingMoment.disableComments,
                    hideLikeCounts: uploadingMoment.hideLikeCounts,
                    allowSharing: uploadingMoment.allowSharing,
                    aiGenerated: uploadingMoment.aiGenerated,
                    aiLabelSource: uploadingMoment.aiLabelSource,
                    scheduledDate: uploadingMoment.scheduledDate,
                    textMoment: uploadingMoment.textMoment,
                    userId: uploadingMoment.userId
                )

                let encodedPayload = try JSONEncoder().encode(payload)

                // 4. Guardar en SwiftData
                let action = CachedAction(
                    id: uploadingMoment.tempId,
                    type: CachedAction.ActionType.momentUpload.rawValue,
                    payloadData: encodedPayload
                )

                try LocalPersistenceService.shared.saveActionOrThrow(action)
    }

    private func saveMediaToDisk(_ media: ProcessedMedia, actionId: String) async throws -> CachedMediaItem {
        let id = UUID().uuidString
        let fileName = "\(actionId)_\(id)_\(media.type == .image ? "img.jpg" : "vid.mp4")"
        let fileURL = pendingUploadsDir.appendingPathComponent(fileName)

        if media.type == .image {
            let image = media.immersiveImage ?? media.image
            if let data = image.jpegData(compressionQuality: 0.8) {
                try data.write(to: fileURL)
            }
        } else if media.type == .video, let videoURL = media.videoURL {
            try FileManager.default.copyItem(at: videoURL, to: fileURL)
        }

        // Guardar thumbnail si existe
        var thumbName: String? = nil
        if let thumbURL = media.thumbnailURL {
            thumbName = "\(actionId)_\(id)_thumb.jpg"
            let thumbDest = pendingUploadsDir.appendingPathComponent(thumbName!)
            try? FileManager.default.copyItem(at: thumbURL, to: thumbDest)
        } else if media.type == .video,
                  let thumbnailData = (media.immersiveImage ?? media.image)
                    .storageUploadJPEGData(compressionQuality: 0.75, maxPixelDimension: 720) {
            thumbName = "\(actionId)_\(id)_thumb.jpg"
            let thumbDest = pendingUploadsDir.appendingPathComponent(thumbName!)
            try? thumbnailData.write(to: thumbDest)
        }

        let tagsData = try? JSONEncoder().encode(media.tags)

        return CachedMediaItem(
            type: media.type == .image ? "image" : "video",
            localFileName: fileName,
            thumbnailFileName: thumbName,
            aspectRatio: media.type == .image
                ? CreatorMedia.AspectRatio.custom(
                    (media.immersiveImage ?? media.image).size.width
                        / max((media.immersiveImage ?? media.image).size.height, 1)
                ).displayName
                : (media.immersiveAspectRatio ?? media.aspectRatio).displayName,
            feedCrop: media.feedCrop,
            videoDuration: media.videoDuration,
            videoFileSize: media.videoFileSize,
            videoResolution: media.videoResolution,
            tagsData: tagsData
        )
    }

    private func saveHiddenLayerToDisk(_ layer: HiddenLayerDraft, actionId: String) async throws -> CachedHiddenLayerDraft {
        let filePrefix = "\(actionId)_hidden_\(layer.id)"
        var imageFileName: String?
        var audioFileName: String?

        if let image = layer.localImage,
           let data = image.jpegData(compressionQuality: 0.85) {
            imageFileName = "\(filePrefix)_img.jpg"
            let imageURL = pendingUploadsDir.appendingPathComponent(imageFileName!)
            try data.write(to: imageURL)
        }

        if let audioURL = layer.localAudioURL {
            audioFileName = "\(filePrefix)_audio.m4a"
            let destURL = pendingUploadsDir.appendingPathComponent(audioFileName!)
            if FileManager.default.fileExists(atPath: destURL.path) {
                try? FileManager.default.removeItem(at: destURL)
            }
            try FileManager.default.copyItem(at: audioURL, to: destURL)
        }

        return CachedHiddenLayerDraft(
            id: layer.id,
            type: layer.type.rawValue,
            anchorX: layer.anchorX,
            anchorY: layer.anchorY,
            width: layer.width,
            height: layer.height,
            shape: layer.shape.rawValue,
            zIndex: layer.zIndex,
            text: layer.text,
            caption: layer.caption,
            imageOffsetX: layer.imageOffsetX,
            imageOffsetY: layer.imageOffsetY,
            imageScale: layer.imageScale,
            imageFrameStyle: layer.imageFrameStyle.rawValue,
            localImageFileName: imageFileName,
            localAudioFileName: audioFileName,
            duration: layer.duration,
            textStyle: layer.textStyle.rawValue,
            presentationStyle: layer.presentationStyle.rawValue,
            unlockMode: layer.unlockMode.rawValue,
            unlockAt: layer.unlockAt,
            authorTimezoneIdentifier: layer.authorTimezoneIdentifier
        )
    }

    private func loadCachedImage(from url: URL?) -> UIImage? {
        guard let url,
              FileManager.default.fileExists(atPath: url.path),
              let image = UIImage(contentsOfFile: url.path),
              image.size.width > 0,
              image.size.height > 0 else {
            return nil
        }

        return image
    }

    /// Intenta retomar una subida desde una acción persistente
    func resumeUpload(from action: CachedAction) async {
        guard action.type == CachedAction.ActionType.momentUpload.rawValue else { return }

        do {
            let payload = try JSONDecoder().decode(MomentUploadPayload.self, from: action.payloadData)

            if let owner = payload.userId, owner != Auth.auth().currentUser?.uid {
                LocalPersistenceService.shared.updateActionStatus(id: action.id, status: .pending)
                return
            }

            // 1. Obtener el tipo de audiencia correcto (Decoding first for safer comparison)
            let audience: CaptionAndDetailsView.AudienceSetting = {
                switch payload.audienceSetting {
                case "everyone": return .everyone
                case "mutuals": return .mutuals
                case "bestFriends": return .bestFriends
                case "custom": return .custom
                case "customList": return .custom
                case "onlyMe": return .onlyMe
                default: return .everyone
                }
            }()

            // 2. ✅ DUPLICATE CHECK: Evitar re-subir si ya está en proceso
            let isAlreadyUploading = uploadingMoments.contains { moment in
                // La misma subida ya en pantalla (también si falló y espera "Reintentar"): no duplicar.
                if moment.tempId == action.id { return true }
                guard moment.status == .compressing || moment.status == .uploading || moment.status == .processing else {
                    return false
                }
                // Coincidir por contenido Y audiencia Y (opcionalmente) ubicación
                return moment.content == payload.content && moment.audienceSetting == audience
                    && moment.textMoment == payload.textMoment
            }

            if isAlreadyUploading {
                LocalPersistenceService.shared.updateActionStatus(id: action.id, status: .pending)
                // Un texto que se quedó sin conexión sale solo en cuanto vuelve.
                if let waiting = uploadingMoments.first(where: { $0.tempId == action.id }), waiting.textMoment != nil {
                    retryUpload(waiting)
                }
                return
            }

            // 3. Reconstruir ProcessedMedia
            var mediaItems: [ProcessedMedia] = []
            for item in payload.mediaPaths {
                let fileURL = pendingUploadsDir.appendingPathComponent(item.localFileName)
                guard FileManager.default.fileExists(atPath: fileURL.path) else { continue }

                let image: UIImage?
                if item.type == "image" {
                    guard let decodedImage = UIImage(contentsOfFile: fileURL.path),
                          decodedImage.size.width > 0,
                          decodedImage.size.height > 0 else {
                        continue
                    }
                    image = decodedImage
                } else {
                    image = nil
                }

                let thumbURL: URL? = item.thumbnailFileName != nil ? pendingUploadsDir.appendingPathComponent(item.thumbnailFileName!) : nil
                let tags: [PhotoTag]? = item.tagsData != nil ? try? JSONDecoder().decode([PhotoTag].self, from: item.tagsData!) : nil
                let thumbnailImage = loadCachedImage(from: thumbURL)

                // Determinar aspect ratio del item
                let itemAspectRatio: CreatorMedia.AspectRatio = {
                    if let cachedAspectRatio = item.aspectRatio {
                        if let exact = Double(cachedAspectRatio), exact.isFinite, exact > 0 {
                            return .custom(CGFloat(exact))
                        }
                        return CreatorMedia.AspectRatio.parsePersisted(cachedAspectRatio)
                    }
                    if let uiImage = image {
                        return CreatorMedia.AspectRatio.fromFeedPostRatio(uiImage.size.width / uiImage.size.height)
                    }
                    return .square
                }()

                var processed = ProcessedMedia(
                    type: item.type == "image" ? .image : .video,
                    image: image ?? thumbnailImage ?? UIImage(),
                    videoURL: item.type == "video" ? fileURL : nil,
                    aspectRatio: item.feedCrop.map {
                        CreatorMedia.AspectRatio.parsePersisted($0.cardAspect)
                    } ?? itemAspectRatio,
                    feedCrop: item.feedCrop
                )

                if item.type == "image", let source = image {
                    if let feedCrop = item.feedCrop {
                        processed.image = source.cropped(to: feedCrop.rect(in: source.size))
                        if !feedCrop.isFullBounds {
                            processed.immersiveImage = source
                            processed.immersiveAspectRatio = itemAspectRatio
                        }
                    } else {
                        // Compatibilidad con uploads pendientes dual-file anteriores.
                        processed.aspectRatio = CreatorMedia.AspectRatio.fromFeedPostRatio(
                            source.size.width / max(source.size.height, 1)
                        )
                    }
                    if item.feedCrop == nil, let thumb = thumbnailImage {
                        processed.immersiveImage = thumb
                        processed.immersiveAspectRatio = itemAspectRatio
                    }
                } else if item.type == "video", let poster = thumbnailImage {
                    processed.immersiveImage = poster
                    if let feedCrop = item.feedCrop {
                        processed.image = poster.cropped(to: feedCrop.rect(in: poster.size))
                    }
                }

                processed.thumbnailURL = item.type == "video" ? thumbURL : nil
                processed.videoDuration = item.videoDuration
                processed.videoFileSize = item.videoFileSize
                processed.videoResolution = item.videoResolution
                processed.tags = tags

                mediaItems.append(processed)
            }

            let hiddenLayers: [HiddenLayerDraft] = (payload.hiddenLayers ?? []).compactMap { item in
                let localImage: UIImage? = item.localImageFileName.flatMap {
                    let url = pendingUploadsDir.appendingPathComponent($0)
                    guard let image = UIImage(contentsOfFile: url.path),
                          image.size.width > 0,
                          image.size.height > 0 else {
                        return nil
                    }
                    return image
                }
                let localAudioURL: URL? = item.localAudioFileName.flatMap {
                    let url = pendingUploadsDir.appendingPathComponent($0)
                    return FileManager.default.fileExists(atPath: url.path) ? url : nil
                }

                guard let type = MomentHiddenLayer.LayerType(rawValue: item.type),
                      let shape = MomentHiddenLayer.LayerShape(rawValue: item.shape),
                      let imageFrameStyle = HiddenLayerImageFrameStyle(rawValue: item.imageFrameStyle),
                      let textStyle = HiddenLayerTextStyle(rawValue: item.textStyle),
                      let presentationStyle = HiddenLayerPresentationStyle(rawValue: item.presentationStyle),
                      let unlockMode = MomentHiddenLayer.UnlockMode(rawValue: item.unlockMode) else {
                    return nil
                }

                return HiddenLayerDraft(
                    id: item.id,
                    type: type,
                    anchorX: item.anchorX,
                    anchorY: item.anchorY,
                    width: item.width,
                    height: item.height,
                    shape: shape,
                    zIndex: item.zIndex,
                    text: item.text,
                    caption: item.caption,
                    imageOffsetX: item.imageOffsetX,
                    imageOffsetY: item.imageOffsetY,
                    imageScale: item.imageScale,
                    imageFrameStyle: imageFrameStyle,
                    localImage: localImage,
                    localAudioURL: localAudioURL,
                    duration: item.duration,
                    textStyle: textStyle,
                    presentationStyle: presentationStyle,
                    unlockMode: unlockMode,
                    unlockAt: item.unlockAt,
                    authorTimezoneIdentifier: item.authorTimezoneIdentifier
                )
            }

            guard !mediaItems.isEmpty || payload.textMoment != nil else {
                LocalPersistenceService.shared.updateActionStatus(
                    id: action.id,
                    status: .failed,
                    error: "Missing cached media for pending moment upload"
                )
                return
            }

            // Iniciar el upload
            _ = self.uploadMoment(
                content: payload.content,
                mediaItems: mediaItems,
                taggedUsers: payload.taggedUsers,
                mentionedUsers: payload.mentionedUsers,
                location: payload.location,
                locationCoordinate: payload.locationCoordinate,
                audienceSetting: audience,
                customViewers: payload.customViewers,
                customListId: payload.customListId,
                aspectRatio: payload.aspectRatio,
                disableComments: payload.disableComments,
                hideLikeCounts: payload.hideLikeCounts,
                allowSharing: payload.allowSharing,
                aiGenerated: payload.aiGenerated ?? false,
                aiLabelSource: payload.aiLabelSource,
                scheduledDate: payload.scheduledDate,
                hiddenLayers: hiddenLayers,
                textMoment: payload.textMoment,
                recoveryActionId: action.id,
                shouldPersistAction: false,
                plannedMomentId: payload.plannedMomentId
            )

        } catch {
            LocalPersistenceService.shared.updateActionStatus(
                id: action.id,
                status: .failed,
                error: error.localizedDescription
            )
        }
    }

    private func deleteActionFiles(id: String) {
        do {
            if FileManager.default.fileExists(atPath: pendingUploadsDir.path) {
                let files = try FileManager.default.contentsOfDirectory(at: pendingUploadsDir, includingPropertiesForKeys: nil)
                for file in files {
                    if file.lastPathComponent.contains(id) {
                        try? FileManager.default.removeItem(at: file)
                    }
                }
            }
        } catch {
            AppLog.error("Failed to clean pending Moment upload files: \(error.localizedDescription)")
        }
    }
}
