import Foundation
import Combine
import FirebaseAuth

// MARK: - ViewModels y extensiones
class SettingsViewModel: ObservableObject {
    @Published var notificationPreferences: [String: Bool] = [:]
    private let firestoreService = FirestoreService()
    private let privacyService = PrivacyService()
    let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        // Clave interna: formato fijo, ajeno al idioma y calendario del usuario.
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "HH:mm"
        return formatter
    }()

    func fetchUserSettings(completion: @escaping (Result<AppUser, Error>) -> Void) {
        guard let userId = Auth.auth().currentUser?.uid else {
            completion(.failure(NSError(
                domain: "",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: NSLocalizedString("settings.error.notAuthenticated", comment: "Settings user not authenticated")]
            )))
            return
        }

        firestoreService.fetchUser(userId: userId) { result in
            switch result {
            case .success(let user):
                let defaultPreferences: [String: Bool] = [
                    NotificationType.like.rawValue: true,
                    NotificationType.newFollower.rawValue: true,
                    NotificationType.followRequest.rawValue: true,
                    NotificationType.mutualConnection.rawValue: true,
                    NotificationType.comment.rawValue: true,
                    NotificationType.storyReaction.rawValue: true,
                    "gentleReminders": true,
                    "commentsMutualsOnly": false,
                    "muteOldPostReactions": false
                ]
                self.notificationPreferences = defaultPreferences.merging(user.notificationPreferences ?? [:]) { _, persisted in persisted }
                completion(.success(user))
            case .failure(let error):
                completion(.failure(error))
            }
        }
    }
    func updatePrivacySettings(isPrivate: Bool? = nil, showMutuals: Bool? = nil, showFollowing: Bool? = nil, showFollowers: Bool? = nil) {
        guard let userId = Auth.auth().currentUser?.uid else { return }
        privacyService.updatePrivacySettings(
            userId: userId,
            isPrivate: isPrivate,
            showMutuals: showMutuals,
            showFollowing: showFollowing,
            showFollowers: showFollowers
        ) { _ in }
    }

    func updateReadReceiptsPrivacy(enabled: Bool) {
        guard let userId = Auth.auth().currentUser?.uid else { return }
        firestoreService.db.collection("users").document(userId).updateData([
            "showReadReceipts": enabled
        ]) { _ in }
    }

    func updateMessageRequestPolicy(_ policy: MessageRequestPolicy) {
        guard let userId = Auth.auth().currentUser?.uid else { return }
        firestoreService.db.collection("users").document(userId).updateData([
            "messageRequestPolicy": policy.rawValue
        ]) { _ in }
    }

    func updateGroupInvitePolicy(_ policy: GroupInvitePolicy) {
        guard let userId = Auth.auth().currentUser?.uid else { return }
        firestoreService.db.collection("users").document(userId).updateData([
            "groupInvitePolicy": policy.rawValue
        ]) { _ in }
    }

    func updateActiveHours(startTime: Date, endTime: Date, completion: ((Error?) -> Void)? = nil) {
        guard let userId = Auth.auth().currentUser?.uid else { return }
        let startHour = dateFormatter.string(from: startTime)
        let endHour = dateFormatter.string(from: endTime)
        firestoreService.updateActiveHours(userId: userId, startHour: startHour, endHour: endHour) { error in
            completion?(error)
        }
    }

    func clearActiveHours() {
        guard let userId = Auth.auth().currentUser?.uid else { return }
        firestoreService.clearActiveHours(userId: userId) { _ in }
    }

    func updateNotificationPreference(type: String, isEnabled: Bool) {
        guard let userId = Auth.auth().currentUser?.uid else { return }
        notificationPreferences[type] = isEnabled
        if type == "gentleReminders" {
            // El push de lanzamiento del resumen anual respeta este mismo interruptor.
            Task { @MainActor in
                YearRecapService.shared.setLaunchTopicEnabled(isEnabled)
            }
        }
        firestoreService.updateNotificationPreferences(userId: userId, preferences: notificationPreferences) { _ in }
    }
}

extension NotificationType {
    static var allCases: [NotificationType] {
        [.like, .newFollower, .followRequest, .mutualConnection, .comment, .storyReaction]
    }
}
