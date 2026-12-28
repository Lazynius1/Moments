import Foundation
import Combine
import FirebaseFirestore
import FirebaseAuth

@MainActor
final class GroupDirectory: ObservableObject {
    static let shared = GroupDirectory()
    @Published var groups: [String: GroupConversation] = [:]
    var userId: String?
    func replace(_ snapshots: [QueryDocumentSnapshot], userId: String) {
        self.userId = userId
        groups = Dictionary(uniqueKeysWithValues: snapshots.map { ($0.documentID, GroupConversation($0)) })
    }
}

@MainActor
final class GroupInboxMerge {
    var direct: [Conversation] = []
    var groups: [Conversation] = []
    var receivedDirect = false
    var receivedGroups = false
    let userId: String
    var completion: (Result<[Conversation], Error>) -> Void
    init(userId: String, completion: @escaping (Result<[Conversation], Error>) -> Void) {
        self.userId = userId
        self.completion = completion
    }
    /// Último inbox publicado, para pantallas que no son dueñas del listener (p. ej. «Enviar a…»):
    /// el `completion` es único y la bandeja de Mensajes lo reclama al arrancar.
    static let published = CurrentValueSubject<(userId: String, conversations: [Conversation])?, Never>(nil)

    func publish() {
        guard Auth.auth().currentUser?.uid == userId else { return }
        guard receivedDirect, receivedGroups else { return }
        let merged = (direct + groups).sorted { $0.timestamp > $1.timestamp }
        completion(.success(merged))
        Self.published.send((userId, merged))
    }
}

extension ChatService {
    func isListeningToInbox(for userId: String) -> Bool {
        activeListeners["group_conversations_\(userId)"] != nil
            && activeListeners["conversations_\(userId)"] != nil
    }

    func fetchConversations(for userId: String, completion: @escaping (Result<[Conversation], Error>) -> Void) {
        if isListeningToInbox(for: userId), let merge = inboxMerge, merge.userId == userId {
            merge.completion = completion
            merge.publish()
            return
        }

        let merge = GroupInboxMerge(userId: userId, completion: completion)
        inboxMerge = merge
        for key in activeListeners.keys.filter({ $0.hasPrefix("group_conversations_") }) { activeListeners.removeValue(forKey: key)?.remove() }
        let key = "group_conversations_\(userId)"
        var revision = 0
        activeListeners[key] = db.collection("groupConversations").whereField("participants", arrayContains: userId)
            // Sin includeMetadataChanges: solo interesan cambios de datos (ver fetchDirectConversations).
            .addSnapshotListener { [weak self] snapshot, error in
                Task { @MainActor in
                    guard let self, self.inboxMerge === merge, Auth.auth().currentUser?.uid == userId else { return }
                    guard let snapshot, error == nil else {
                        if let error { merge.completion(.failure(error)) }
                        return
                    }
                    // An empty disk snapshot is not confirmation that the inbox is empty.
                    guard !snapshot.metadata.isFromCache || !snapshot.documents.isEmpty else { return }
                    revision += 1; let currentRevision = revision
                    GroupDirectory.shared.replace(snapshot.documents, userId: userId)
                    let groups = snapshot.documents.compactMap { self.groupConversation($0, userId: userId) }
                    let hydrated = await self.hydrateConversationPreviews(groups)
                    guard currentRevision == revision, Auth.auth().currentUser?.uid == userId else { return }
                    merge.groups = hydrated
                    merge.receivedGroups = true
                    merge.publish()
                }
            }
        fetchDirectConversations(for: userId) { [weak self] result in
            guard let self, self.inboxMerge === merge, Auth.auth().currentUser?.uid == userId else { return }
            switch result {
            case .success(let conversations):
                merge.direct = conversations
                merge.receivedDirect = true
                merge.publish()
            case .failure(let error):
                merge.completion(.failure(error))
            }
        }
    }

    func groupConversation(_ doc: DocumentSnapshot, userId: String) -> Conversation? {
        guard GroupChatScope.isGroup(doc.documentID), let data = doc.data(),
              let participants = data["participants"] as? [String], participants.contains(userId) else { return nil }
        let date = (data["timestamp"] as? Timestamp)?.dateValue() ?? Date()
        let cutoffs = (data["lastDeletedAt"] as? [String: Timestamp] ?? [:]).mapValues { $0.dateValue() }
        let joinedAt = (data["memberJoinedAt"] as? [String: Timestamp] ?? [:]).mapValues { $0.dateValue() }
        if (data["deletedFor"] as? [String] ?? []).contains(userId), date <= (cutoffs[userId] ?? .distantFuture) { return nil }
        let keys = (data["wrappedKeys"] as? [String: [String: Any]] ?? [:]).compactMapValues(WrappedConversationKey.init(map:))
        var conversation = Conversation(id: doc.documentID, participants: participants, lastMessage: "", timestamp: date,
            readStatus: data["readStatus"] as? [String: Bool] ?? [:], otherParticipantId: doc.documentID,
            otherParticipantUsername: data["groupName"] as? String, otherParticipantProfileImagePath: data["groupImagePath"] as? String,
            pinnedByUserIds: data["pinnedByUserIds"] as? [String], mutedByUserIds: data["mutedByUserIds"] as? [String],
            mutedUntil: (data["mutedUntil"] as? [String: Timestamp])?.mapValues { $0.dateValue() },
            archivedByUserIds: data["archivedByUserIds"] as? [String], encryptionVersion: "3.0",
            conversationKeyVersion: data["conversationKeyVersion"] as? Int, wrappedKeys: keys)
        conversation.lastDeletedAt = cutoffs
        conversation.memberJoinedAt = joinedAt
        rememberHistoryCutoffs(conversationId: doc.documentID, deletedAt: cutoffs[userId], joinedAt: joinedAt[userId])
        conversation.lastReadAt = (data["lastReadAt"] as? [String: Timestamp] ?? [:]).mapValues { $0.dateValue() }
        conversation.lastMessageSeenAt = (data["lastMessageSeenAt"] as? [String: Timestamp] ?? [:]).mapValues { $0.dateValue() }
        conversation.lastMessageSenderId = data["lastMessageSenderId"] as? String
        conversation.lastMessageType = (data["lastMessageType"] as? String).flatMap(MessageType.init(rawValue:))
        conversation.forwardingPreferences = data["forwardingPreferences"] as? [String: Bool]
        conversation.readReceiptPreferences = data["readReceiptPreferences"] as? [String: Bool]
        conversation.vanishModeActive = false; conversation.buzzPreferences = Dictionary(participants.map { ($0, false) }, uniquingKeysWith: { first, _ in first })
        return conversation
    }
}
