import Foundation
import FirebaseFirestore
import FirebaseAuth

/// Inbox directo paginado: el listener vivo cubre las `inboxConversationLimit` conversaciones
/// más recientes y "cargar más" trae páginas antiguas con lecturas puntuales (misma consulta y
/// orden, `startAfter` del último documento cargado). La versión viva siempre gana.
@MainActor
final class DirectInboxPaging {
    let userId: String
    /// Conversaciones hidratadas de la ventana viva.
    private(set) var live: [Conversation] = []
    /// Ids crudos de la ventana viva, incluidas las filtradas (borradas para mí, mal formadas):
    /// una copia antigua de esas conversaciones nunca debe reaparecer.
    private(set) var liveIds: Set<String> = []
    private(set) var liveArchivedIds: Set<String> = []
    private(set) var liveLastDocument: DocumentSnapshot?
    private(set) var liveWindowIsFull = false
    private(set) var hasReceivedLive = false
    /// Conversaciones de páginas antiguas, por id.
    private(set) var older: [String: Conversation] = [:]
    var olderCursor: DocumentSnapshot?
    /// Se activa al pedir la primera página: desde entonces lo que sale por abajo de la
    /// ventana viva pasa a `older` (si no, quedaría en el hueco entre ventana y páginas).
    var hasStartedPaging = false
    var reachedEnd = false
    var isLoading = false
    /// Republica ventana viva + páginas antiguas por el completion del listener.
    var publish: (() -> Void)?

    init(userId: String) {
        self.userId = userId
    }

    var hasMore: Bool {
        hasReceivedLive && liveWindowIsFull && !reachedEnd
    }

    /// Archivadas de las páginas antiguas (sin las que ya están en la ventana viva).
    var olderArchivedIds: Set<String> {
        Set(older.compactMap { id, conversation in
            !liveIds.contains(id) && conversation.isArchived(for: userId) ? id : nil
        })
    }

    var archivedIds: Set<String> {
        liveArchivedIds.union(olderArchivedIds)
    }

    func merged() -> [Conversation] {
        let olderOnly = older.filter { !liveIds.contains($0.key) }.map(\.value)
        guard !olderOnly.isEmpty else { return live }
        return (live + olderOnly).sorted { $0.timestamp > $1.timestamp }
    }

    func applyLiveWindow(
        _ conversations: [Conversation],
        liveIds: Set<String>,
        archivedIds: Set<String>,
        lastDocument: DocumentSnapshot?,
        isFull: Bool
    ) {
        live = conversations
        self.liveIds = liveIds
        liveArchivedIds = archivedIds
        liveLastDocument = lastDocument
        liveWindowIsFull = isFull
        hasReceivedLive = true
        for id in liveIds {
            older.removeValue(forKey: id)
        }
    }

    func insertOlder(_ conversations: [Conversation], excluding excludedIds: Set<String>) {
        for conversation in conversations {
            guard let id = conversation.id, !id.isEmpty, !excludedIds.contains(id) else { continue }
            older[id] = conversation
        }
    }

    /// Sustituye solo las que siguen en `older` (p. ej. hidratación tardía de una rescatada).
    func replaceOlderIfPresent(_ conversations: [Conversation]) {
        for conversation in conversations {
            guard let id = conversation.id, older[id] != nil else { continue }
            older[id] = conversation
        }
    }

    func removeOlder(_ conversationId: String) {
        older.removeValue(forKey: conversationId)
    }

    func containsOlder(_ conversationId: String) -> Bool {
        older[conversationId] != nil
    }
}

extension ChatService {
    /// Conversaciones por página antigua del inbox directo.
    nonisolated static let inboxOlderPageSize = 30

    func directInboxHasMore(for userId: String) -> Bool {
        guard let paging = directInboxPaging, paging.userId == userId else { return false }
        return paging.hasMore
    }

    /// Trae la siguiente página antigua del inbox directo y la republica fusionada con la
    /// ventana viva. `completion(true)` si se añadió una página.
    func loadMoreDirectConversations(for userId: String, completion: @escaping (Bool) -> Void) {
        guard let paging = directInboxPaging, paging.userId == userId,
              paging.hasMore, !paging.isLoading,
              let cursor = paging.olderCursor ?? paging.liveLastDocument else {
            completion(false)
            return
        }
        paging.isLoading = true
        paging.hasStartedPaging = true
        let pageSize = Self.inboxOlderPageSize

        db.collection("conversations")
            .whereField("participants", arrayContains: userId)
            .order(by: "timestamp", descending: true)
            .start(afterDocument: cursor)
            .limit(to: pageSize)
            .getDocuments { [weak self] snapshot, error in
                guard let self, self.directInboxPaging === paging,
                      Auth.auth().currentUser?.uid == userId,
                      let snapshot, error == nil else {
                    paging.isLoading = false
                    completion(false)
                    return
                }

                let documents = snapshot.documents
                if let last = documents.last {
                    paging.olderCursor = last
                }
                if documents.count < pageSize {
                    paging.reachedEnd = true
                }
                let parsed = self.ingestDirectInboxDocuments(documents, userId: userId).conversations

                Task { [weak self] in
                    let hydrated = await self?.hydrateConversationPreviews(parsed) ?? parsed
                    paging.isLoading = false
                    guard let self, self.directInboxPaging === paging,
                          Auth.auth().currentUser?.uid == userId else {
                        completion(false)
                        return
                    }
                    paging.insertOlder(hydrated, excluding: paging.liveIds)
                    paging.publish?()
                    completion(true)
                }
            }
    }

    /// Las páginas antiguas son lecturas puntuales: tras fijar, silenciar, archivar o borrar
    /// una de ellas se relee su documento para que el siguiente snapshot vivo no la revierta.
    func refreshPagedDirectConversation(_ conversationId: String) {
        guard let paging = directInboxPaging, paging.containsOlder(conversationId) else { return }
        let userId = paging.userId

        db.collection("conversations").document(conversationId).getDocument { [weak self] snapshot, error in
            guard let self, self.directInboxPaging === paging,
                  Auth.auth().currentUser?.uid == userId,
                  error == nil, let snapshot else { return }

            let parsed = snapshot.exists
                ? self.ingestDirectInboxDocuments([snapshot], userId: userId).conversations
                : []
            guard let conversation = parsed.first,
                  conversation.participants.contains(userId) else {
                paging.removeOlder(conversationId)
                paging.publish?()
                return
            }

            Task { [weak self] in
                guard let self else { return }
                let hydrated = await self.hydrateConversationPreviews([conversation])
                guard self.directInboxPaging === paging else { return }
                paging.replaceOlderIfPresent(hydrated)
                paging.publish?()
            }
        }
    }

    /// Documentos que salieron por abajo de una ventana viva llena porque otra conversación
    /// subió. Un borrado real deja huecos por arriba del suelo y no se rescata.
    static func documentsPushedOutOfInboxWindow(
        _ snapshot: QuerySnapshot,
        liveIds: Set<String>
    ) -> [DocumentSnapshot] {
        guard let windowFloor = (snapshot.documents.last?.data()["timestamp"] as? Timestamp)?.dateValue() else {
            return []
        }
        return snapshot.documentChanges.compactMap { change in
            guard change.type == .removed,
                  !liveIds.contains(change.document.documentID),
                  let timestamp = (change.document.data()["timestamp"] as? Timestamp)?.dateValue(),
                  timestamp <= windowFloor else { return nil }
            return change.document
        }
    }
}
