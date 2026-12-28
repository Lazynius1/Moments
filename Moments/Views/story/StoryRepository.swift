import Foundation
import FirebaseAuth
import FirebaseFirestore
import FirebaseStorage

struct StoryReplyData {
    let storyId: String
    let mediaUrl: String
    let mediaType: String
    let authorId: String
    let expirationTimestamp: TimeInterval
    let previewUrl: String

    var payload: [String: String] {
        [
            "storyId": storyId,
            "storyMediaUrl": mediaUrl,
            "storyMediaType": mediaType,
            "storyAuthorId": authorId,
            "storyExpiration": String(expirationTimestamp),
            "storyPreviewUrl": previewUrl
        ]
    }

    static func from(story: Story) -> StoryReplyData? {
        guard let storyId = story.id else { return nil }

        let previewUrl: String = {
            if let url = story.backgroundFrameURL?.trimmingCharacters(in: .whitespacesAndNewlines), !url.isEmpty {
                return url
            }
            if let url = story.backgroundBlurredFrameURL?.trimmingCharacters(in: .whitespacesAndNewlines), !url.isEmpty {
                return url
            }
            return story.mediaItem.url
        }()

        return StoryReplyData(
            storyId: storyId,
            mediaUrl: story.mediaItem.url,
            mediaType: story.mediaItem.type == .video ? "video" : "image",
            authorId: story.authorId,
            expirationTimestamp: story.expirationDate.timeIntervalSince1970,
            previewUrl: previewUrl
        )
    }
}

final class StoryRepository {
    private let firestoreService: FirestoreService

    init(firestoreService: FirestoreService = FirestoreService()) {
        self.firestoreService = firestoreService
    }

    func fetchActiveStories(for userId: String, completion: @escaping (Result<[Story], Error>) -> Void) {
        // Autor ajeno: solo historias activas de audiencias que el usuario puede ver.
        VisibleContentQueries.getDocuments(
            kind: .stories,
            ownerId: userId,
            sort: VisibleContentQueries.oldestFirst,
            build: { $0.order(by: "timestamp", descending: false) }
        ) { documents, error in
            if let error {
                completion(.failure(error))
                return
            }

            let stories = documents.compactMap(Self.decodeStory)
            completion(.success(stories))
        }
    }

    func hasActiveStories(userId: String, completion: @escaping (Bool) -> Void) {
        firestoreService.db.collection("users").document(userId).collection("stories")
            .whereField("expirationDate", isGreaterThan: Date())
            .getDocuments { snapshot, error in
                guard error == nil else {
                    completion(false)
                    return
                }

                completion(!(snapshot?.isEmpty ?? true))
            }
    }

    func fetchStory(userId: String, storyId: String, completion: @escaping (Result<Story, Error>) -> Void) {
        guard FirestoreID.isValid(userId), FirestoreID.isValid(storyId) else {
            completion(.failure(NSError(
                domain: "",
                code: -404,
                userInfo: [NSLocalizedDescriptionKey: NSLocalizedString("errors.storyNotFound", comment: "Story not found")]
            )))
            return
        }

        firestoreService.db.collection("users").document(userId).collection("stories").document(storyId)
            .getDocument { snapshot, error in
                if let error {
                    completion(.failure(error))
                    return
                }

                guard let snapshot, snapshot.exists, let story = Self.decodeStory(from: snapshot) else {
                    completion(.failure(NSError(
                        domain: "",
                        code: -404,
                        userInfo: [NSLocalizedDescriptionKey: NSLocalizedString("errors.storyNotFound", comment: "Story not found")]
                    )))
                    return
                }

                completion(.success(story))
            }
    }

    func fetchStoryReplyData(userId: String, storyId: String, completion: @escaping (StoryReplyData?) -> Void) {
        fetchStory(userId: userId, storyId: storyId) { result in
            switch result {
            case .success(let story):
                completion(StoryReplyData.from(story: story))
            case .failure:
                completion(nil)
            }
        }
    }

    @discardableResult
    func observeReactions(userId: String, storyId: String, onChange: @escaping ([StoryReaction]) -> Void) -> ListenerRegistration {
        firestoreService.db.collection("users").document(userId).collection("stories").document(storyId)
            .collection("reactions")
            .order(by: "timestamp", descending: true)
            .addSnapshotListener { snapshot, error in
                guard error == nil else { return }

                let reactions = snapshot?.documents.compactMap { doc -> StoryReaction? in
                    let data = doc.data()
                    guard let userId = data["userId"] as? String,
                          let reaction = data["reaction"] as? String,
                          let timestamp = (data["timestamp"] as? Timestamp)?.dateValue() else {
                        return nil
                    }
                    return StoryReaction(id: doc.documentID, userId: userId, reaction: reaction, timestamp: timestamp)
                } ?? []

                onChange(reactions.latestPerUser())
            }
    }

    func fetchViewers(userId: String, storyId: String, completion: @escaping ([StoryViewer]) -> Void) {
        firestoreService.db.collection("users").document(userId).collection("stories").document(storyId)
            .collection("viewers")
            .order(by: "timestamp", descending: true)
            .getDocuments { snapshot, error in
                guard error == nil else {
                    completion([])
                    return
                }

                let viewers = snapshot?.documents.compactMap { doc in
                    StoryViewer.from(documentId: doc.documentID, data: doc.data())
                } ?? []

                completion(viewers)
            }
    }

    func markStoryAsViewed(authorId: String, storyId: String, viewer: AppUser, completion: ((Error?) -> Void)? = nil) {
        let viewerRef = firestoreService.db.collection("users").document(authorId).collection("stories").document(storyId)
            .collection("viewers").document(viewer.id)
        let now = Timestamp(date: Date())

        firestoreService.db.runTransaction({ transaction, errorPointer in
            let snapshot: DocumentSnapshot

            do {
                snapshot = try transaction.getDocument(viewerRef)
            } catch let error as NSError {
                errorPointer?.pointee = error
                return nil
            }

            let existingData = snapshot.data() ?? [:]
            let existingCount = existingData["viewCount"] as? Int ?? 1
            let firstViewedAt = existingData["firstViewedAt"] as? Timestamp
                ?? existingData["timestamp"] as? Timestamp
                ?? now

            let viewerData: [String: Any] = [
                "userId": viewer.id,
                "username": viewer.username,
                "profileImagePath": viewer.profileImagePath ?? "",
                "timestamp": now,
                "firstViewedAt": firstViewedAt,
                "lastViewedAt": now,
                "viewCount": snapshot.exists ? existingCount + 1 : 1
            ]

            transaction.setData(viewerData, forDocument: viewerRef, merge: true)
            return nil
        }) { _, error in
            completion?(error)
        }
    }

    func addReaction(
        userId: String,
        storyId: String,
        currentUserId: String,
        reaction: String,
        completion: @escaping (Error?) -> Void
    ) {
        let db = firestoreService.db
        let reactionsCollection = db.collection("users").document(userId).collection("stories").document(storyId)
            .collection("reactions")
        let canonicalRef = reactionsCollection.document(currentUserId)

        let reactionData: [String: Any] = [
            "userId": currentUserId,
            "reaction": reaction,
            "timestamp": Timestamp()
        ]

        // Upsert por usuario y elimina docs legacy con IDs aleatorios.
        reactionsCollection
            .whereField("userId", isEqualTo: currentUserId)
            .getDocuments { snapshot, error in
                if let error {
                    completion(error)
                    return
                }

                let batch = db.batch()
                batch.setData(reactionData, forDocument: canonicalRef, merge: true)

                for doc in snapshot?.documents ?? [] where doc.documentID != currentUserId {
                    batch.deleteDocument(doc.reference)
                }

                batch.commit(completion: completion)
            }
    }

    func softDeleteStory(userId: String, storyId: String, completion: @escaping (Error?) -> Void) {
        let storyRef = firestoreService.db.collection("users").document(userId).collection("stories").document(storyId)
        let recentlyDeletedRef = firestoreService.db.collection("users").document(userId).collection("recentlyDeleted").document(storyId)

        storyRef.getDocument { document, error in
            if let error {
                completion(error)
                return
            }

            guard let data = document?.data() else {
                completion(NSError(domain: "", code: -404, userInfo: [NSLocalizedDescriptionKey: NSLocalizedString("errors.storyNotFound", comment: "Story not found")]))
                return
            }

            var deletedData = data
            deletedData["deletedAt"] = FieldValue.serverTimestamp()
            deletedData["type"] = "story"

            recentlyDeletedRef.setData(deletedData) { error in
                if let error {
                    completion(error)
                    return
                }

                storyRef.delete(completion: completion)
            }
        }
    }

    func permanentlyDeleteStory(userId: String, storyId: String, completion: @escaping (Error?) -> Void) {
        guard Auth.auth().currentUser?.uid == userId else {
            completion(NSError(domain: "", code: -1, userInfo: [NSLocalizedDescriptionKey: NSLocalizedString("messaging.error.notAuthenticated", comment: "Not authenticated")]))
            return
        }

        Task {
            do {
                try await FirestoreService.shared.permanentlyDeleteRecentlyDeleted(ids: [storyId])
                completion(nil)
            } catch {
                completion(error)
            }
        }
    }

    func restoreStory(userId: String, storyId: String, completion: @escaping (Error?) -> Void) {
        let storyRef = firestoreService.db.collection("users").document(userId).collection("stories").document(storyId)
        let recentlyDeletedRef = firestoreService.db.collection("users").document(userId).collection("recentlyDeleted").document(storyId)

        recentlyDeletedRef.getDocument { snapshot, error in
            if let error {
                completion(error)
                return
            }

            guard var data = snapshot?.data() else {
                completion(NSError(domain: "", code: -404, userInfo: [NSLocalizedDescriptionKey: NSLocalizedString("errors.documentNotFound", comment: "Document not found")]))
                return
            }

            data.removeValue(forKey: "deletedAt")
            data.removeValue(forKey: "type")

            storyRef.setData(data) { error in
                if let error {
                    completion(error)
                    return
                }

                recentlyDeletedRef.delete(completion: completion)
            }
        }
    }

    private static func decodeStory(from doc: DocumentSnapshot) -> Story? {
        guard let data = doc.data() else { return nil }
        return decodeStoryData(data, documentId: doc.documentID)
    }

    private static func decodeStory(_ doc: QueryDocumentSnapshot) -> Story? {
        decodeStoryData(doc.data(), documentId: doc.documentID)
    }

    static func decodeBackendStory(_ document: BackendStoryDocument) -> Story? {
        let mediaItem: MediaItem
        if let backendMediaItem = document.mediaItem,
           let mediaType = MediaItem.MediaType(rawValue: backendMediaItem.type),
           !backendMediaItem.url.isEmpty {
            mediaItem = MediaItem(type: mediaType, url: backendMediaItem.url)
        } else if let imagePath = document.imagePath, !imagePath.isEmpty {
            mediaItem = MediaItem(type: .image, url: imagePath)
        } else if let videoUrl = document.videoUrl, !videoUrl.isEmpty {
            mediaItem = MediaItem(type: .video, url: videoUrl)
        } else {
            LogConfig.log("❌ StoryRepository: backend story \(document.id) missing media", category: "Story")
            return nil
        }

        let timestamp = Date(timeIntervalSince1970: (document.timestamp ?? Date().timeIntervalSince1970 * 1000.0) / 1000.0)
        let resolvedExpirationHours = document.expirationHours ?? (document.chainId != nil ? 48 : 24)
        let expirationDate = Date(timeIntervalSince1970: (
            document.expirationDate
            ?? timestamp.addingTimeInterval(TimeInterval(resolvedExpirationHours * 60 * 60)).timeIntervalSince1970 * 1000.0
        ) / 1000.0)
        let textPosition: CGPoint?
        if let textPositionX = document.textPositionX,
           let textPositionY = document.textPositionY {
            textPosition = CGPoint(x: textPositionX, y: textPositionY)
        } else {
            textPosition = nil
        }
        let drawingData: Data?
        if let encodedDrawingData = document.drawingData {
            drawingData = Data(base64Encoded: encodedDrawingData)
        } else {
            drawingData = nil
        }

        return Story(
            id: document.id,
            authorId: document.authorId,
            username: document.username ?? "",
            mediaItem: mediaItem,
            duration: document.duration ?? 5.0,
            timestamp: timestamp,
            expirationHours: resolvedExpirationHours,
            expirationDate: expirationDate,
            profileImagePath: document.profileImagePath,
            audience: document.audience,
            customListId: document.customListId,
            text: document.text,
            textPosition: textPosition,
            textStyle: document.textStyle,
            textPositionNormX: document.textPositionNormX,
            textPositionNormY: document.textPositionNormY,
            textColorHex: document.textColorHex,
            textFontSize: document.textFontSize,
            textAlignment: document.textAlignment,
            textBackgroundFill: document.textBackgroundFill,
            textStroke: document.textStroke,
            textVisualEffect: document.textVisualEffect,
            textMotion: document.textMotion,
            forcesAllCaps: document.forcesAllCaps,
            textLayerOrder: document.textLayerOrder,
            textOverlayLive: document.textOverlayLive,
            textOverlays: document.textOverlays,
            stickers: document.stickers,
            drawingData: drawingData,
            aspectRatio: document.aspectRatio,
            backgroundFrameURL: document.backgroundFrameURL,
            backgroundBlurredFrameURL: document.backgroundBlurredFrameURL,
            chainId: document.chainId,
            chainPosition: document.chainPosition,
            chainTitle: document.chainTitle,
            aiGenerated: document.aiGenerated ?? false,
            aiLabelSource: document.aiLabelSource
        )
    }

    private static func decodeStoryData(_ rawData: [String: Any], documentId: String) -> Story? {
        var data = rawData
        var mediaItem: MediaItem?

        if let mediaItemData = data["mediaItem"] as? [String: Any],
           let typeString = mediaItemData["type"] as? String,
           let type = MediaItem.MediaType(rawValue: typeString),
           let url = mediaItemData["url"] as? String {
            mediaItem = MediaItem(type: type, url: url)
        } else if let imagePath = data["imagePath"] as? String, !imagePath.isEmpty {
            mediaItem = MediaItem(type: .image, url: imagePath)
        } else if let videoUrl = data["videoUrl"] as? String, !videoUrl.isEmpty {
            mediaItem = MediaItem(type: .video, url: videoUrl)
        }

        guard let mediaItem else { return nil }

        data["mediaItem"] = ["type": mediaItem.type.rawValue, "url": mediaItem.url]
        data["id"] = documentId

        return try? Firestore.Decoder().decode(Story.self, from: data)
    }

    private func deleteMediaFromStorage(mediaUrl: String, completion: @escaping (Error?) -> Void) {
        guard let url = URL(string: mediaUrl) else {
            completion(
                NSError(
                    domain: "",
                    code: -1,
                    userInfo: [NSLocalizedDescriptionKey: NSLocalizedString("stories.error.invalidMediaUrl", comment: "Invalid media URL")]
                )
            )
            return
        }

        let storagePath = extractStoragePath(from: url)
        Storage.storage().reference().child(storagePath).delete(completion: completion)
    }

    private func extractStoragePath(from url: URL) -> String {
        let path = url.path
        if path.contains("/o/") {
            let components = path.components(separatedBy: "/o/")
            if components.count > 1 {
                let encodedPath = components[1]
                return encodedPath.removingPercentEncoding ?? encodedPath
            }
        }

        return url.lastPathComponent
    }
}
