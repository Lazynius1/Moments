import Foundation
import FirebaseFirestore
import FirebaseAuth
import Combine
import CryptoKit

struct SharedGalleryMediaPage {
    let messages: [EnhancedMessage]
    let nextCursor: MessageSyncCursor?
    let hasMore: Bool
}

@MainActor
class ChatService: ObservableObject {
    // MARK: - Properties
    let db = Firestore.firestore()
    let firestoreservice = FirestoreService()
    let encryptionService = EncryptionService.shared // 🔐 Encryption service
    
    @Published var activeListeners: [String: ListenerRegistration] = [:]
    @Published var typingUsers: [String: Set<String>] = [:] // conversationId: Set<userId>
    private var listenerGenerations: [String: Int] = [:]
    /// Orden de snapshots del chat abierto: cada snapshot se procesa en su propio Task
    /// y uno viejo puede terminar después que uno nuevo; ese resultado se descarta.
    private var messageSnapshotSequence: [String: Int] = [:]
    private var deliveredMessageSnapshotSequence: [String: Int] = [:]
    /// Reprocesa el último snapshot del chat abierto (p. ej. al llegar su clave E2E).
    private var messageSnapshotReplayers: [String: () -> Void] = [:]
    /// Conversaciones con mensajes que no se pudieron descifrar en la última hidratación.
    private var conversationsWithUndecryptableMessages: Set<String> = []
    private var undecryptableRetryAttempts: [String: Int] = [:]
    private var undecryptableRetryTasks: [String: Task<Void, Never>] = [:]
    private var conversationKeyObserver: NSObjectProtocol?
    /// Reacciones vivas por conversación, mantenidas por `listenToMessageReactions`.
    var liveReactionMaps: [String: [String: [String: [String]]]] = [:]
    private var deliveredMarksInFlight: Set<String> = []
    /// Previews del inbox ya resueltas, por conversación, con la firma del doc que las produjo.
    private var conversationPreviewCache: [String: (signature: String, snapshot: ConversationLatestSnapshot)] = [:]
    /// Merge vivo del inbox; si ya hay listeners, no se recrean al volver a Mensajes.
    var inboxMerge: GroupInboxMerge?
    /// Ventana viva + páginas antiguas del inbox directo (ver ChatService+InboxPaging).
    var directInboxPaging: DirectInboxPaging?
    
    private var typingTimer: Timer?
    private let typingTimeout: TimeInterval = 3.0
    /// Conversación donde ya consta que se está escribiendo; se renueva de vez en cuando, no por tecla.
    private var activeTyping: (key: String, writtenAt: Date)?
    private let typingRefreshInterval: TimeInterval = 5.0
    /// Conversaciones cuyo aviso ya se ha borrado y no se ha vuelto a escribir.
    private var clearedTypingKeys = Set<String>()

    /// Plazo máximo esperando el ack de Firestore antes de degradar el envío a la cola offline.
    static let sendAckTimeoutNanos: UInt64 = 15_000_000_000

    /// Estado compartido entre el timeout y el callback de setData; ambos corren en main.
    final class SendAckState: @unchecked Sendable {
        var completed = false
        var timedOut = false
    }

    struct ChatMediaUploadResult {
        let mediaUrl: String?
        let thumbnailUrl: String?
        let mediaObjectPath: String?
        let thumbnailObjectPath: String?
        let mediaEncryption: EncryptedChatMediaMetadata?
        let thumbnailEncryption: EncryptedChatMediaMetadata?
    }

    struct MessageHistoryPage {
        let messages: [EnhancedMessage]
        /// Cursor del último documento examinado, aunque el mensaje se filtre de la UI.
        let nextCursor: MessageSyncCursor?
        /// Se calcula con documentos Firestore, no con mensajes visibles tras filtrar.
        let hasMore: Bool
    }

    struct CachedResolvedMedia {
        let mediaUrl: String?
        let thumbnailUrl: String?
    }
    let encryptedMediaResolver: EncryptedMediaResolver
    
    // MARK: - Initialization
    static let shared = ChatService() // ✅ Singleton para acceso global
    
    init() {
        self.encryptedMediaResolver = EncryptedMediaResolver(encryptionService: EncryptionService.shared)
        conversationKeyObserver = NotificationCenter.default.addObserver(
            forName: .chatConversationKeyDidLoad,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let conversationId = notification.userInfo?["conversationId"] as? String else { return }
            Task { @MainActor [weak self] in
                self?.replayMessagesSnapshotIfUndecryptable(conversationId: conversationId)
            }
        }
    }
    
    
    // MARK: - Listeners Management

    func removeAllListeners() {
        activeListeners.values.forEach { $0.remove() }
        activeListeners.removeAll()
        listenerGenerations.removeAll()
        liveReactionMaps.removeAll()
        messageSnapshotReplayers.removeAll()
        undecryptableRetryTasks.values.forEach { $0.cancel() }
        undecryptableRetryTasks.removeAll()
        undecryptableRetryAttempts.removeAll()
        conversationsWithUndecryptableMessages.removeAll()
        conversationPreviewCache.removeAll()
    }

    // MARK: - Orden de snapshots y reintento de descifrado

    private func nextMessageSnapshotSequence(for conversationId: String) -> Int {
        let next = messageSnapshotSequence[conversationId, default: 0] + 1
        messageSnapshotSequence[conversationId] = next
        return next
    }

    /// true si el snapshot es más nuevo que el último entregado a la UI.
    private func claimMessageSnapshotDelivery(_ sequence: Int, for conversationId: String) -> Bool {
        guard sequence > deliveredMessageSnapshotSequence[conversationId, default: 0] else { return false }
        deliveredMessageSnapshotSequence[conversationId] = sequence
        return true
    }

    /// Lo llama la hidratación cuando un mensaje no se pudo descifrar: se reintenta
    /// releyendo la clave del servidor con backoff (máx. 3 intentos por apertura del chat).
    func noteUndecryptableMessage(conversationId: String) {
        conversationsWithUndecryptableMessages.insert(conversationId)
        guard undecryptableRetryTasks[conversationId] == nil else { return }
        let attempt = undecryptableRetryAttempts[conversationId, default: 0]
        let delays: [UInt64] = [2, 8, 30]
        guard attempt < delays.count else { return }
        undecryptableRetryAttempts[conversationId] = attempt + 1
        let delay = delays[attempt]
        undecryptableRetryTasks[conversationId] = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: delay * 1_000_000_000)
            guard !Task.isCancelled, let self else { return }
            // Si la clave se carga, `chatConversationKeyDidLoad` dispara la rehidratación.
            _ = await self.encryptionService.refreshConversationKeyFromServer(for: conversationId)
            self.undecryptableRetryTasks[conversationId] = nil
        }
    }

    private func replayMessagesSnapshotIfUndecryptable(conversationId: String) {
        guard conversationsWithUndecryptableMessages.contains(conversationId) else { return }
        conversationsWithUndecryptableMessages.remove(conversationId)
        // También la preview del inbox debe volver a resolverse.
        conversationPreviewCache.removeValue(forKey: conversationId)
        messageSnapshotReplayers[conversationId]?()
    }
    
    func removeListener(for conversationId: String) {
        bumpListenerGeneration(for: conversationId)
        activeListeners[conversationId]?.remove()
        activeListeners.removeValue(forKey: conversationId)
        messageSnapshotReplayers.removeValue(forKey: conversationId)
        undecryptableRetryTasks.removeValue(forKey: conversationId)?.cancel()
        undecryptableRetryAttempts.removeValue(forKey: conversationId)

        let reactionsKey = "reactions_\(conversationId)"
        bumpListenerGeneration(for: reactionsKey)
        activeListeners[reactionsKey]?.remove()
        activeListeners.removeValue(forKey: reactionsKey)
        liveReactionMaps.removeValue(forKey: conversationId)

        let prefsKey = "conversation_prefs_\(conversationId)"
        bumpListenerGeneration(for: prefsKey)
        activeListeners[prefsKey]?.remove()
        activeListeners.removeValue(forKey: prefsKey)

        let buzzKey = "buzz_\(conversationId)"
        bumpListenerGeneration(for: buzzKey)
        activeListeners[buzzKey]?.remove()
        activeListeners.removeValue(forKey: buzzKey)
        
        let typingKey = "typing_\(conversationId)"
        activeListeners[typingKey]?.remove()
        activeListeners.removeValue(forKey: typingKey)
        typingUsers.removeValue(forKey: conversationId)
    }

    func beginListenerGeneration(for key: String) -> Int {
        bumpListenerGeneration(for: key)
        return listenerGeneration(for: key)
    }

    func isCurrentListenerGeneration(_ generation: Int, for key: String) -> Bool {
        listenerGeneration(for: key) == generation
    }

    private func bumpListenerGeneration(for key: String) {
        listenerGenerations[key, default: 0] += 1
    }

    private func listenerGeneration(for key: String) -> Int {
        listenerGenerations[key, default: 0]
    }
    
    func removeTypingListener(for conversationId: String) {
        let typingKey = "typing_\(conversationId)"
        activeListeners[typingKey]?.remove()
        activeListeners.removeValue(forKey: typingKey)
        typingUsers.removeValue(forKey: conversationId)
    }
    
    func removeConversationsListener(for userId: String) {
        activeListeners.removeValue(forKey: "group_conversations_\(userId)")?.remove()

        let listenerKey = "conversations_\(userId)"
        activeListeners[listenerKey]?.remove()
        activeListeners.removeValue(forKey: listenerKey)
        if inboxMerge?.userId == userId {
            inboxMerge = nil
        }
        if directInboxPaging?.userId == userId {
            directInboxPaging = nil
        }
    }
    
    // MARK: - Real-time Messages with Decryption
    func listenToMessages(
        conversationId: String,
        cutoffDate: Date? = nil,
        limit: Int = 50,
        replaceExisting: Bool = true,
        completion: @escaping (Result<[EnhancedMessage], Error>) -> Void
    ) {
        if !replaceExisting, activeListeners[conversationId] != nil {
            return
        }

        let generation = beginListenerGeneration(for: conversationId)
        activeListeners[conversationId]?.remove()
        activeListeners[conversationId] = nil

        let attachListener = { [weak self] in
            guard let self else { return }
            guard self.isCurrentListenerGeneration(generation, for: conversationId) else { return }
            let cutoff = self.resolvedHistoryCutoff(conversationId: conversationId, cutoffDate: cutoffDate)
            var latestSnapshot: QuerySnapshot?
            // Cada snapshot lleva número de secuencia; solo se entrega a la UI si es más
            // nuevo que el último entregado (los Tasks pueden terminar desordenados).
            let process: (QuerySnapshot?, Error?) -> Void = { [weak self] snapshot, error in
                guard let self, self.isCurrentListenerGeneration(generation, for: conversationId) else { return }
                let sequence = self.nextMessageSnapshotSequence(for: conversationId)
                Task { @MainActor [weak self] in
                    await self?.handleMessagesSnapshot(
                        snapshot: snapshot,
                        error: error,
                        conversationId: conversationId,
                        cutoffDate: cutoffDate,
                        completion: { [weak self] result in
                            guard let self,
                                  self.claimMessageSnapshotDelivery(sequence, for: conversationId) else { return }
                            completion(result)
                        }
                    )
                }
            }
            let listener = self.db.messagingThread(conversationId)
                .messagingMessages
                .applyingHistoryCutoff(cutoff)
                .order(by: "timestamp", descending: false)
                .limit(toLast: limit)
                .addSnapshotListener { snapshot, error in
                    if let snapshot { latestSnapshot = snapshot }
                    process(snapshot, error)
                }
            self.messageSnapshotReplayers[conversationId] = {
                guard let latestSnapshot else { return }
                process(latestSnapshot, nil)
            }
            self.activeListeners[conversationId] = listener
        }

        if encryptionService.isConversationKeyCached(for: conversationId) {
            attachListener()
            return
        }

        Task {
            await preloadConversationKey(for: conversationId)
            await MainActor.run {
                guard self.isCurrentListenerGeneration(generation, for: conversationId) else { return }
                attachListener()
            }
        }
    }
    
    // ✅ ONE-SHOT FETCH: útil para pantallas de stats donde no necesitamos listener vivo
    func fetchRecentMessages(conversationId: String, cutoffDate: Date? = nil, limit: Int = 300, completion: @escaping (Result<[EnhancedMessage], Error>) -> Void) {
        Task { [weak self] in
            guard let self else { return }
            await preloadConversationKey(for: conversationId)
            do {
                let snapshot = try await db.messagingThread(conversationId)
                    .messagingMessages
                    .applyingHistoryCutoff(resolvedHistoryCutoff(conversationId: conversationId, cutoffDate: cutoffDate))
                    .order(by: "timestamp", descending: false)
                    .limit(toLast: limit)
                    .getDocuments()
                await handleMessagesSnapshot(
                    snapshot: snapshot,
                    error: nil,
                    conversationId: conversationId,
                    cutoffDate: cutoffDate,
                    completion: completion
                )
            } catch {
                await handleMessagesSnapshot(
                    snapshot: nil,
                    error: error,
                    conversationId: conversationId,
                    cutoffDate: cutoffDate,
                    completion: completion
                )
            }
        }
    }

    /// Media compartido del hilo (fotos/vídeos) para Conversation Settings — no depende del prefetch.
    func fetchSharedGalleryMedia(
        conversationId: String,
        limit: Int = 30,
        before: MessageSyncCursor? = nil,
        completion: @escaping (Result<SharedGalleryMediaPage, Error>) -> Void
    ) {
        Task { [weak self] in
            guard let self else { return }
            await preloadConversationKey(for: conversationId)
            do {
                var query: Query = db.messagingThread(conversationId)
                    .messagingMessages
                    .whereField("type", in: [MessageType.image.rawValue, MessageType.video.rawValue])
                    .order(by: "timestamp", descending: true)
                    .order(by: FieldPath.documentID(), descending: true)
                    .limit(to: limit)
                if let before {
                    query = query.start(after: [Timestamp(date: before.timestamp), before.messageId])
                }
                let snapshot = try await query.getDocuments()
                let nextCursor = snapshot.documents.last.flatMap { document -> MessageSyncCursor? in
                    guard let timestamp = document.data()["timestamp"] as? Timestamp else { return nil }
                    return MessageSyncCursor(timestamp: timestamp.dateValue(), messageId: document.documentID)
                }
                await handleMessagesSnapshot(
                    snapshot: snapshot,
                    error: nil,
                    conversationId: conversationId,
                    hydrateReactions: false
                ) { result in
                    completion(result.map { messages in
                        SharedGalleryMediaPage(
                            messages: messages,
                            nextCursor: nextCursor,
                            hasMore: snapshot.documents.count == limit && nextCursor != nil
                        )
                    })
                }
            } catch {
                await MainActor.run { completion(.failure(error)) }
            }
        }
    }

    func fetchMessage(conversationId: String, messageId: String, completion: @escaping (Result<EnhancedMessage?, Error>) -> Void) {
        Task { [weak self] in
            guard let self else { return }
            await preloadConversationKey(for: conversationId)

            do {
                let document = try await db.messagingThread(conversationId)
                    .messagingMessages
                    .document(messageId)
                    .getDocument()

                guard document.exists, let data = document.data() else {
                    await MainActor.run { completion(.success(nil)) }
                    return
                }

                if let deletedFor = data["deletedFor"] as? [String],
                   let currentUserId = Auth.auth().currentUser?.uid,
                   deletedFor.contains(currentUserId) {
                    await MainActor.run { completion(.success(nil)) }
                    return
                }

                if let vanishedFor = data["vanishedFor"] as? [String],
                   let currentUserId = Auth.auth().currentUser?.uid,
                   vanishedFor.contains(currentUserId) {
                    await MainActor.run { completion(.success(nil)) }
                    return
                }

                var message = await buildEnhancedMessage(
                    from: data,
                    docId: document.documentID,
                    conversationId: conversationId
                )
                let reactions = await fetchReactionMap(
                    conversationId: conversationId,
                    messageIds: [message.id]
                )
                message.reactions = mergeLegacyAndLiveReactions(
                    legacy: message.reactions,
                    live: reactions[message.id]
                )

                await MainActor.run { completion(.success(message)) }
            } catch {
                await MainActor.run { completion(.failure(error)) }
            }
        }
    }
    
    // ✅ NUEVO: Cargar mensajes anteriores (Paginación)
    /// Cursor compuesto (timestamp + documentID), simétrico a `fetchMessagesAfter`:
    /// con timestamps empatados en el borde de página, el filtro solo-timestamp
    /// se saltaba mensajes para siempre.
    func fetchOlderMessages(conversationId: String, before cursor: MessageSyncCursor, cutoffDate: Date? = nil, limit: Int = 25, completion: @escaping (Result<MessageHistoryPage, Error>) -> Void) {
        Task { [weak self] in
            guard let self else { return }
            await preloadConversationKey(for: conversationId)
            do {
                let collection = db.messagingThread(conversationId)
                    .messagingMessages
                    .applyingHistoryCutoff(resolvedHistoryCutoff(conversationId: conversationId, cutoffDate: cutoffDate))

                let snapshot: QuerySnapshot
                if cursor.messageId.isEmpty {
                    snapshot = try await collection
                        .whereField("timestamp", isLessThan: Timestamp(date: cursor.timestamp))
                        .order(by: "timestamp", descending: true)
                        .limit(to: limit)
                        .getDocuments()
                } else {
                    snapshot = try await collection
                        .order(by: "timestamp", descending: true)
                        .order(by: FieldPath.documentID(), descending: true)
                        .start(after: [Timestamp(date: cursor.timestamp), cursor.messageId])
                        .limit(to: limit)
                        .getDocuments()
                }

                let nextCursor = snapshot.documents.last.flatMap { document -> MessageSyncCursor? in
                    guard let timestamp = document.data()["timestamp"] as? Timestamp else { return nil }
                    return MessageSyncCursor(
                        timestamp: timestamp.dateValue(),
                        messageId: document.documentID
                    )
                }
                let hasMore = snapshot.documents.count >= limit

                await handleMessagesSnapshot(
                    snapshot: snapshot,
                    error: nil,
                    conversationId: conversationId,
                    cutoffDate: cutoffDate,
                    hydrateReactions: false,
                    completion: { result in
                        completion(result.map { messages in
                            MessageHistoryPage(
                                messages: messages,
                                nextCursor: nextCursor,
                                hasMore: hasMore
                            )
                        })
                    }
                )
            } catch {
                await MainActor.run { completion(.failure(error)) }
            }
        }
    }

    /// Mensajes posteriores a un cursor estable (timestamp + documentID).
    func fetchMessagesAfter(
        conversationId: String,
        after cursor: MessageSyncCursor,
        cutoffDate: Date? = nil,
        limit: Int = 50,
        completion: @escaping (Result<[EnhancedMessage], Error>) -> Void
    ) {
        Task { [weak self] in
            guard let self else { return }
            await preloadConversationKey(for: conversationId)
            do {
                let collection = db.messagingThread(conversationId)
                    .messagingMessages
                    .applyingHistoryCutoff(resolvedHistoryCutoff(conversationId: conversationId, cutoffDate: cutoffDate))

                let snapshot: QuerySnapshot
                if cursor.messageId.isEmpty {
                    snapshot = try await collection
                        .whereField("timestamp", isGreaterThan: Timestamp(date: cursor.timestamp))
                        .order(by: "timestamp", descending: false)
                        .order(by: FieldPath.documentID(), descending: false)
                        .limit(to: limit)
                        .getDocuments()
                } else {
                    snapshot = try await collection
                        .order(by: "timestamp", descending: false)
                        .order(by: FieldPath.documentID(), descending: false)
                        .start(after: [Timestamp(date: cursor.timestamp), cursor.messageId])
                        .limit(to: limit)
                        .getDocuments()
                }

                await handleMessagesSnapshot(
                    snapshot: snapshot,
                    error: nil,
                    conversationId: conversationId,
                    cutoffDate: cutoffDate
                ) { result in
                    switch result {
                    case .success(let messages):
                        let filtered = messages.filter { message in
                            MessageSyncCursor(timestamp: message.timestamp, messageId: message.id)
                                .isAfter(cursor)
                        }
                        completion(.success(filtered))
                    case .failure(let error):
                        completion(.failure(error))
                    }
                }
            } catch {
                await handleMessagesSnapshot(
                    snapshot: nil,
                    error: error,
                    conversationId: conversationId,
                    cutoffDate: cutoffDate,
                    completion: completion
                )
            }
        }
    }

    // ✅ Nueva función helper para manejar el snapshot de manera async
    private func handleMessagesSnapshot(
        snapshot: QuerySnapshot?,
        error: Error?,
        conversationId: String,
        cutoffDate: Date? = nil,
        hydrateReactions: Bool = true,
        completion: @escaping (Result<[EnhancedMessage], Error>) -> Void
    ) async {
        if let error = error {
            completion(.failure(error))
            return
        }
        
        guard let documents = snapshot?.documents else {
            completion(.success([]))
            return
        }

        // Clave de conversación antes de descifrar media (evita huecos en blanco al abrir el chat).
        await preloadConversationKey(for: conversationId)

        // Punto de corte temporal: ocultar mensajes que el usuario ya había borrado antes de restauración
        let cutoffDateToUse = resolvedHistoryCutoff(conversationId: conversationId, cutoffDate: cutoffDate)?.exclusiveDate
        
        var messages: [EnhancedMessage]

        if LocalFirstMessagingSettings.isEnabled {
            messages = await buildMessagesFromSnapshotUsingLocalCache(
                documents: documents,
                conversationId: conversationId,
                cutoffDate: cutoffDateToUse
            )
        } else {
            messages = []
            for doc in documents {
                let data = doc.data()

                if let deletedFor = data["deletedFor"] as? [String],
                   let currentUserId = Auth.auth().currentUser?.uid,
                   deletedFor.contains(currentUserId) {
                    continue
                }

                if let vanishedFor = data["vanishedFor"] as? [String],
                   let currentUserId = Auth.auth().currentUser?.uid,
                   vanishedFor.contains(currentUserId) {
                    continue
                }

                if let cutoff = cutoffDateToUse,
                   let msgTimestamp = (data["timestamp"] as? Timestamp)?.dateValue(),
                   msgTimestamp <= cutoff {
                    continue
                }

                let message = await buildEnhancedMessage(
                    from: data,
                    docId: doc.documentID,
                    conversationId: conversationId
                )
                messages.append(message)
            }
        }

        if hydrateReactions {
            // Con el listener de reacciones activo ya tenemos el mapa completo en memoria;
            // solo se consulta Firestore si aún no ha llegado su primer snapshot.
            let fetchedReactions: [String: [String: [String]]]
            if activeListeners["reactions_\(conversationId)"] != nil,
               let live = liveReactionMaps[conversationId] {
                fetchedReactions = live
            } else {
                fetchedReactions = await fetchReactionMap(
                    conversationId: conversationId,
                    messageIds: messages.map(\.id)
                )
            }
            messages = messages.map { message in
                var updated = message
                updated.reactions = mergeLegacyAndLiveReactions(
                    legacy: message.reactions,
                    live: fetchedReactions[message.id]
                )
                return updated
            }
        }
        
        
        // ✅ Marcar mensajes como entregados automáticamente
        if let currentUserId = Auth.auth().currentUser?.uid {
            markMessagesAsDelivered(messages: messages, conversationId: conversationId, currentUserId: currentUserId)
        }
        
        let finalMessages = messages
        await MainActor.run {
            completion(.success(finalMessages))
        }
    }
    
    // MARK: - Send Messages with Encryption
    func sendStoryReplyMessage(conversationId: String, senderId: String, content: String, storyReplyData: [String: String], isVanishModeMessage: Bool = false, completion: @escaping (Result<EnhancedMessage, Error>) -> Void) {
        let messageId = UUID().uuidString

        // 🔐 Encrypt content before sending (Async)
        Task {
            let encryptedContent: String
            do {
                encryptedContent = try await encryptMessageContent(content, for: conversationId)
            } catch {
                completion(.failure(error))
                return
            }

            let message = EnhancedMessage(
                id: messageId,
                conversationId: conversationId,
                senderId: senderId,
                type: .text,
                content: encryptedContent, // Store encrypted content
                mediaUrl: nil,
                thumbnailUrl: nil,
                duration: nil,
                fileName: nil,
                fileSize: nil,
                latitude: nil,
                longitude: nil,
                timestamp: Date(),
                status: .sending,
                isRead: false,
                isDeleted: false,
                deletedAt: nil,
                editedAt: nil,
                reactions: nil,
                replyTo: nil,
                expirationDate: nil,
                isViewed: false,
                storyReplyData: storyReplyData,
                isVanishModeMessage: isVanishModeMessage ? true : nil
            )

            sendMessage(message, useServerTimestamp: true, completion: completion)
        }
    }
    
    func sendTextMessage(conversationId: String, senderId: String, content: String, replyTo: String? = nil, messageId: String? = nil, isVanishModeMessage: Bool = false, vanishExpiresAt: Date? = nil, mentionedUserIds: [String]? = nil, completion: @escaping (Result<EnhancedMessage, Error>) -> Void) {
        let finalMessageId = messageId ?? UUID().uuidString
        
        // 🔐 Encrypt content before sending (Async)
        Task {
            let encryptedContent: String
            do {
                encryptedContent = try await encryptMessageContent(content, for: conversationId)
            } catch {
                completion(.failure(error))
                return
            }

            let message = EnhancedMessage(
                id: finalMessageId,
                conversationId: conversationId,
                senderId: senderId,
                type: .text,
                content: encryptedContent, // Store encrypted content
                mediaUrl: nil,
                thumbnailUrl: nil,
                duration: nil,
                fileName: nil,
                fileSize: nil,
                latitude: nil,
                longitude: nil,
                timestamp: Date(),
                status: .sending,
                isRead: false,
                isDeleted: false,
                deletedAt: nil,
                editedAt: nil,
                reactions: nil,
                replyTo: replyTo,
                expirationDate: nil,
                isViewed: false,
                isVanishModeMessage: isVanishModeMessage ? true : nil,
                vanishExpiresAt: vanishExpiresAt
            )
            message.mentionedUserIds = mentionedUserIds?.isEmpty == false ? mentionedUserIds : nil
            
            sendMessage(message, useServerTimestamp: true, completion: completion)
        }
    }

    /// GIF/sticker de Giphy: referencia pública (sin re-subida ni cifrado de bytes).
    func sendGiphyReferenceMessage(
        conversationId: String,
        senderId: String,
        type: MessageType,
        giphyId: String,
        mediaUrl: String,
        width: Int = 0,
        height: Int = 0,
        messageId: String? = nil,
        isVanishModeMessage: Bool = false,
        completion: @escaping (Result<EnhancedMessage, Error>) -> Void
    ) {
        let finalMessageId = messageId ?? UUID().uuidString
        let message = EnhancedMessage(
            id: finalMessageId,
            conversationId: conversationId,
            senderId: senderId,
            type: type,
            content: nil,
            mediaUrl: mediaUrl,
            thumbnailUrl: nil,
            duration: nil,
            fileName: "giphy_\(giphyId)",
            fileSize: nil,
            mediaWidth: width > 0 ? width : nil,
            mediaHeight: height > 0 ? height : nil,
            latitude: nil,
            longitude: nil,
            timestamp: Date(),
            status: .sending,
            isRead: false,
            isDeleted: false,
            deletedAt: nil,
            editedAt: nil,
            reactions: nil,
            replyTo: nil,
            expirationDate: nil,
            isViewed: false,
            isVanishModeMessage: isVanishModeMessage ? true : nil
        )
        sendMessage(message, useServerTimestamp: true, completion: completion)
    }
    
    func sendEphemeralMessage(
        conversationId: String,
        senderId: String,
        content: String? = nil,
        mediaUrl: String? = nil,
        mediaObjectPath: String? = nil,
        thumbnailUrl: String? = nil,
        thumbnailObjectPath: String? = nil,
        mediaEncryption: EncryptedChatMediaMetadata? = nil,
        thumbnailEncryption: EncryptedChatMediaMetadata? = nil,
        expirationHours: Int = 24,
        storyReplyData: [String: String]? = nil,
        messageId: String? = nil,
        completion: @escaping (Result<EnhancedMessage, Error>) -> Void
    ) {
        let messageId = messageId ?? UUID().uuidString
        let expirationDate = Calendar.current.date(byAdding: .hour, value: expirationHours, to: Date())
        
        // 🔐 Encrypt content if it's text (Async)
        Task {
            let encryptedContent: String?
            do {
                if let content {
                    encryptedContent = try await encryptMessageContent(content, for: conversationId)
                } else {
                    encryptedContent = nil
                }
            } catch {
                completion(.failure(error))
                return
            }
            
            let message = EnhancedMessage(
                id: messageId,
                conversationId: conversationId,
                senderId: senderId,
                type: .ephemeral,
                content: encryptedContent, // Store encrypted content
                mediaUrl: mediaUrl,
                thumbnailUrl: thumbnailUrl,
                mediaObjectPath: mediaObjectPath,
                thumbnailObjectPath: thumbnailObjectPath,
                mediaEncryption: mediaEncryption,
                thumbnailEncryption: thumbnailEncryption,
                duration: nil,
                fileName: nil,
                fileSize: nil,
                latitude: nil,
                longitude: nil,
                timestamp: Date(),
                status: .sending,
                isRead: false,
                isDeleted: false,
                deletedAt: nil,
                editedAt: nil,
                reactions: nil,
                replyTo: nil,
                expirationDate: expirationDate,
                isViewed: false,
                storyReplyData: storyReplyData
            )
            
            sendMessage(message, useServerTimestamp: true, completion: completion)
        }
    }
    
    func sendMediaMessage(conversationId: String, senderId: String, type: MessageType, mediaData: Data, fileName: String? = nil, messageId: String? = nil, mediaBatchId: String? = nil, isVanishModeMessage: Bool = false, vanishExpiresAt: Date? = nil, replyTo: String? = nil, textOverlays: [StoryTextOverlayMetadata]? = nil, stickers: [StickerData]? = nil, completion: @escaping (Result<EnhancedMessage, Error>) -> Void) {
        let finalMessageId = messageId ?? UUID().uuidString

        if !NetworkMonitor.shared.isConnected {
            let pending = queueOfflineMediaMessage(
                conversationId: conversationId,
                senderId: senderId,
                type: type,
                mediaData: mediaData,
                messageId: finalMessageId,
                fileName: fileName,
                duration: nil,
                mediaBatchId: mediaBatchId,
                isVanishModeMessage: isVanishModeMessage,
                vanishExpiresAt: vanishExpiresAt,
                replyTo: replyTo,
                textOverlays: textOverlays, stickers: stickers
            )
            completion(.success(pending))
            return
        }

        uploadMedia(data: mediaData, type: type, conversationId: conversationId, messageId: finalMessageId) { [weak self] result in
            switch result {
            case .success(let uploadResult):
                // Mismo id que la subida: la ruta y el AAD del cifrado dependen de él.
                Task { @MainActor in
                    let dimensions = await ChatMediaFileDimensions.read(localURL: uploadResult.mediaUrl)
                    let message = EnhancedMessage(
                        id: finalMessageId,
                        conversationId: conversationId,
                        senderId: senderId,
                        type: type,
                        content: nil, // No text content to encrypt
                        mediaUrl: uploadResult.mediaUrl,
                        thumbnailUrl: uploadResult.thumbnailUrl,
                        mediaObjectPath: uploadResult.mediaObjectPath,
                        thumbnailObjectPath: uploadResult.thumbnailObjectPath,
                        mediaEncryption: uploadResult.mediaEncryption,
                        thumbnailEncryption: uploadResult.thumbnailEncryption,
                        duration: nil,
                        fileName: fileName,
                        fileSize: Int64(mediaData.count),
                        mediaWidth: dimensions.map { Int($0.width) },
                        mediaHeight: dimensions.map { Int($0.height) },
                        latitude: nil,
                        longitude: nil,
                        timestamp: Date(),
                        status: .sending,
                        isRead: false,
                        isDeleted: false,
                        deletedAt: nil,
                        editedAt: nil,
                        reactions: nil,
                        replyTo: replyTo,
                        expirationDate: nil,
                        isViewed: false,
                        mediaBatchId: mediaBatchId,
                        textOverlays: textOverlays, stickers: stickers,
                        isVanishModeMessage: isVanishModeMessage ? true : nil,
                        vanishExpiresAt: vanishExpiresAt
                    )

                    self?.sendMessage(message, useServerTimestamp: true, completion: completion)
                }
                
            case .failure(let error):
                Task { @MainActor in
                    // Fallo de red en la subida: encolar en vez de perder el envío. Si ya
                    // venía de la cola, la acción existe y es la cola quien reintenta.
                    if let self, ChatService.isTransientNetworkError(error),
                       !LocalPersistenceService.shared.hasPendingAction(id: finalMessageId) {
                        let pending = self.queueOfflineMediaMessage(
                            conversationId: conversationId,
                            senderId: senderId,
                            type: type,
                            mediaData: mediaData,
                            messageId: finalMessageId,
                            fileName: fileName,
                            duration: nil,
                            mediaBatchId: mediaBatchId,
                            isVanishModeMessage: isVanishModeMessage,
                            vanishExpiresAt: vanishExpiresAt,
                            replyTo: replyTo,
                            textOverlays: textOverlays, stickers: stickers
                        )
                        completion(.success(pending))
                        return
                    }
                    completion(.failure(error))
                }
            }
        }
    }
    
    func sendLocationMessage(
        conversationId: String,
        senderId: String,
        latitude: Double,
        longitude: Double,
        messageId: String? = nil,
        isVanishModeMessage: Bool = false,
        completion: @escaping (Result<EnhancedMessage, Error>) -> Void
    ) {
        sendStaticLocationMessage(
            conversationId: conversationId,
            senderId: senderId,
            latitude: latitude,
            longitude: longitude,
            name: nil,
            address: nil,
            messageId: messageId,
            isVanishModeMessage: isVanishModeMessage,
            completion: completion
        )
    }

    // ✅ NUEVO: ubicación fija con nombre/dirección opcionales (coordenadas cifradas E2E en `content`)
    func sendStaticLocationMessage(
        conversationId: String,
        senderId: String,
        latitude: Double,
        longitude: Double,
        name: String?,
        address: String?,
        messageId: String? = nil,
        isVanishModeMessage: Bool = false,
        completion: @escaping (Result<EnhancedMessage, Error>) -> Void
    ) {
        let finalMessageId = messageId ?? UUID().uuidString

        // 🔐 Cifrar las coordenadas + lugar igual que el texto
        Task {
            let payload = ChatLocationPayload(lat: latitude, lng: longitude, name: name, address: address)
            let encryptedContent: String
            do {
                encryptedContent = try await encryptMessageContent(payload.encodedJSON() ?? "", for: conversationId)
            } catch {
                completion(.failure(error))
                return
            }

            let message = EnhancedMessage(
                id: finalMessageId,
                conversationId: conversationId,
                senderId: senderId,
                type: .location,
                content: encryptedContent, // Coordenadas cifradas (no en texto plano)
                isLiveLocation: false,
                timestamp: Date(),
                status: .sending,
                isRead: false,
                isDeleted: false,
                isViewed: false,
                isVanishModeMessage: isVanishModeMessage ? true : nil
            )

            sendMessage(message, useServerTimestamp: true, completion: completion)
        }
    }

    // ✅ NUEVO: crear mensaje de ubicación en vivo (coordenadas cifradas E2E en `content`)
    func sendLiveLocationMessage(
        conversationId: String,
        senderId: String,
        latitude: Double,
        longitude: Double,
        name: String?,
        address: String?,
        duration: LiveLocationDuration,
        sessionId: String,
        expiresAt: Date,
        messageId: String? = nil,
        isVanishModeMessage: Bool = false,
        completion: @escaping (Result<EnhancedMessage, Error>) -> Void
    ) {
        let finalMessageId = messageId ?? UUID().uuidString

        Task {
            let payload = ChatLocationPayload(lat: latitude, lng: longitude, name: name, address: address)
            let encryptedContent: String
            do {
                encryptedContent = try await encryptMessageContent(payload.encodedJSON() ?? "", for: conversationId)
            } catch {
                completion(.failure(error))
                return
            }

            let message = EnhancedMessage(
                id: finalMessageId,
                conversationId: conversationId,
                senderId: senderId,
                type: .location,
                content: encryptedContent,
                isLiveLocation: true,
                liveLocationExpiresAt: expiresAt,
                liveLocationDuration: duration.firestoreValue,
                liveLocationSessionId: sessionId,
                locationUpdatedAt: Date(),
                timestamp: Date(),
                status: .sending,
                isRead: false,
                isDeleted: false,
                isViewed: false,
                isVanishModeMessage: isVanishModeMessage ? true : nil
            )

            sendMessage(message, useServerTimestamp: true, completion: completion)
        }
    }

    // ✅ NUEVO: patch de posición para ubicación en vivo (coordenadas cifradas en `content`)
    func updateLiveLocationMessage(
        conversationId: String,
        messageId: String,
        latitude: Double,
        longitude: Double,
        completion: ((Error?) -> Void)? = nil
    ) {
        let ref = db.messagingThread(conversationId)
            .messagingMessages
            .document(messageId)
        Task {
            let payload = ChatLocationPayload(lat: latitude, lng: longitude)
            let encryptedContent: String
            do {
                encryptedContent = try await encryptMessageContent(payload.encodedJSON() ?? "", for: conversationId)
            } catch {
                completion?(error)
                return
            }
            ref.updateData([
                "content": encryptedContent,
                "locationUpdatedAt": FieldValue.serverTimestamp()
            ]) { error in
                completion?(error)
            }
        }
    }

    // ✅ NUEVO: detener sesión de ubicación en vivo
    func stopLiveLocationMessage(
        conversationId: String,
        messageId: String,
        completion: ((Error?) -> Void)? = nil
    ) {
        let ref = db.messagingThread(conversationId)
            .messagingMessages
            .document(messageId)
        ref.updateData([
            "liveLocationStoppedAt": FieldValue.serverTimestamp()
        ]) { error in
            completion?(error)
        }
    }

    /// Estado real (servidor) de un mensaje de ubicación en vivo.
    struct LiveLocationStatus {
        let exists: Bool
        let senderId: String?
        /// `true` si ya no debe seguir publicándose (detenida, caducada o ya no es live).
        let isStopped: Bool
        let expiresAt: Date?
    }

    /// Lee desde Firestore el estado actual de una sesión de ubicación en vivo,
    /// para validar antes de reanudar tras reabrir la app.
    func fetchLiveLocationStatus(conversationId: String, messageId: String) async -> LiveLocationStatus? {
        let ref = db.messagingThread(conversationId)
            .messagingMessages
            .document(messageId)
        do {
            let snapshot = try await ref.getDocument()
            guard snapshot.exists, let data = snapshot.data() else {
                return LiveLocationStatus(exists: false, senderId: nil, isStopped: true, expiresAt: nil)
            }
            let senderId = data["senderId"] as? String
            let isLive = data["isLiveLocation"] as? Bool ?? false
            let stopped = data["liveLocationStoppedAt"] != nil
            let expiresAt = (data["liveLocationExpiresAt"] as? Timestamp)?.dateValue()
            return LiveLocationStatus(
                exists: true,
                senderId: senderId,
                isStopped: stopped || !isLive,
                expiresAt: expiresAt
            )
        } catch {
            // Error de red u otro: devolvemos nil para no decidir a ciegas.
            return nil
        }
    }
    
    func sendAudioMessage(
        conversationId: String,
        senderId: String,
        audioData: Data,
        duration: Double,
        waveform: [Float]? = nil,
        messageId: String? = nil,
        isVanishModeMessage: Bool = false,
        completion: @escaping (Result<EnhancedMessage, Error>) -> Void
    ) {
        let finalMessageId = messageId ?? UUID().uuidString

        if !NetworkMonitor.shared.isConnected {
            let pending = queueOfflineMediaMessage(
                conversationId: conversationId,
                senderId: senderId,
                type: .audio,
                mediaData: audioData,
                messageId: finalMessageId,
                fileName: "audio_\(finalMessageId).m4a",
                duration: duration,
                audioWaveform: waveform,
                mediaBatchId: nil,
                isVanishModeMessage: isVanishModeMessage,
                vanishExpiresAt: nil,
                replyTo: nil
            )
            completion(.success(pending))
            return
        }

        uploadMedia(data: audioData, type: .audio, conversationId: conversationId, messageId: finalMessageId) { [weak self] result in
            switch result {
            case .success(let uploadResult):
                // Mismo id que la subida: la ruta y el AAD del cifrado dependen de él.
                let message = EnhancedMessage(
                    id: finalMessageId,
                    conversationId: conversationId,
                    senderId: senderId,
                    type: .audio,
                    content: nil, // No text content to encrypt
                    mediaUrl: uploadResult.mediaUrl,
                    thumbnailUrl: uploadResult.thumbnailUrl,
                    mediaObjectPath: uploadResult.mediaObjectPath,
                    thumbnailObjectPath: uploadResult.thumbnailObjectPath,
                    mediaEncryption: uploadResult.mediaEncryption,
                    thumbnailEncryption: uploadResult.thumbnailEncryption,
                    duration: duration,
                    audioWaveform: waveform,
                    fileName: "audio_\(finalMessageId).m4a",
                    fileSize: Int64(audioData.count),
                    latitude: nil,
                    longitude: nil,
                    timestamp: Date(),
                    status: .sending,
                    isRead: false,
                    isDeleted: false,
                    deletedAt: nil,
                    editedAt: nil,
                    reactions: nil,
                    replyTo: nil,
                    expirationDate: nil,
                    isViewed: false,
                    isVanishModeMessage: isVanishModeMessage ? true : nil
                )

                self?.sendMessage(message, useServerTimestamp: true, completion: completion)

            case .failure(let error):
                Task { @MainActor in
                    // Igual que en media: un fallo de red encola el audio para reintentarlo.
                    if let self, ChatService.isTransientNetworkError(error),
                       !LocalPersistenceService.shared.hasPendingAction(id: finalMessageId) {
                        let pending = self.queueOfflineMediaMessage(
                            conversationId: conversationId,
                            senderId: senderId,
                            type: .audio,
                            mediaData: audioData,
                            messageId: finalMessageId,
                            fileName: "audio_\(finalMessageId).m4a",
                            duration: duration,
                            audioWaveform: waveform,
                            mediaBatchId: nil,
                            isVanishModeMessage: isVanishModeMessage,
                            vanishExpiresAt: nil,
                            replyTo: nil
                        )
                        completion(.success(pending))
                        return
                    }
                    completion(.failure(error))
                }
            }
        }
    }

    /// Errores de red recuperables (sin conexión, timeout, reintentos de Storage agotados).
    nonisolated static func isTransientNetworkError(_ error: Error) -> Bool {
        var current: NSError? = error as NSError
        while let nsError = current {
            if nsError.domain == NSURLErrorDomain { return nsError.code != NSURLErrorCancelled }
            // FIRStorageErrorCodeRetryLimitExceeded
            if nsError.domain == "FIRStorageErrorDomain", nsError.code == -13030 { return true }
            current = nsError.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return false
    }

    /// Persiste los bytes en el cache local y encola la acción para reenvío al reconectar.
    /// Devuelve el mensaje en `.pending` con el preview local para que la burbuja no se quede vacía.
    private func queueOfflineMediaMessage(
        conversationId: String,
        senderId: String,
        type: MessageType,
        mediaData: Data,
        messageId: String,
        fileName: String?,
        duration: Double?,
        audioWaveform: [Float]? = nil,
        mediaBatchId: String?,
        isVanishModeMessage: Bool,
        vanishExpiresAt: Date?,
        replyTo: String?,
        textOverlays: [StoryTextOverlayMetadata]? = nil, stickers: [StickerData]? = nil
    ) -> EnhancedMessage {
        let fileExtension = getFileExtension(for: type)
        let localURL = try? ChatCacheStore.writeDecryptedMedia(
            mediaData,
            conversationId: conversationId,
            messageId: messageId,
            purpose: .primary,
            fileExtension: fileExtension
        )

        let payload = MediaMessagePayload(
            conversationId: conversationId,
            senderId: senderId,
            messageId: messageId,
            typeRaw: type.rawValue,
            fileExtension: fileExtension,
            fileName: fileName,
            duration: duration,
            audioWaveform: audioWaveform,
            mediaBatchId: mediaBatchId,
            isVanishModeMessage: isVanishModeMessage,
            vanishExpiresAt: vanishExpiresAt,
            replyTo: replyTo,
            textOverlays: textOverlays, stickers: stickers
        )
        if let data = try? JSONEncoder().encode(payload) {
            let action = CachedAction(
                id: messageId,
                type: CachedAction.ActionType.mediaMessage.rawValue,
                payloadData: data
            )
            LocalPersistenceService.shared.saveAction(action)
        }

        return EnhancedMessage(
            id: messageId,
            conversationId: conversationId,
            senderId: senderId,
            type: type,
            mediaUrl: localURL?.absoluteString,
            duration: duration,
            audioWaveform: audioWaveform,
            fileName: fileName,
            fileSize: Int64(mediaData.count),
            timestamp: Date(),
            status: .pending,
            isRead: false,
            isDeleted: false,
            replyTo: replyTo,
            isViewed: false,
            mediaBatchId: mediaBatchId,
            textOverlays: textOverlays, stickers: stickers,
            isVanishModeMessage: isVanishModeMessage ? true : nil,
            vanishExpiresAt: vanishExpiresAt
        )
    }

    // MARK: - Core Send Message Method
    func sendMessage(_ message: EnhancedMessage, useServerTimestamp: Bool, completion: @escaping (Result<EnhancedMessage, Error>) -> Void) {
        nonisolated(unsafe) let message = message
        // ✅ OFFLINE SUPPORT: Si no hay conexión, persistir acción y retornar éxito optimista
        if !NetworkMonitor.shared.isConnected {
            let pendingMessage: EnhancedMessage = {
                let m = message
                m.status = .pending
                return m
            }()
            
            let payload = MessagePayload(
                message: pendingMessage,
                useServerTimestamp: useServerTimestamp
            )
            
            if let data = try? JSONEncoder().encode(payload) {
                let action = CachedAction(
                    id: message.id, // Usar el ID del mensaje para evitar duplicados
                    type: CachedAction.ActionType.message.rawValue,
                    payloadData: data
                )
                
                Task {
                    LocalPersistenceService.shared.saveAction(action)
                    completion(.success(pendingMessage)) // Éxito optimista
                }
                return
            }
        }
        
        let messageRef = db.messagingThread(message.conversationId)
            .messagingMessages
            .document(message.id)
        
        // Create message data that matches the EnhancedMessage structure
        var messageData: [String: Any] = [
            "id": message.id,
            "conversationId": message.conversationId,
            "senderId": message.senderId,
            "type": message.type.rawValue,
            "status": MessageStatus.sent.rawValue, // ✅ FORZAR ESTADO ENVIADO INICIALMENTE
            "isRead": message.isRead,
            "isDeleted": message.isDeleted,
            "isViewed": message.isViewed
        ]
        
        // ✅ Add optional fields (content is already encrypted if needed)
        if let content = message.content {
            if message.type == .chatNotice {
                messageData["content"] = content
            } else {
                messageData["content"] = content // Already encrypted for text messages
            }
        }
        if let mediaObjectPath = message.mediaObjectPath {
            messageData["mediaObjectPath"] = mediaObjectPath
        } else if let mediaUrl = message.mediaUrl {
            messageData["mediaUrl"] = mediaUrl
        }
        if let thumbnailObjectPath = message.thumbnailObjectPath {
            messageData["thumbnailObjectPath"] = thumbnailObjectPath
        } else if let thumbnailUrl = message.thumbnailUrl {
            messageData["thumbnailUrl"] = thumbnailUrl
        }
        if let mediaEncryption = message.mediaEncryption {
            messageData["mediaEncryption"] = mediaEncryption.firestoreData
        }
        if let thumbnailEncryption = message.thumbnailEncryption {
            messageData["thumbnailEncryption"] = thumbnailEncryption.firestoreData
        }
        if let duration = message.duration {
            messageData["duration"] = duration
        }
        if let waveform = message.audioWaveform, !waveform.isEmpty {
            messageData["audioWaveform"] = waveform.prefix(64).map(Double.init)
        }
        if let fileName = message.fileName {
            messageData["fileName"] = fileName
        }
        if let fileSize = message.fileSize {
            messageData["fileSize"] = fileSize
        }
        if let mediaWidth = message.mediaWidth {
            messageData["mediaWidth"] = mediaWidth
        }
        if let mediaHeight = message.mediaHeight {
            messageData["mediaHeight"] = mediaHeight
        }
        if let latitude = message.latitude {
            messageData["latitude"] = latitude // Coordinates are not encrypted
        }
        if let longitude = message.longitude {
            messageData["longitude"] = longitude
        }
        // ✅ NUEVO: Ubicación (fija + en vivo)
        if let locationName = message.locationName {
            messageData["locationName"] = locationName
        }
        if let locationAddress = message.locationAddress {
            messageData["locationAddress"] = locationAddress
        }
        if let isLiveLocation = message.isLiveLocation {
            messageData["isLiveLocation"] = isLiveLocation
        }
        if let liveLocationExpiresAt = message.liveLocationExpiresAt {
            messageData["liveLocationExpiresAt"] = Timestamp(date: liveLocationExpiresAt)
        }
        if let liveLocationDuration = message.liveLocationDuration {
            messageData["liveLocationDuration"] = liveLocationDuration
        }
        if let liveLocationSessionId = message.liveLocationSessionId {
            messageData["liveLocationSessionId"] = liveLocationSessionId
        }
        if let locationUpdatedAt = message.locationUpdatedAt {
            messageData["locationUpdatedAt"] = Timestamp(date: locationUpdatedAt)
        }
        if let replyTo = message.replyTo {
            messageData["replyTo"] = replyTo
        }
        if let expirationDate = message.expirationDate {
            messageData["expirationDate"] = Timestamp(date: expirationDate)
        }
        if let storyReplyData = message.storyReplyData {
            messageData["storyReplyData"] = storyReplyData
        }
        if let sharedMomentData = message.sharedMomentData {
            messageData["sharedMomentData"] = sharedMomentData
        }
        if let sharedStoryData = message.sharedStoryData {
            messageData["sharedStoryData"] = sharedStoryData
        }
        if let sharedProfileData = message.sharedProfileData {
            messageData["sharedProfileData"] = sharedProfileData
        }
        if let mediaBatchId = message.mediaBatchId {
            messageData["mediaBatchId"] = mediaBatchId
        }
        if message.isForwarded == true {
            messageData["isForwarded"] = true
        }
        if message.isVanishModeMessage == true {
            messageData["isVanishModeMessage"] = true
        }
        if let vanishExpiresAt = message.vanishExpiresAt {
            messageData["vanishExpiresAt"] = Timestamp(date: vanishExpiresAt)
        }
        if let starredBy = message.starredBy, !starredBy.isEmpty {
            messageData["starredBy"] = starredBy
        }
        if let mentioned = message.mentionedUserIds, !mentioned.isEmpty {
            messageData["mentionedUserIds"] = mentioned
        }
        
        // Set timestamp
        if useServerTimestamp {
            messageData["timestamp"] = FieldValue.serverTimestamp()
        } else {
            messageData["timestamp"] = Timestamp(date: message.timestamp)
        }
        
        // Write to Firestore
        let conversationId = message.conversationId
        let messageId = message.id
        let senderId = message.senderId
        let messageType = message.type

        // Anti-atasco: con red degradada, el ack de Firestore puede tardar minutos.
        // Pasado el plazo, el mensaje pasa a la cola offline (mismo doc id, reenvío
        // idempotente) y la UI muestra .pending en vez de un "enviando" eterno.
        let ackState = SendAckState()
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: Self.sendAckTimeoutNanos)
            guard !ackState.completed else { return }
            ackState.completed = true
            ackState.timedOut = true

            let pendingMessage: EnhancedMessage = {
                let m = message
                m.status = .pending
                return m
            }()
            if let data = try? JSONEncoder().encode(
                MessagePayload(message: pendingMessage, useServerTimestamp: useServerTimestamp)
            ) {
                LocalPersistenceService.shared.saveAction(
                    CachedAction(
                        id: messageId,
                        type: CachedAction.ActionType.message.rawValue,
                        payloadData: data
                    )
                )
            }
            // Solo el estado: `pendingMessage.content` es ciphertext y pisaría en la caché
            // el texto en claro que guardó el chat al enviar.
            LocalPersistenceService.shared.updateCachedMessageStatus(
                conversationId: conversationId,
                messageId: messageId,
                status: .pending
            )
            self?.updateLocalMessageStatus(conversationId: conversationId, messageId: messageId, status: .pending)
            completion(.success(pendingMessage))
        }

        persistChatMessage(messageRef, data: messageData) { [weak self] error in
            if ackState.timedOut {
                // El ack llegó tarde: la cola offline ya es dueña del reintento.
                // Si al final entró, retirar la acción para no re-escribir el doc
                // y completar lo que el envío normal habría hecho (preview del inbox).
                if error == nil {
                    Task { @MainActor in
                        self?.markOutgoingMessageConfirmed(conversationId: conversationId, messageId: messageId)
                        self?.updateConversation(
                            conversationId: conversationId,
                            lastMessage: self?.neutralConversationPreview(for: messageType) ?? MessageType.text.conversationPreview,
                            senderId: senderId,
                            messageType: messageType
                        ) { _ in }
                    }
                }
                return
            }
            ackState.completed = true

            if let error = error {
                // "failed" es solo estado local: el doc no existe en el servidor (o la
                // escritura fue rechazada), así que no se escribe nada en Firestore.
                Task { @MainActor in
                    self?.updateLocalMessageStatus(
                        conversationId: conversationId,
                        messageId: messageId,
                        status: .failed
                    )
                }
                completion(.failure(error))
                return
            }

            // Si el mensaje venía de la cola offline, ya no hay nada que reintentar.
            Task { @MainActor in
                LocalPersistenceService.shared.deleteAction(id: messageId)
            }

            // ✅ Update conversation with last message (decrypt for preview)
            Task { @MainActor in
                self?.updateConversation(
                    conversationId: conversationId,
                    lastMessage: self?.neutralConversationPreview(for: messageType) ?? MessageType.text.conversationPreview,
                    senderId: senderId,
                    messageType: messageType
                ) { updateError in
                    if updateError != nil {
                        // Silently handle error
                    }
                }
            }

            // El doc ya se escribió con status "sent"; no se reescribe aquí porque podría
            // pisar un delivered/read que el receptor haya marcado entretanto.

            let updatedMessage: EnhancedMessage = {
                let m = message
                m.status = .sent
                return m
            }()
            completion(.success(updatedMessage))
        }
    }

    /// Si el mensaje encolado ya existe en el servidor (p. ej. el SDK completó la
    /// escritura tras el timeout de ack), lo confirma en local y devuelve true para no
    /// reenviarlo: el reenvío usa setData sin merge y pisaría delivered/read.
    func confirmQueuedMessageIfAlreadyOnServer(conversationId: String, messageId: String) async -> Bool {
        let reference = db.messagingThread(conversationId).messagingMessages.document(messageId)
        guard let snapshot = try? await reference.getDocument(source: .server), snapshot.exists else {
            return false
        }
        markOutgoingMessageConfirmed(conversationId: conversationId, messageId: messageId)
        return true
    }

    /// El servidor tiene el mensaje: fuera de la cola y fuera del estado local FAILED/pending.
    func markOutgoingMessageConfirmed(conversationId: String, messageId: String) {
        LocalPersistenceService.shared.deleteAction(id: messageId)
        LocalPersistenceService.shared.promoteUnconfirmedCachedMessageToSent(
            conversationId: conversationId,
            messageId: messageId
        )
        updateLocalMessageStatus(conversationId: conversationId, messageId: messageId, status: .sent)
    }

    // MARK: - Message Actions with Encryption
    func editMessage(conversationId: String, messageId: String, newContent: String, completion: @escaping (Error?) -> Void) {
        
        // 🔐 Encrypt new content before updating (Async)
        Task {
            do {
                let encryptedContent = try await encryptMessageContent(newContent, for: conversationId)
                try await db.messagingThread(conversationId)
                    .messagingMessages
                    .document(messageId)
                    .updateData([
                        "content": encryptedContent,
                        "editedAt": FieldValue.serverTimestamp()
                    ])
                completion(nil)
            } catch {
                completion(error)
            }
        }
    }
    
    func deleteMessage(conversationId: String, messageId: String, completion: @escaping (Error?) -> Void) {
        db.messagingThread(conversationId)
            .messagingMessages
            .document(messageId)
            .updateData([
                "isDeleted": true,
                "deletedAt": FieldValue.serverTimestamp(),
                "content": FieldValue.delete(),
                "mediaUrl": FieldValue.delete()
            ]) { error in
                completion(error)
            }
    }
    
    func deleteMessageForMe(conversationId: String, messageId: String, userId: String, completion: @escaping (Error?) -> Void) {
        db.messagingThread(conversationId)
            .messagingMessages
            .document(messageId)
            .updateData([
                "deletedFor": FieldValue.arrayUnion([userId])
            ]) { error in
                completion(error)
            }
    }
    
    func deleteMessageWithCleanup(conversationId: String, messageId: String, completion: @escaping (Error?) -> Void) {
        
        db.messagingThread(conversationId)
            .messagingMessages
            .document(messageId)
            .getDocument { [weak self] snapshot, error in
                guard let self = self else { return }
                
                if let error = error {
                    completion(error)
                    return
                }
                
                guard let document = snapshot, document.exists else {
                    completion(NSError(domain: "ChatService", code: -1, userInfo: [NSLocalizedDescriptionKey: "Mensaje no encontrado"]))
                    return
                }
                
                let data = document.data() ?? [:]
                let mediaResources: [String] = [
                    data["mediaObjectPath"] as? String,
                    data["thumbnailObjectPath"] as? String,
                    data["mediaUrl"] as? String,
                    data["thumbnailUrl"] as? String
                ].compactMap { value -> String? in
                    guard let value, !value.isEmpty else { return nil }
                    return value
                }
                
                // Mark message as deleted first
                Firestore.firestore().messagingThread(conversationId)
                    .messagingMessages
                    .document(messageId)
                    .updateData([
                        "isDeleted": true,
                        "deletedAt": FieldValue.serverTimestamp(),
                        "content": FieldValue.delete(), // Remove encrypted content
                        "mediaUrl": FieldValue.delete(),
                        "thumbnailUrl": FieldValue.delete(),
                        "mediaObjectPath": FieldValue.delete(),
                        "thumbnailObjectPath": FieldValue.delete(),
                        "mediaEncryption": FieldValue.delete(),
                        "thumbnailEncryption": FieldValue.delete(),
                        "textOverlayLive": FieldValue.delete(),
                        "textOverlays": FieldValue.delete(),
                        "stickers": FieldValue.delete(),
                        "drawingData": FieldValue.delete()
                    ]) { updateError in
                        
                        if let updateError = updateError {
                            completion(updateError)
                            return
                        }
                        
                        
                        // Delete media file if exists
                        if !mediaResources.isEmpty {
                            self.deleteMediaFiles(urls: mediaResources) { _ in
                                completion(nil)
                            }
                        } else {
                            completion(nil)
                        }
                    }
            }
    }

    func addReaction(conversationId: String, messageId: String, emoji: String, userId: String, completion: @escaping (Error?) -> Void) {
        // ✅ Optimistic UI: Actualizar caché local en background (no bloquea el return)
        Task(priority: .background) { @MainActor in
            LocalPersistenceService.shared.toggleMessageReactionLocally(messageId: messageId, emoji: emoji, userId: userId)
        }

        let reactionRef = db.messagingThread(conversationId)
            .messagingMessages
            .document(messageId)
            .collection(GroupChatScope.reactions(conversationId))
            .document(userId)

        reactionRef.getDocument { snapshot, error in
            if let error {
                completion(error)
                return
            }

            let existingEmoji = snapshot?.data()?["emoji"] as? String
            if existingEmoji == emoji {
                reactionRef.delete(completion: completion)
                return
            }

            let payload: [String: Any] = [
                "conversationId": conversationId,
                "messageId": messageId,
                "userId": userId,
                "emoji": emoji,
                "timestamp": FieldValue.serverTimestamp()
            ]

            if snapshot?.exists == true {
                reactionRef.updateData([
                    "emoji": emoji,
                    "timestamp": FieldValue.serverTimestamp()
                ], completion: completion)
            } else {
                reactionRef.setData(payload, completion: completion)
            }
        }
    }

    func setLastMessageReaction(
        conversationId: String,
        messageId: String,
        emoji: String,
        byUserId: String,
        completion: @escaping (Error?) -> Void
    ) {
        let payload: [String: Any] = [
            "lastMessageReaction": [
                "messageId": messageId,
                "emoji": emoji,
                "byUserId": byUserId
            ]
        ]
        db.messagingThread(conversationId).updateData(payload, completion: completion)
    }

    func clearLastMessageReaction(conversationId: String, completion: @escaping (Error?) -> Void) {
        db.messagingThread(conversationId).updateData([
            "lastMessageReaction": FieldValue.delete()
        ], completion: completion)
    }

    // MARK: - User Permissions
    func canSendMessage(from senderId: String, to userId: String, completion: @escaping (Result<Bool, Error>) -> Void) {
        FirestoreService().fetchUserProfile(userId: userId) { result in
            switch result {
            case .success(let user):
                if user.blockedUsers.contains(senderId) {
                    completion(.success(false))
                    return
                }
                 FirestoreService().fetchUserProfile(userId: senderId) { result in
                    switch result {
                    case .success(let sender):
                        if sender.blockedUsers.contains(userId) {
                            completion(.success(false))
                            return
                        }
                        // ✅ FIX: No bloquear por horario (Active Hours solo para notificaciones)
                        completion(.success(true))
                    case .failure(let error):
                        completion(.failure(error))
                    }
                }
            case .failure(let error):
                completion(.failure(error))
            }
        }
    }

    // ✅ Mapa en memoria: conversationId -> fecha de corte temporal del usuario actual
    // Se pobla al cargar el listener de conversaciones y se consulta en handleMessagesSnapshot.
    private var conversationCutoffs: [String: Date] = [:]
    private var conversationJoinCutoffs: [String: Date] = [:]
    private var archivedConversationIds: Set<String> = []

    func isConversationArchived(_ conversationId: String, for userId: String) -> Bool {
        archivedConversationIds.contains(conversationId)
    }

    /// Punto de corte en memoria (fallback cuando el modelo `Conversation` no trae `lastDeletedAt`).
    func deletedAtCutoff(for conversationId: String) -> Date? {
        conversationCutoffs[conversationId]
    }

    func joinedAtCutoff(for conversationId: String) -> Date? {
        conversationJoinCutoffs[conversationId]
    }

    func rememberHistoryCutoffs(conversationId: String, deletedAt: Date?, joinedAt: Date?) {
        if let deletedAt {
            conversationCutoffs[conversationId] = deletedAt
        } else {
            conversationCutoffs.removeValue(forKey: conversationId)
        }
        if let joinedAt {
            conversationJoinCutoffs[conversationId] = joinedAt
        } else {
            conversationJoinCutoffs.removeValue(forKey: conversationId)
        }
    }

    func resolvedHistoryCutoff(conversationId: String, cutoffDate: Date? = nil) -> MessageHistoryCutoff? {
        MessageHistoryCutoff.combining(
            deletedAt: cutoffDate ?? conversationCutoffs[conversationId],
            joinedAt: conversationJoinCutoffs[conversationId]
        )
    }

    func deleteConversationsBetweenUsers(user1Id: String, user2Id: String, completion: @escaping (Error?) -> Void) {
        self.db.collection("conversations")
            .whereField("participants", arrayContains: user1Id)
            .getDocuments { snapshot, error in
                if let error = error {
                    completion(error)
                    return
                }

                guard let documents = snapshot?.documents else {
                    completion(nil)
                    return
                }

                let conversationsToMarkAsDeleted = documents.filter { doc in
                    if let participants = doc.data()["participants"] as? [String] {
                        return participants.contains(user2Id)
                    }
                    return false
                }

                let batch = Firestore.firestore().batch()
                let now = FieldValue.serverTimestamp()
                for doc in conversationsToMarkAsDeleted {
                    // Marcar conversación como eliminada para este usuario
                    // y guardar el punto de corte temporal (lastDeletedAt)
                    batch.updateData([
                        "deletedFor": FieldValue.arrayUnion([user1Id]),
                        "lastDeletedAt.\(user1Id)": now
                    ], forDocument: doc.reference)
                }

                batch.commit { error in
                    if error == nil {
                        for doc in conversationsToMarkAsDeleted {
                            self.refreshPagedDirectConversation(doc.documentID)
                        }
                    }
                    completion(error)
                }
            }
    }
    
    // ✅ NUEVA FUNCIÓN: Restaurar conversación eliminada (estilo nativo)
    func restoreConversation(conversationId: String, for userId: String, completion: @escaping (Error?) -> Void) {
        
        db.messagingThread(conversationId)
            .updateData([
                "deletedFor": FieldValue.arrayRemove([userId])
            ]) { error in
                if let error = error {
                    completion(error)
                } else {
                    self.refreshPagedDirectConversation(conversationId)
                    completion(nil)
                }
            }
    }
    
    // ✅ NUEVA FUNCIÓN: Marcar todos los mensajes como eliminados para un usuario
    private func markAllMessagesAsDeletedForUser(conversationId: String, userId: String, completion: ((Error?) -> Void)? = nil) {
        
        db.messagingThread(conversationId)
            .messagingMessages
            .getDocuments { snapshot, error in
                if let error = error {
                    completion?(error)
                    return
                }
                
                guard let documents = snapshot?.documents else {
                    completion?(nil)
                    return
                }
                
                guard !documents.isEmpty else {
                    completion?(nil)
                    return
                }

                let batch = Firestore.firestore().batch()
                for doc in documents {
                    batch.updateData([
                        "deletedFor": FieldValue.arrayUnion([userId])
                    ], forDocument: doc.reference)
                }
                
                batch.commit { error in
                    if let error = error {
                        completion?(error)
                    } else {
                        completion?(nil)
                    }
                }
            }
    }
    
    // ✅ NUEVAS FUNCIONES: Pin y Mute conversaciones
    func pinConversation(_ conversationId: String, for userId: String, completion: @escaping (Error?) -> Void) {
        
        db.messagingThread(conversationId)
            .updateData([
                "pinnedByUserIds": FieldValue.arrayUnion([userId]),
                "pinnedByTimestamps.\(userId)": FieldValue.serverTimestamp()
            ]) { error in
                if let error = error {
                    completion(error)
                } else {
                    self.refreshPagedDirectConversation(conversationId)
                    completion(nil)
                }
            }
    }
    
    func unpinConversation(_ conversationId: String, for userId: String, completion: @escaping (Error?) -> Void) {
        
        db.messagingThread(conversationId)
            .updateData([
                "pinnedByUserIds": FieldValue.arrayRemove([userId]),
                "pinnedByTimestamps.\(userId)": FieldValue.delete()
            ]) { error in
                if let error = error {
                    completion(error)
                } else {
                    self.refreshPagedDirectConversation(conversationId)
                    completion(nil)
                }
            }
    }
    
    func muteConversation(_ conversationId: String, for userId: String, until: Date? = nil, completion: @escaping (Error?) -> Void) {
        var data: [String: Any] = [
            "mutedByUserIds": FieldValue.arrayUnion([userId]),
            "mutedByTimestamps.\(userId)": FieldValue.serverTimestamp()
        ]
        if let until {
            data["mutedUntil.\(userId)"] = Timestamp(date: until)
        } else {
            data["mutedUntil.\(userId)"] = FieldValue.delete()
        }
        db.messagingThread(conversationId)
            .updateData(data) { error in
                if let error = error {
                    completion(error)
                } else {
                    self.refreshPagedDirectConversation(conversationId)
                    completion(nil)
                }
            }
    }
    
    func unmuteConversation(_ conversationId: String, for userId: String, completion: @escaping (Error?) -> Void) {
        
        db.messagingThread(conversationId)
            .updateData([
                "mutedByUserIds": FieldValue.arrayRemove([userId]),
                "mutedByTimestamps.\(userId)": FieldValue.delete(),
                "mutedUntil.\(userId)": FieldValue.delete()
            ]) { error in
                if let error = error {
                    completion(error)
                } else {
                    self.refreshPagedDirectConversation(conversationId)
                    completion(nil)
                }
            }
    }

    func archiveConversation(_ conversationId: String, for userId: String, completion: @escaping (Error?) -> Void) {
        db.messagingThread(conversationId)
            .updateData([
                "archivedByUserIds": FieldValue.arrayUnion([userId]),
                "archivedByTimestamps.\(userId)": FieldValue.serverTimestamp()
            ]) { error in
                if error == nil {
                    self.archivedConversationIds.insert(conversationId)
                    self.refreshPagedDirectConversation(conversationId)
                }
                completion(error)
            }
    }

    func unarchiveConversation(_ conversationId: String, for userId: String, completion: @escaping (Error?) -> Void) {
        db.messagingThread(conversationId)
            .updateData([
                "archivedByUserIds": FieldValue.arrayRemove([userId]),
                "archivedByTimestamps.\(userId)": FieldValue.delete()
            ]) { error in
                if error == nil {
                    self.archivedConversationIds.remove(conversationId)
                    self.refreshPagedDirectConversation(conversationId)
                }
                completion(error)
            }
    }
    
    func fetchDirectConversations(for userId: String, completion: @escaping (Result<[Conversation], Error>) -> Void) {
        // Evitar listeners de listas de conversación huérfanos (p. ej. cambio de cuenta)
        let staleConversationKeys = activeListeners.keys.filter { $0.hasPrefix("conversations_") && $0 != "conversations_\(userId)" }
        for key in staleConversationKeys {
            activeListeners[key]?.remove()
            activeListeners.removeValue(forKey: key)
        }
        
        let listenerKey = "conversations_\(userId)"
        activeListeners[listenerKey]?.remove()
        
        // Listener nuevo → páginas antiguas desde cero; se republican junto a la ventana viva.
        let paging = DirectInboxPaging(userId: userId)
        directInboxPaging = paging
        paging.publish = { [weak self, weak paging] in
            guard let self, let paging, paging.hasReceivedLive,
                  self.directInboxPaging === paging,
                  Auth.auth().currentUser?.uid == userId else { return }
            self.archivedConversationIds = paging.archivedIds
            completion(.success(paging.merged()))
        }

        var snapshotRevision = 0
        // Sin includeMetadataChanges: nada aquí depende de hasPendingWrites y cada cambio
        // de metadatos rehidrataba todo el inbox. Ventana viva de inboxConversationLimit;
        // las más antiguas llegan con loadMoreDirectConversations al final de la lista.
        let listener = db.collection("conversations")
            .whereField("participants", arrayContains: userId)
            .order(by: "timestamp", descending: true)
            .limit(to: Self.inboxConversationLimit)
            .addSnapshotListener { [weak self] snapshot, error in
                guard let self else { return }

                if let error = error {
                    if Auth.auth().currentUser == nil {
                        completion(.success([]))
                        return
                    }
                    completion(.failure(error))
                    return
                }

                guard let snapshot else { return }
                // Wait for server confirmation before accepting an empty cache snapshot.
                guard !snapshot.metadata.isFromCache || !snapshot.documents.isEmpty else { return }
                snapshotRevision += 1
                let currentRevision = snapshotRevision
                let documents = snapshot.documents
                let liveIds = Set(documents.map(\.documentID))
                let isWindowFull = documents.count >= Self.inboxConversationLimit

                // Con páginas antiguas cargadas, lo que sale por abajo de la ventana pasa a ellas.
                let pushedOut = paging.hasStartedPaging && isWindowFull
                    ? Self.documentsPushedOutOfInboxWindow(snapshot, liveIds: liveIds)
                    : []
                let rescued = pushedOut.isEmpty
                    ? []
                    : self.ingestDirectInboxDocuments(pushedOut, userId: userId).conversations
                paging.insertOlder(rescued, excluding: liveIds)

                let parsed = self.ingestDirectInboxDocuments(documents, userId: userId)
                let conversations = parsed.conversations
                self.archivedConversationIds = parsed.archivedIds.union(paging.olderArchivedIds.subtracting(liveIds))

                Task { [weak self] in
                    guard let self else {
                        completion(.success(conversations))
                        return
                    }

                    if !rescued.isEmpty {
                        paging.replaceOlderIfPresent(await self.hydrateConversationPreviews(rescued))
                    }
                    let hydratedConversations = await self.hydrateConversationPreviews(conversations)
                    guard currentRevision == snapshotRevision,
                          Auth.auth().currentUser?.uid == userId else { return }
                    paging.applyLiveWindow(
                        hydratedConversations,
                        liveIds: liveIds,
                        archivedIds: parsed.archivedIds,
                        lastDocument: documents.last,
                        isFull: isWindowFull
                    )
                    paging.publish?()
                }
            }
        
        activeListeners[listenerKey] = listener
    }

    /// Convierte documentos de `conversations` en filas del inbox con los mismos filtros para
    /// la ventana viva y las páginas antiguas: borradas para mí (salvo auto-restauración por
    /// mensaje nuevo tras `lastDeletedAt`), datos incompletos y archivadas. Actualiza cutoffs.
    func ingestDirectInboxDocuments(
        _ documents: [DocumentSnapshot],
        userId: String
    ) -> (conversations: [Conversation], archivedIds: Set<String>) {
        var conversations: [Conversation] = []
        var archivedIds: Set<String> = []

        // Conversaciones que necesitan auto-restauración (mensaje nuevo tras borrado)
        var toRestore: [DocumentReference] = []

        for doc in documents {
            guard let data = doc.data() else { continue }

            let deletedFor = data["deletedFor"] as? [String] ?? []
            let isDeletedForMe = deletedFor.contains(userId)

            // Leer lastDeletedAt para este usuario
            let lastDeletedAtMap = data["lastDeletedAt"] as? [String: Timestamp]
            let myDeletedAt = lastDeletedAtMap?[userId]?.dateValue()

            if isDeletedForMe {
                // Comparar el timestamp del último mensaje con el punto de corte
                if let lastMsgTimestamp = (data["timestamp"] as? Timestamp)?.dateValue(),
                   let cutoff = myDeletedAt,
                   lastMsgTimestamp > cutoff {
                    // Auto-restaurar silenciosamente: llegó un mensaje nuevo
                    toRestore.append(doc.reference)
                } else {
                    // Sigue borrada para este usuario
                    continue
                }
            }

            guard
                let participants = data["participants"] as? [String],
                let timestamp = (data["timestamp"] as? Timestamp)?.dateValue(),
                let readStatus = data["readStatus"] as? [String: Bool]
            else {
                continue
            }

            let otherParticipantId = participants.first { $0 != userId } ?? ""
            let encryptionVersion = data["encryptionVersion"] as? String
            let lastMessage = sanitizedConversationPreview(
                data["lastMessage"] as? String,
                encryptionVersion: encryptionVersion
            )

            // ✅ Intentar obtener datos del participantData (bidireccional)
            let otherParticipantUsername: String
            let otherParticipantProfileImagePath: String

            if let participantData = data["participantData"] as? [String: [String: Any]],
               let otherData = participantData[otherParticipantId] {
                // ✅ Usar datos bidireccionales
                otherParticipantUsername = otherData["username"] as? String ?? NSLocalizedString("messaging.user.default", comment: "Default user name")
                otherParticipantProfileImagePath = otherData["profileImagePath"] as? String ?? ""
            } else {
                // ✅ Fallback: usar datos del sistema anterior o cache
                if let cachedUser = UserCacheService.shared.getCachedUser(userId: otherParticipantId) {
                    otherParticipantUsername = cachedUser.username
                    otherParticipantProfileImagePath = cachedUser.profileImagePath ?? ""
                } else {
                    // Último fallback: datos almacenados del sistema anterior
                    otherParticipantUsername = data["otherParticipantUsername"] as? String ?? NSLocalizedString("messaging.user.default", comment: "Default user name")
                    otherParticipantProfileImagePath = data["otherParticipantProfileImagePath"] as? String ?? ""
                }
            }

            // ✅ Extraer campos de pin y mute
            let pinnedByUserIds = data["pinnedByUserIds"] as? [String] ?? []
            let legacyPinnedBy = data["pinnedBy"] as? String
            let legacyIsPinned = data["isPinned"] as? Bool ?? false
            let isPinned = pinnedByUserIds.contains(userId) || (legacyIsPinned && legacyPinnedBy == userId)
            let mutedByUserIds = data["mutedByUserIds"] as? [String] ?? []
            let legacyMutedBy = data["mutedBy"] as? String
            let legacyIsMuted = data["isMuted"] as? Bool ?? false
            let isMuted = mutedByUserIds.contains(userId) || (legacyIsMuted && legacyMutedBy == userId)
            let archivedByUserIds = data["archivedByUserIds"] as? [String] ?? []
            if archivedByUserIds.contains(userId) {
                archivedIds.insert(doc.documentID)
            }

            var conversation = Conversation(
                id: doc.documentID,
                participants: participants,
                lastMessage: lastMessage,
                timestamp: timestamp,
                readStatus: readStatus,
                otherParticipantId: otherParticipantId,
                otherParticipantUsername: otherParticipantUsername,
                otherParticipantProfileImagePath: otherParticipantProfileImagePath,
                isPinned: isPinned,
                pinnedByUserIds: pinnedByUserIds,
                pinnedBy: legacyPinnedBy,
                isMuted: isMuted,
                mutedByUserIds: mutedByUserIds,
                mutedUntil: (data["mutedUntil"] as? [String: Timestamp])?.mapValues { $0.dateValue() },
                mutedBy: legacyMutedBy,
                archivedByUserIds: archivedByUserIds,
                encryptionVersion: encryptionVersion,
                conversationKeyVersion: data["conversationKeyVersion"] as? Int
            )
            if let readReceiptPreferences = data["readReceiptPreferences"] as? [String: Bool] {
                conversation.readReceiptPreferences = readReceiptPreferences
            }
            if let forwardingPreferences = data["forwardingPreferences"] as? [String: Bool] {
                conversation.forwardingPreferences = forwardingPreferences
            }
            if let buzzPreferences = data["buzzPreferences"] as? [String: Bool] {
                conversation.buzzPreferences = buzzPreferences
            }
            // Hidratar lastDeletedAt desde Firestore
            if let rawMap = data["lastDeletedAt"] as? [String: Timestamp] {
                conversation.lastDeletedAt = rawMap.mapValues { $0.dateValue() }
            }
            if let rawMap = data["lastReadAt"] as? [String: Timestamp] {
                conversation.lastReadAt = rawMap.mapValues { $0.dateValue() }
            }
            conversation.lastMessageSenderId = data["lastMessageSenderId"] as? String
            if let rawType = data["lastMessageType"] as? String {
                conversation.lastMessageType = MessageType(rawValue: rawType)
            }
            if let rawMap = data["lastMessageSeenAt"] as? [String: Timestamp], !rawMap.isEmpty {
                conversation.lastMessageSeenAt = rawMap.mapValues { $0.dateValue() }
            }
            if let rawReaction = data["lastMessageReaction"] as? [String: String],
               let messageId = rawReaction["messageId"],
               let emoji = rawReaction["emoji"],
               let byUserId = rawReaction["byUserId"] {
                conversation.lastMessageReaction = ConversationLastMessageReaction(
                    messageId: messageId,
                    emoji: emoji,
                    byUserId: byUserId
                )
            }
            conversation.vanishModeActive = data["vanishModeActive"] as? Bool ?? false
            conversation.vanishModeEnabledBy = data["vanishModeEnabledBy"] as? String
            if let enabledAt = data["vanishModeEnabledAt"] as? Timestamp {
                conversation.vanishModeEnabledAt = enabledAt.dateValue()
            }
            conversation.vanishMessageTimer = data["vanishMessageTimer"] as? String
                ?? VanishMessageTimer.default.rawValue
            conversation.vanishSettingsNoticeMessageId = data["vanishSettingsNoticeMessageId"] as? String
            conversation.vanishDisabledNoticeMessageId = data["vanishDisabledNoticeMessageId"] as? String
            conversations.append(conversation)
        }

        // Actualizar mapa de cutoffs en memoria (para filtrar mensajes)
        for conversation in conversations {
            guard let convId = conversation.id else { continue }
            if let cutoff = conversation.deletedAtCutoff(for: userId) {
                conversationCutoffs[convId] = cutoff
            } else {
                conversationCutoffs.removeValue(forKey: convId)
            }
        }

        // Restaurar conversaciones auto-restauradas (sin batch para no acumular escrituras)
        for ref in toRestore {
            ref.updateData([
                "deletedFor": FieldValue.arrayRemove([userId])
            ])
        }

        conversations.sort { $0.timestamp > $1.timestamp }
        return (conversations, archivedIds)
    }

    /// Escucha cambios en preferencias de privacidad del chat (reenvío, zumbidos…).
    func listenToConversationForwardingPreferences(
        conversationId: String,
        replaceExisting: Bool = true,
        onChange: @escaping (
            _ forwarding: [String: Bool],
            _ buzz: [String: Bool],
            _ vanishModeActive: Bool,
            _ vanishMessageTimer: VanishMessageTimer,
            _ vanishSettingsNoticeMessageId: String?,
            _ vanishDisabledNoticeMessageId: String?
        ) -> Void
    ) {
        let listenerKey = "conversation_prefs_\(conversationId)"
        if !replaceExisting, activeListeners[listenerKey] != nil {
            return
        }
        let generation = beginListenerGeneration(for: listenerKey)
        activeListeners[listenerKey]?.remove()

        let listener = db.messagingThread(conversationId)
            .addSnapshotListener { [weak self] snapshot, error in
                guard self?.isCurrentListenerGeneration(generation, for: listenerKey) == true else { return }
                guard error == nil, let data = snapshot?.data() else { return }
                let forwarding = data["forwardingPreferences"] as? [String: Bool] ?? [:]
                let buzz = data["buzzPreferences"] as? [String: Bool] ?? [:]
                let vanishModeActive = data["vanishModeActive"] as? Bool ?? false
                let vanishMessageTimer = VanishMessageTimer(
                    storedValue: data["vanishMessageTimer"] as? String
                )
                let vanishSettingsNoticeMessageId = data["vanishSettingsNoticeMessageId"] as? String
                let vanishDisabledNoticeMessageId = data["vanishDisabledNoticeMessageId"] as? String
                onChange(
                    forwarding,
                    buzz,
                    vanishModeActive,
                    vanishMessageTimer,
                    vanishSettingsNoticeMessageId,
                    vanishDisabledNoticeMessageId
                )
            }

        activeListeners[listenerKey] = listener
    }

    // MARK: - Message Status
    func markMessagesAsRead(
        conversationId: String,
        messageIds: [String],
        readerId: String,
        marksLastMessageSeen: Bool = false,
        completion: @escaping (Error?) -> Void
    ) {
        guard !IncognitoModeService.isActiveSnapshot else {
            completion(nil)
            return
        }
        
        // ✅ Verificar configuración de privacidad antes de marcar como leído
        db.collection("users").document(readerId).getDocument { userSnapshot, userError in
            
            let userSettings = userSnapshot?.data()
            let globalEnabled = userSettings?["showReadReceipts"] as? Bool ?? true
            
            Firestore.firestore().messagingThread(conversationId).getDocument { convSnapshot, convError in
                let convData = convSnapshot?.data()
                let preferences = convData?["readReceiptPreferences"] as? [String: Bool] ?? [:]
                
                // Prioridad 1: Ajuste específico del chat para este usuario
                let finalEnabled: Bool
                if let chatPreference = preferences[readerId] {
                    finalEnabled = chatPreference
                } else {
                    // Prioridad 2: Fallback al ajuste global
                    finalEnabled = globalEnabled
                }
                
                let thread = Firestore.firestore().messagingThread(conversationId)
                var messageUpdate: [String: Any] = [
                    "readBy": FieldValue.arrayUnion([readerId])
                ]
                if finalEnabled {
                    messageUpdate["isRead"] = true
                    messageUpdate["status"] = MessageStatus.read.rawValue
                    messageUpdate["readAtBy.\(readerId)"] = FieldValue.serverTimestamp()
                }
                var conversationUpdate: [String: Any] = [
                    "readStatus.\(readerId)": true,
                    "lastReadAt.\(readerId)": FieldValue.serverTimestamp()
                ]
                if marksLastMessageSeen, finalEnabled {
                    conversationUpdate["lastMessageSeenAt.\(readerId)"] = FieldValue.serverTimestamp()
                }

                // Firestore admite 500 escrituras por batch: se trocea y el doc de la
                // conversación va en el último trozo, tras marcar todos los mensajes.
                var writes: [(DocumentReference, [String: Any])] = messageIds.map {
                    (thread.messagingMessages.document($0), messageUpdate)
                }
                writes.append((thread, conversationUpdate))
                let chunks = ChatService.chunked(writes, size: ChatService.maxBatchWrites)
                ChatService.commitReadChunks(chunks, index: 0, firstError: nil, completion: completion)
            }
        }
    }

    /// Confirma los trozos en orden. Si uno falla (p. ej. un mensaje borrado tumba el
    /// batch entero) se reintenta escritura a escritura para no perder el resto, y se
    /// devuelve el primer error en vez de ignorarlo.
    private nonisolated static func commitReadChunks(
        _ chunks: [[(DocumentReference, [String: Any])]],
        index: Int,
        firstError: Error?,
        completion: @escaping (Error?) -> Void
    ) {
        guard index < chunks.count else {
            completion(firstError)
            return
        }
        let chunk = chunks[index]
        let batch = Firestore.firestore().batch()
        for (ref, data) in chunk {
            batch.updateData(data, forDocument: ref)
        }
        batch.commit { error in
            guard let error else {
                commitReadChunks(chunks, index: index + 1, firstError: firstError, completion: completion)
                return
            }
            AppLog.error("markMessagesAsRead batch falló, reintento individual: \(error.localizedDescription)")
            let group = DispatchGroup()
            var individualError: Error?
            for (ref, data) in chunk {
                group.enter()
                ref.updateData(data) { itemError in
                    if let itemError, individualError == nil { individualError = itemError }
                    group.leave()
                }
            }
            group.notify(queue: .main) {
                commitReadChunks(
                    chunks,
                    index: index + 1,
                    firstError: firstError ?? individualError,
                    completion: completion
                )
            }
        }
    }

    func markConversationAsRead(conversationId: String, userId: String, completion: ((Error?) -> Void)? = nil) {
        db.messagingThread(conversationId)
            .updateData([
                "readStatus.\(userId)": true,
                "lastReadAt.\(userId)": FieldValue.serverTimestamp()
            ]) { error in
                completion?(error)
            }
    }
    
    // ✅ Función para marcar mensajes como entregados automáticamente
    func markMessagesAsDelivered(messages: [EnhancedMessage], conversationId: String, currentUserId: String) {
        let pendingIds = messages
            .filter {
                $0.senderId != currentUserId &&
                $0.status == .sent &&
                !$0.isRead
            }
            .map(\.id)
            .filter { !deliveredMarksInFlight.contains("\(conversationId)/\($0)") }
        guard !pendingIds.isEmpty else { return }

        // Un batch por snapshot (troceado al límite de Firestore) en vez de una escritura
        // por mensaje; evita además repetir el marcado mientras el anterior está en vuelo.
        let keys = pendingIds.map { "\(conversationId)/\($0)" }
        deliveredMarksInFlight.formUnion(keys)
        let thread = db.messagingThread(conversationId)
        for chunk in Self.chunked(pendingIds, size: Self.maxBatchWrites) {
            let batch = db.batch()
            for messageId in chunk {
                batch.updateData(
                    ["status": MessageStatus.delivered.rawValue],
                    forDocument: thread.messagingMessages.document(messageId)
                )
            }
            batch.commit { [weak self] error in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if error != nil {
                        // Un doc inválido tumba todo el batch: degradar a escrituras sueltas.
                        for messageId in chunk {
                            self.updateMessageStatus(
                                conversationId: conversationId,
                                messageId: messageId,
                                status: .delivered
                            ) { _ in }
                        }
                    }
                    for messageId in chunk {
                        self.deliveredMarksInFlight.remove("\(conversationId)/\(messageId)")
                    }
                }
            }
        }
    }

    /// Límite de escrituras por batch de Firestore (500) con margen.
    nonisolated static let maxBatchWrites = 450

    nonisolated static func chunked<T>(_ items: [T], size: Int) -> [[T]] {
        guard size > 0, !items.isEmpty else { return items.isEmpty ? [] : [items] }
        return stride(from: 0, to: items.count, by: size).map {
            Array(items[$0..<Swift.min($0 + size, items.count)])
        }
    }
    
    func markAllPendingMessagesAsDelivered() {
        guard let currentUserId = Auth.auth().currentUser?.uid else { return }
        
        // 1. Obtener las conversaciones del usuario (la bandeja ya las tiene en vivo)
        db.collection("conversations")
            .whereField("participants", arrayContains: currentUserId)
            .getDocuments { [weak self] snapshot, error in
                guard let self = self, let documents = snapshot?.documents else { return }
                
                // 2. Solo en las que tienen algo sin leer puede quedar un mensaje sin entregar
                let unread = documents.filter {
                    ($0.get("readStatus") as? [String: Bool])?[currentUserId] == false
                }
                for conversationDoc in unread {
                    let conversationId = conversationDoc.documentID
                    
                    Firestore.firestore().messagingThread(conversationId)
                        .messagingMessages
                        .whereField("senderId", isNotEqualTo: currentUserId)
                        .whereField("status", isEqualTo: MessageStatus.sent.rawValue)
                        .getDocuments { [weak self] messagesSnapshot, messagesError in
                            guard let messages = messagesSnapshot?.documents else { return }
                            
                            // 3. Marcar cada mensaje como entregado
                            for messageDoc in messages {
                                Task { @MainActor in
                                    self?.updateMessageStatus(
                                        conversationId: conversationId,
                                        messageId: messageDoc.documentID,
                                        status: .delivered
                                    ) { _ in }
                                }
                            }
                        }
                }
            }
    }
    
    // ✅ Marcar un mensaje específico como entregado cuando llega la notificación push
    func markMessageAsDeliveredFromNotification(conversationId: String, messageId: String, completion: ((Bool) -> Void)? = nil) {
        guard let currentUserId = Auth.auth().currentUser?.uid else { 
            completion?(false)
            return 
        }
        
        // Verificar que el mensaje no sea nuestro antes de marcar como entregado
        db.messagingThread(conversationId)
            .messagingMessages
            .document(messageId)
            .getDocument { [weak self] snapshot, error in
                guard let data = snapshot?.data(),
                      let senderId = data["senderId"] as? String,
                      senderId != currentUserId,
                      let status = data["status"] as? String,
                      status == MessageStatus.sent.rawValue
                else { 
                    completion?(false)
                    return 
                }
                
                Task { @MainActor in
                    self?.updateMessageStatus(
                        conversationId: conversationId,
                        messageId: messageId,
                        status: .delivered
                    ) { error in 
                        completion?(error == nil)
                    }
                }
            }
    }
    
    func updateMessageStatus(conversationId: String, messageId: String, status: MessageStatus, completion: @escaping (Error?) -> Void) {
        
        // ✅ Actualizar SOLO el status en Firestore (NO tocar timestamp para evitar reordenamiento)
        db.messagingThread(conversationId)
            .messagingMessages
            .document(messageId)
            .updateData([
                "status": status.rawValue
            ]) { error in
                completion(error)
            }
    }
    
    // ✅ NUEVA: Función para actualizar estado local inmediatamente
    func updateLocalMessageStatus(conversationId: String, messageId: String, status: MessageStatus) {
        
        // Notificar a los listeners locales sobre el cambio de estado
        NotificationCenter.default.post(
            name: NSNotification.Name("MessageStatusUpdated"),
            object: nil,
            userInfo: [
                "conversationId": conversationId,
                "messageId": messageId,
                "status": status.rawValue
            ]
        )
    }
    
    // ✅ Función para actualizar datos de usuario en todas sus conversaciones
    func updateUserDataInAllConversations(userId: String, newUserData: AppUser) {
        
        db.collection("conversations")
            .whereField("participants", arrayContains: userId)
            .getDocuments { snapshot, error in
                
                guard let documents = snapshot?.documents else { return }
                
                let batch = Firestore.firestore().batch()
                
                for doc in documents {
                    let conversationRef = doc.reference
                    batch.updateData([
                        "participantData.\(userId).username": newUserData.username,
                        "participantData.\(userId).profileImagePath": newUserData.profileImagePath ?? "",
                        "participantData.\(userId).lastUpdated": FieldValue.serverTimestamp()
                    ], forDocument: conversationRef)
                }
                
                batch.commit { _ in
                }
            }
    }
    
    // MARK: - Typing Indicators
    func startTyping(conversationId: String, userId: String) {
        let typingRef = db.messagingThread(conversationId)
            .collection("typing")
            .document(userId)
        
        let key = "\(conversationId)/\(userId)"
        let isFresh = activeTyping.map {
            $0.key == key && Date().timeIntervalSince($0.writtenAt) < typingRefreshInterval
        } ?? false
        if !isFresh {
            activeTyping = (key, Date())
            clearedTypingKeys.remove(key)
            typingRef.setData([
                "userId": userId,
                "timestamp": FieldValue.serverTimestamp()
            ])
        }
        
        typingTimer?.invalidate()
        typingTimer = Timer.scheduledTimer(withTimeInterval: typingTimeout, repeats: false) { [weak self] _ in
            Task { @MainActor in
                self?.stopTyping(conversationId: conversationId, userId: userId)
            }
        }
    }
    
    func stopTyping(conversationId: String, userId: String) {
        typingTimer?.invalidate()

        let key = "\(conversationId)/\(userId)"
        if activeTyping?.key == key { activeTyping = nil }
        guard clearedTypingKeys.insert(key).inserted else { return }
        
        let typingRef = db.messagingThread(conversationId)
            .collection("typing")
            .document(userId)
        
        typingRef.delete { error in
        }
    }
    
    func listenToTypingIndicators(conversationId: String) {
        let typingKey = "typing_\(conversationId)"
        activeListeners[typingKey]?.remove()
        
        let listener = db.messagingThread(conversationId)
            .collection("typing")
            .addSnapshotListener { [weak self] snapshot, error in
                if error != nil {
                    return
                }
                
                guard let snapshot = snapshot else {
                    return
                }
                
                let typingUserIds = Set(snapshot.documents.map { $0.documentID })
                
                DispatchQueue.main.async {
                    self?.typingUsers[conversationId] = typingUserIds
                }
            }
        
        activeListeners[typingKey] = listener
    }
    
    // MARK: - Conversation Management
    func updateConversation(
        conversationId: String,
        lastMessage: String,
        senderId: String,
        messageType: MessageType? = nil,
        completion: @escaping (Error?) -> Void
    ) {
        // Group metadata/unread state is committed atomically by sendGroupMessage.
        if GroupChatScope.isGroup(conversationId) { completion(nil); return }

        db.messagingThread(conversationId).getDocument { snapshot, error in
            if let error = error {
                completion(error)
                return
            }
            
            guard let doc = snapshot, doc.exists,
                  let participants = doc.data()?["participants"] as? [String] else {
                completion(
                    NSError(
                        domain: "",
                        code: -1,
                        userInfo: [NSLocalizedDescriptionKey: NSLocalizedString("messaging.error.conversationNotFound", comment: "Conversation not found")]
                    )
                )
                return
            }
            
            // ✅ Verificar si la conversación está eliminada y restaurarla para quien corresponda.
            // Si el remitente envía un mensaje, la conversación debe reaparecer también para él.
            let deletedFor = doc.data()?["deletedFor"] as? [String] ?? []
            let shouldRestoreSender = deletedFor.contains(senderId)
            
            var updateData: [String: Any] = [
                "lastMessage": lastMessage,
                "timestamp": FieldValue.serverTimestamp(),
                "readStatus.\(senderId)": true,
                "lastMessageSenderId": senderId,
                "lastMessageSeenAt": FieldValue.delete(),
                "lastMessageReaction": FieldValue.delete()
            ]
            if let messageType {
                updateData["lastMessageType"] = messageType.rawValue
            }
            
            // ✅ Restaurar sólo al remitente para respetar las reglas de deletedFor por usuario.
            if shouldRestoreSender {
                updateData["deletedFor"] = FieldValue.arrayRemove([senderId])
            }
            
            Firestore.firestore().messagingThread(conversationId).updateData(updateData) { error in
                completion(error)
            }
        }
    }

    func neutralConversationPreview(for type: MessageType) -> String {
        type.conversationPreview
    }

    private struct ConversationLatestSnapshot {
        let preview: String
        let timestamp: Date?
        let senderId: String?
        let messageType: MessageType?
        let viewOncePending: Bool
        /// Resultado provisional (p. ej. último mensaje no descifrable): no se memoriza.
        var isProvisional: Bool = false
    }

    /// Ventana viva del inbox directo; las más antiguas se paginan con
    /// `loadMoreDirectConversations` (ver ChatService+InboxPaging).
    nonisolated static let inboxConversationLimit = 200

    func hydrateConversationPreviews(_ conversations: [Conversation]) async -> [Conversation] {
        guard !conversations.isEmpty else { return [] }
        var hydratedConversations: [Conversation] = []
        hydratedConversations.reserveCapacity(conversations.count)

        for conversation in conversations {
            let snapshot = await cachedLatestConversationSnapshot(for: conversation)
            let resolvedTimestamp = resolvedConversationTimestamp(
                conversation: conversation,
                latestMessageTimestamp: snapshot.timestamp
            )
            let resolvedSenderId = resolvedLastMessageSenderId(
                conversation: conversation,
                latestMessageTimestamp: snapshot.timestamp,
                latestMessageSenderId: snapshot.senderId
            )
            var hydrated = Conversation(
                id: conversation.id,
                participants: conversation.participants,
                lastMessage: snapshot.preview,
                timestamp: resolvedTimestamp,
                readStatus: conversation.readStatus,
                otherParticipantId: conversation.otherParticipantId,
                otherParticipantUsername: conversation.otherParticipantUsername,
                otherParticipantProfileImagePath: conversation.otherParticipantProfileImagePath,
                isPinned: conversation.isPinned,
                pinnedByUserIds: conversation.pinnedByUserIds,
                pinnedBy: conversation.pinnedBy,
                isMuted: conversation.isMuted,
                mutedByUserIds: conversation.mutedByUserIds,
                mutedUntil: conversation.mutedUntil,
                mutedBy: conversation.mutedBy,
                archivedByUserIds: conversation.archivedByUserIds,
                encryptionVersion: conversation.encryptionVersion,
                conversationKeyVersion: conversation.conversationKeyVersion,
                wrappedKeys: conversation.wrappedKeys
            )
            hydrated.readReceiptPreferences = conversation.readReceiptPreferences
            hydrated.buzzPreferences = conversation.buzzPreferences
            hydrated.forwardingPreferences = conversation.forwardingPreferences
            hydrated.lastDeletedAt = conversation.lastDeletedAt
            hydrated.memberJoinedAt = conversation.memberJoinedAt
            hydrated.lastReadAt = conversation.lastReadAt
            hydrated.lastMessageSenderId = resolvedSenderId
            hydrated.lastMessageSeenAt = conversation.lastMessageSeenAt
            hydrated.lastMessageReaction = conversation.lastMessageReaction
            hydrated.lastMessageType = snapshot.messageType ?? conversation.lastMessageType
            hydrated.lastMessageViewOncePending = snapshot.viewOncePending
            hydrated.vanishModeActive = conversation.vanishModeActive
            hydrated.vanishModeEnabledBy = conversation.vanishModeEnabledBy
            hydrated.vanishModeEnabledAt = conversation.vanishModeEnabledAt
            hydrated.vanishMessageTimer = conversation.vanishMessageTimer
            hydrated.vanishSettingsNoticeMessageId = conversation.vanishSettingsNoticeMessageId
            hydrated.vanishDisabledNoticeMessageId = conversation.vanishDisabledNoticeMessageId
            hydratedConversations.append(hydrated)
        }

        return hydratedConversations
    }

    private func resolvedConversationTimestamp(
        conversation: Conversation,
        latestMessageTimestamp: Date?
    ) -> Date {
        var best = conversation.timestamp
        if let latestMessageTimestamp, latestMessageTimestamp > best {
            best = latestMessageTimestamp
        }
        if let conversationId = conversation.id,
           let localTimestamp = LocalPersistenceService.shared.lastMessageTimestamp(for: conversationId),
           localTimestamp > best {
            best = localTimestamp
        }
        return best
    }

    private func resolvedLastMessageSenderId(
        conversation: Conversation,
        latestMessageTimestamp: Date?,
        latestMessageSenderId: String?
    ) -> String? {
        if let latestMessageTimestamp, latestMessageTimestamp > conversation.timestamp {
            return latestMessageSenderId ?? conversation.lastMessageSenderId
        }
        return conversation.lastMessageSenderId ?? latestMessageSenderId
    }

    private func viewOncePendingInSnapshot(
        messageType: MessageType,
        messageSenderId: String?,
        messageData: [String: Any]
    ) -> Bool {
        guard messageType.isViewOnce,
              let currentUserId = Auth.auth().currentUser?.uid,
              let senderId = messageSenderId,
              senderId != currentUserId else {
            return false
        }
        let viewedBy = messageData["viewedBy"] as? [String] ?? []
        return !viewedBy.contains(currentUserId)
    }

    private func fallbackViewOncePending(for conversation: Conversation) -> Bool {
        guard let type = conversation.lastMessageType,
              type.isViewOnce,
              let currentUserId = Auth.auth().currentUser?.uid else {
            return false
        }
        guard conversation.lastMessageSenderId != currentUserId else { return false }
        return !(conversation.readStatus[currentUserId] ?? true)
    }

    private func makeConversationSnapshot(
        preview: String,
        timestamp: Date?,
        senderId: String?,
        messageType: MessageType?,
        messageData: [String: Any]? = nil,
        fallbackConversation: Conversation? = nil
    ) -> ConversationLatestSnapshot {
        let pending: Bool = {
            if let messageType, let messageData {
                return viewOncePendingInSnapshot(
                    messageType: messageType,
                    messageSenderId: senderId,
                    messageData: messageData
                )
            }
            if let fallbackConversation {
                return fallbackViewOncePending(for: fallbackConversation)
            }
            return false
        }()

        return ConversationLatestSnapshot(
            preview: preview,
            timestamp: timestamp,
            senderId: senderId,
            messageType: messageType,
            viewOncePending: pending
        )
    }

    /// Firma de los campos desnormalizados del doc que determinan la preview.
    private func conversationPreviewSignature(for conversation: Conversation, conversationId: String) -> String {
        let me = Auth.auth().currentUser?.uid ?? ""
        return [
            String(conversation.timestamp.timeIntervalSince1970),
            conversation.lastMessage ?? "",
            conversation.lastMessageSenderId ?? "",
            conversation.lastMessageType?.rawValue ?? "",
            String(conversation.readStatus[me] ?? true),
            String(conversation.vanishModeActive ?? false),
            String(ChatPreviewPrivacy.isUserPreviewEnabled(for: conversationId)),
            String(resolvedHistoryCutoff(conversationId: conversationId)?.exclusiveDate.timeIntervalSince1970 ?? 0)
        ].joined(separator: "|")
    }

    /// Tipos cuya preview es siempre neutra: basta con los campos del doc, sin leer
    /// ni descifrar el último mensaje.
    private static func usesNeutralPreviewFromDocument(_ type: MessageType) -> Bool {
        switch type {
        case .text, .chatNotice, .sharedStory, .ephemeral, .viewOnceImage, .viewOnceVideo:
            return false
        default:
            return true
        }
    }

    /// Solo consulta (y descifra) el último mensaje cuando cambian los campos
    /// desnormalizados del doc; si no, reutiliza la preview ya resuelta.
    private func cachedLatestConversationSnapshot(for conversation: Conversation) async -> ConversationLatestSnapshot {
        guard let conversationId = conversation.id else {
            return await resolveLatestConversationSnapshot(for: conversation)
        }
        let signature = conversationPreviewSignature(for: conversation, conversationId: conversationId)
        if let cached = conversationPreviewCache[conversationId], cached.signature == signature {
            return cached.snapshot
        }

        let snapshot: ConversationLatestSnapshot
        if let type = conversation.lastMessageType,
           Self.usesNeutralPreviewFromDocument(type),
           let lastMessage = conversation.lastMessage,
           !lastMessage.isEmpty {
            snapshot = makeConversationSnapshot(
                preview: neutralConversationPreview(for: type),
                timestamp: conversation.timestamp,
                senderId: conversation.lastMessageSenderId,
                messageType: type,
                fallbackConversation: conversation
            )
        } else {
            // Fallback: el doc no basta (texto cifrado, aviso, view-once…) → query de 5.
            snapshot = await resolveLatestConversationSnapshot(for: conversation)
        }

        if snapshot.isProvisional || snapshot.viewOncePending {
            conversationPreviewCache.removeValue(forKey: conversationId)
        } else {
            conversationPreviewCache[conversationId] = (signature, snapshot)
        }
        return snapshot
    }

    private func resolveLatestConversationSnapshot(for conversation: Conversation) async -> ConversationLatestSnapshot {
        guard let conversationId = conversation.id else {
            return makeConversationSnapshot(
                preview: conversation.lastMessage ?? "",
                timestamp: nil,
                senderId: nil,
                messageType: conversation.lastMessageType,
                fallbackConversation: conversation
            )
        }

        let previewEnabled = ChatPreviewPrivacy.isUserPreviewEnabled(for: conversationId)
        guard previewEnabled else {
            return makeConversationSnapshot(
                preview: conversation.lastMessage ?? "",
                timestamp: nil,
                senderId: nil,
                messageType: conversation.lastMessageType,
                fallbackConversation: conversation
            )
        }

        do {
            let snapshot = try await db.messagingThread(conversationId)
                .messagingMessages
                .applyingHistoryCutoff(resolvedHistoryCutoff(conversationId: conversationId))
                .order(by: "timestamp", descending: true)
                .limit(to: 5)
                .getDocuments()

            for document in snapshot.documents {
                let data = document.data()

                if data["isDeleted"] as? Bool == true {
                    continue
                }

                guard
                    let rawType = data["type"] as? String,
                    let messageType = MessageType(rawValue: rawType)
                else {
                    continue
                }

                let messageTimestamp = (data["timestamp"] as? Timestamp)?.dateValue()
                let messageSenderId = data["senderId"] as? String
                let isVanishMessage = ChatPreviewPrivacy.isVanishModeMessage(in: data)
                if !ChatPreviewPrivacy.shouldRevealPreview(
                    for: conversationId,
                    isVanishModeMessage: isVanishMessage
                ) {
                    return makeConversationSnapshot(
                        preview: neutralConversationPreview(for: messageType),
                        timestamp: messageTimestamp,
                        senderId: messageSenderId,
                        messageType: messageType,
                        messageData: data
                    )
                }

                if messageType == .text {
                    guard let encryptedContent = data["content"] as? String, !encryptedContent.isEmpty else {
                        continue
                    }

                    guard let decryptedContent = await decryptMessageContentIfPossible(encryptedContent, for: conversationId) else {
                        // Sin clave todavía: preview neutra, nunca el ciphertext.
                        var provisional = makeConversationSnapshot(
                            preview: neutralConversationPreview(for: messageType),
                            timestamp: messageTimestamp,
                            senderId: messageSenderId,
                            messageType: messageType,
                            messageData: data
                        )
                        provisional.isProvisional = true
                        conversationsWithUndecryptableMessages.insert(conversationId)
                        return provisional
                    }
                    let trimmedContent = decryptedContent.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmedContent.isEmpty {
                        return makeConversationSnapshot(
                            preview: trimmedContent,
                            timestamp: messageTimestamp,
                            senderId: messageSenderId,
                            messageType: messageType,
                            messageData: data
                        )
                    }
                    continue
                }

                if messageType == .chatNotice {
                    let noticeText = EnhancedMessage.chatNoticePreviewText(for: data["content"] as? String ?? "")
                    if !noticeText.isEmpty {
                        return makeConversationSnapshot(
                            preview: noticeText,
                            timestamp: messageTimestamp,
                            senderId: messageSenderId,
                            messageType: messageType,
                            messageData: data
                        )
                    }
                    continue
                }

                if messageType == .sharedStory {
                    let sharedData = data["sharedStoryData"] as? [String: String]
                    let currentUserId = Auth.auth().currentUser?.uid
                    let isOutgoing = messageSenderId == currentUserId
                    return makeConversationSnapshot(
                        preview: EnhancedMessage.sharedStoryConversationPreview(
                            from: sharedData,
                            isOutgoing: isOutgoing
                        ),
                        timestamp: messageTimestamp,
                        senderId: messageSenderId,
                        messageType: messageType,
                        messageData: data
                    )
                }

                return makeConversationSnapshot(
                    preview: neutralConversationPreview(for: messageType),
                    timestamp: messageTimestamp,
                    senderId: messageSenderId,
                    messageType: messageType,
                    messageData: data
                )
            }
        } catch {
            return makeConversationSnapshot(
                preview: conversation.lastMessage ?? "",
                timestamp: nil,
                senderId: nil,
                messageType: conversation.lastMessageType,
                fallbackConversation: conversation
            )
        }

        return makeConversationSnapshot(
            preview: conversation.lastMessage ?? "",
            timestamp: nil,
            senderId: nil,
            messageType: conversation.lastMessageType,
            fallbackConversation: conversation
        )
    }

    private func resolveLatestConversationPreview(for conversation: Conversation) async -> String {
        await resolveLatestConversationSnapshot(for: conversation).preview
    }
    
    func ensureEncryptionService() -> EncryptionService {
        return EncryptionService.shared
    }
    
    func preloadConversationKey(for conversationId: String) async {
        await encryptionService.preloadConversationKeys(for: [conversationId])
    }
    
    /// Nunca devuelve ciphertext: si no se puede descifrar, devuelve el aviso localizado.
    func decryptMessageContent(_ content: String, for conversationId: String) async -> String {
        await decryptMessageContentIfPossible(content, for: conversationId) ?? EnhancedMessage.undecryptablePlaceholder
    }

    /// nil si `content` es ciphertext que no se pudo abrir (texto legacy en claro se devuelve tal cual).
    func decryptMessageContentIfPossible(_ content: String, for conversationId: String) async -> String? {
        await encryptionService.decryptChatMessage(content, for: conversationId)
    }
    
    // Fail-closed: si el cifrado falla, el envío se aborta en lugar de escribir texto en claro.
    func encryptMessageContent(_ content: String, for conversationId: String) async throws -> String {
        try await encryptionService.encryptChatMessage(content, for: conversationId)
    }
    
}
