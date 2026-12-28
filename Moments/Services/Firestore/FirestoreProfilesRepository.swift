import FirebaseAuth
import FirebaseFirestore
import Foundation

extension FirestoreService {
    func createUser(
        userId: String,
        username: String,
        email: String,
        interests: [String],
        profileImagePath: String? = nil,
        birthDate: Date,
        privacyPolicyAccepted: Bool,
        countryCode: String = MomentsAgePolicy.currentCountryCode,
        privacyPolicyVersion: String = MomentsAgePolicy.privacyPolicyVersion,
        completion: @escaping (Error?) -> Void
    ) {
        guard privacyPolicyAccepted else {
            completion(NSError(
                domain: "",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: NSLocalizedString("auth.error.privacyPolicyRequired", comment: "Privacy policy required")]
            ))
            return
        }
        let normalizedCountryCode = countryCode.uppercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard normalizedCountryCode.count == 2 else {
            completion(NSError(domain: "RegistrationCompliance", code: 2, userInfo: [NSLocalizedDescriptionKey: "Invalid country code"]))
            return
        }
        guard MomentsAgePolicy.isEligibleForAccount(birthDate: birthDate, countryCode: normalizedCountryCode) else {
            completion(NSError(
                domain: "",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: NSLocalizedString("auth.error.minimumAgeRequired", comment: "Minimum age required")]
            ))
            return
        }

        let normalizedBirthDate = MomentsAgePolicy.normalizedBirthDate(birthDate)
        let newUser = AppUser(
            id: userId,
            username: username.lowercased(),
            email: email,
            interests: interests,
            isPlusSubscriber: false,
            profileImagePath: profileImagePath,
            bio: nil,
            blockedUsers: [],
            isPrivate: false,
            showMutuals: true,
            showFollowing: true,
            showFollowers: true,
            activeHoursStart: nil,
            activeHoursEnd: nil,
            notificationPreferences: [
                NotificationType.like.rawValue: true,
                NotificationType.newFollower.rawValue: true,
                NotificationType.followRequest.rawValue: true,
                NotificationType.mutualConnection.rawValue: true,
                NotificationType.comment.rawValue: true,
                NotificationType.storyReaction.rawValue: true,
                "gentleReminders": true,
                "commentsMutualsOnly": false,
                "muteOldPostReactions": false
            ],
            bestFriends: [],
            isActive: true,
            deactivatedAt: nil,
            deactivatedBy: nil,
            ownedBadges: [],
            plusSubscription: nil,
            primaryBadgeId: nil,
            showBadge: true,
            showPlusBadge: true,
            selectedProfileTheme: nil,
            isVerified: false,
            onlineStatus: .offline,
            lastSeen: nil,
            isOnline: false
        )

        do {
            let encoder = Firestore.Encoder()
            var userData = try encoder.encode(newUser)

            userData["createdAt"] = FieldValue.serverTimestamp()
            userData["updatedAt"] = FieldValue.serverTimestamp()
            userData["birthDate"] = Timestamp(date: normalizedBirthDate)
            userData["countryCode"] = normalizedCountryCode
            userData["privacyPolicyAccepted"] = true
            userData["privacyPolicyAcceptedAt"] = FieldValue.serverTimestamp()
            userData["privacyPolicyVersion"] = privacyPolicyVersion
            userData["isActive"] = true
            userData["isSuspended"] = false
            userData.removeValue(forKey: "deactivatedAt")
            userData.removeValue(forKey: "deactivatedBy")
            userData.removeValue(forKey: "reactivatedAt")
            userData.removeValue(forKey: "suspendedUntil")
            userData.removeValue(forKey: "suspensionReason")

            // El índice público de nombres no guarda el email (lo resuelve el servidor).
            let usernameData: [String: Any] = [
                "userId": userId,
                "createdAt": FieldValue.serverTimestamp(),
                "updatedAt": FieldValue.serverTimestamp()
            ]

            let batch = db.batch()
            let userRef = db.collection("users").document(userId)
            batch.setData(userData, forDocument: userRef)

            let usernameRef = db.collection("usernames").document(username.lowercased())
            batch.setData(usernameData, forDocument: usernameRef)

            batch.commit { error in
                if let error = error {
                    completion(error)
                } else {
                    self.verifyUserCreation(userId: userId) { _ in
                        completion(nil)
                    }
                }
            }
        } catch {
            completion(error)
        }
    }

    private func verifyUserCreation(userId: String, completion: @escaping (Bool) -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            self.db.collection("users").document(userId).getDocument { snapshot, error in
                if error != nil {
                    completion(false)
                    return
                }

                if snapshot?.exists == true {
                    completion(true)
                } else {
                    completion(false)
                }
            }
        }
    }

    func changeUsername(
        userId: String,
        oldUsername: String,
        newUsername: String,
        completion: @escaping (Result<Void, Error>) -> Void
    ) {
        let clean = newUsername.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        guard clean.count >= 3 && clean.count <= 30 else {
            completion(.failure(NSError(domain: "", code: 1, userInfo: [NSLocalizedDescriptionKey: NSLocalizedString("username.error.length", comment: "Username must be between 3 and 30 characters")])))
            return
        }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789_")
        guard clean.unicodeScalars.allSatisfy({ allowed.contains($0) }) else {
            completion(.failure(NSError(domain: "", code: 2, userInfo: [NSLocalizedDescriptionKey: NSLocalizedString("username.error.characters", comment: "Username can only contain letters, numbers, and underscores")])))
            return
        }
        guard clean != oldUsername.lowercased() else {
            completion(.failure(NSError(domain: "", code: 3, userInfo: [NSLocalizedDescriptionKey: NSLocalizedString("username.error.same", comment: "New username must be different from current")])))
            return
        }

        let userRef = db.collection("users").document(userId)
        let oldUsernameRef = db.collection("usernames").document(oldUsername.lowercased())
        let newUsernameRef = db.collection("usernames").document(clean)

        userRef.getDocument { [weak self] userSnap, error in
            guard let self = self else { return }
            if let error = error { completion(.failure(error)); return }
            let userData = userSnap?.data() ?? [:]

            if let ts = userData["lastUsernameChange"] as? Timestamp {
                let lastChange = ts.dateValue()
                let sixMonthsAgo = Calendar.current.date(byAdding: .month, value: -6, to: Date()) ?? Date()
                if lastChange > sixMonthsAgo {
                    let nextAvailable = Calendar.current.date(byAdding: .month, value: 6, to: lastChange) ?? Date()
                    let dateStr = MomentsFormat.smartDate(from: nextAvailable, context: .longDate)
                    completion(.failure(NSError(domain: "", code: 4, userInfo: [NSLocalizedDescriptionKey: String(format: NSLocalizedString("username.error.cooldown", comment: "Username can be changed on %@"), dateStr)])))
                    return
                }
            }

            newUsernameRef.getDocument { snap, error in
                if let error = error { completion(.failure(error)); return }
                if snap?.exists == true {
                    completion(.failure(NSError(domain: "", code: 5, userInfo: [NSLocalizedDescriptionKey: NSLocalizedString("username.error.taken", comment: "This username is already taken")])))
                    return
                }

                oldUsernameRef.getDocument { oldUsernameSnap, error in
                    if let error = error { completion(.failure(error)); return }

                    var newUsernameData = oldUsernameSnap?.data() ?? [:]
                    newUsernameData["userId"] = userId
                    newUsernameData["updatedAt"] = FieldValue.serverTimestamp()

                    // El índice público de nombres no guarda el email (lo resuelve el servidor).
                    newUsernameData.removeValue(forKey: "email")

                    if newUsernameData["createdAt"] == nil {
                        newUsernameData["createdAt"] = FieldValue.serverTimestamp()
                    }

                    let batch = self.db.batch()
                    batch.deleteDocument(oldUsernameRef)
                    batch.setData(newUsernameData, forDocument: newUsernameRef)
                    batch.updateData([
                        "username": clean,
                        "lastUsernameChange": FieldValue.serverTimestamp()
                    ], forDocument: userRef)

                    batch.commit { error in
                        if let error = error {
                            completion(.failure(error))
                        } else {
                            completion(.success(()))
                        }
                    }
                }
            }
        }
    }

    func fetchUser(userId: String, completion: @escaping (Result<AppUser, Error>) -> Void) {
        guard FirestoreID.isValid(userId) else {
            completion(.failure(NSError(domain: "", code: -1, userInfo: [NSLocalizedDescriptionKey: NSLocalizedString("errors.documentNotFound", comment: "Document not found")])))
            return
        }

        let source: FirestoreSource = NetworkMonitor.shared.isConnected ? .default : .cache
        let completion = overlayingOwnPrivateAccount(userId: userId, source: source, completion: completion)

        db.collection("users").document(userId).getDocument(source: source) { snapshot, error in
            if let error = error {
                completion(.failure(error))
                return
            }
            guard let document = snapshot, document.exists else {
                completion(.failure(NSError(domain: "", code: -1, userInfo: [NSLocalizedDescriptionKey: NSLocalizedString("errors.documentNotFound", comment: "Document not found")])))
                return
            }
            do {
                let user = try document.data(as: AppUser.self)
                completion(.success(user))
            } catch {
                if let data = document.data() {
                    self.attemptManualDecoding(data: data, documentId: document.documentID, completion: completion)
                } else {
                    completion(.failure(error))
                }
            }
        }
    }

    func fetchUserByUsername(_ username: String, completion: @escaping (Result<AppUser, Error>) -> Void) {
        let cleanUsername = username.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        db.collection("users")
            .whereField("username", isEqualTo: cleanUsername)
            .limit(to: 1)
            .getDocuments { snapshot, error in
                if let error = error {
                    completion(.failure(error))
                    return
                }

                guard let documents = snapshot?.documents, let document = documents.first else {
                    completion(.failure(NSError(domain: "", code: -1, userInfo: [NSLocalizedDescriptionKey: "Usuario no encontrado"])))
                    return
                }

                do {
                    let user = try document.data(as: AppUser.self)
                    completion(.success(user))
                } catch {
                    let data = document.data()
                    self.attemptManualDecoding(data: data, documentId: document.documentID, completion: completion)
                }
            }
    }

    private func attemptManualDecoding(
        data: [String: Any],
        documentId: String? = nil,
        completion: @escaping (Result<AppUser, Error>) -> Void
    ) {
        let rawId = (data["id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let id = rawId.isEmpty ? (documentId ?? "") : rawId
        let email = (data["email"] as? String) ?? ""
        guard !id.isEmpty else {
            completion(.failure(NSError(domain: "", code: -1, userInfo: [NSLocalizedDescriptionKey: "Campos obligatorios faltantes"])))
            return
        }
        let user = AppUser(
            id: id,
            username: (data["username"] as? String) ?? "usuario_desconocido",
            email: email,
            interests: (data["interests"] as? [String]) ?? [],
            isPlusSubscriber: (data["isPlusSubscriber"] as? Bool) ?? false,
            profileImagePath: data["profileImagePath"] as? String,
            bio: data["bio"] as? String,
            blockedUsers: (data["blockedUsers"] as? [String]) ?? [],
            isPrivate: (data["isPrivate"] as? Bool) ?? false,
            showMutuals: (data["showMutuals"] as? Bool) ?? true,
            showFollowing: (data["showFollowing"] as? Bool) ?? true,
            activeHoursStart: data["activeHoursStart"] as? String,
            activeHoursEnd: data["activeHoursEnd"] as? String,
            notificationPreferences: data["notificationPreferences"] as? [String: Bool],
            bestFriends: (data["bestFriends"] as? [String]) ?? [],
            isActive: (data["isActive"] as? Bool) ?? true,
            deactivatedAt: nil,
            deactivatedBy: data["deactivatedBy"] as? String,
            ownedBadges: [],
            plusSubscription: nil,
            primaryBadgeId: data["primaryBadgeId"] as? String,
            showBadge: (data["showBadge"] as? Bool) ?? true
        )

        completion(.success(user))
    }

    func fetchAvailableInterests(completion: @escaping (Result<[String], Error>) -> Void) {
        db.collection("interests").getDocuments { snapshot, error in
            if let error = error {
                completion(.failure(error))
                return
            }

            let interests = snapshot?.documents.compactMap { $0.data()["name"] as? String } ?? []
            completion(.success(interests))
        }
    }

    func fetchUserProfile(userId: String, completion: @escaping (Result<AppUser, Error>) -> Void) {
        let completion = overlayingOwnPrivateAccount(userId: userId, completion: completion)
        self.db.collection("users").document(userId).getDocument(source: .default, completion: { snapshot, error in
            if let error = error {
                completion(.failure(error))
                return
            }

            guard let document = snapshot, document.exists else {
                completion(.failure(NSError(domain: "", code: -1, userInfo: [NSLocalizedDescriptionKey: NSLocalizedString("errors.documentNotFound", comment: "Document not found")])))
                return
            }

            do {
                let user = try Self.decodeAppUser(from: document)
                completion(.success(user))
            } catch {
                if let data = document.data() {
                    self.attemptManualDecoding(data: data, documentId: document.documentID, completion: completion)
                } else {
                    completion(.failure(error))
                }
            }
        })
    }

    /// Une `fetchUserProfile` + `checkPublicProfileAvailability` en una sola lectura del mismo
    /// documento: ambas leían `users/{userId}` por separado para derivar cosas distintas del mismo
    /// snapshot.
    func fetchUserProfileWithAvailability(
        userId: String,
        completion: @escaping (Result<AppUser, Error>, PublicProfileAvailability) -> Void
    ) {
        let deliver = completion
        let merge = ownPrivateAccountMerger(userId: userId)
        let completion: (Result<AppUser, Error>, PublicProfileAvailability) -> Void = { result, availability in
            guard let merge else {
                deliver(result, availability)
                return
            }
            merge(result) { deliver($0, availability) }
        }
        db.collection("users").document(userId).getDocument(source: .default) { snapshot, error in
            if let error {
                completion(.failure(error), .available)
                return
            }

            guard let document = snapshot, document.exists, let data = document.data() else {
                completion(
                    .failure(NSError(domain: "", code: -1, userInfo: [NSLocalizedDescriptionKey: NSLocalizedString("errors.documentNotFound", comment: "Document not found")])),
                    .unavailable
                )
                return
            }

            let availability = Self.publicProfileAvailability(from: data)

            do {
                let user = try Self.decodeAppUser(from: document)
                completion(.success(user), availability)
            } catch {
                self.attemptManualDecoding(data: data, documentId: document.documentID) { result in
                    completion(result, availability)
                }
            }
        }
    }

    /// Si `userId` es la sesión actual, superpone `private/account` al resultado.
    private func overlayingOwnPrivateAccount(
        userId: String,
        source: FirestoreSource = .default,
        completion: @escaping (Result<AppUser, Error>) -> Void
    ) -> (Result<AppUser, Error>) -> Void {
        guard let merge = ownPrivateAccountMerger(userId: userId, source: source) else { return completion }
        return { result in merge(result, completion) }
    }

    /// Lee `private/account` en paralelo a la ficha pública (solo para la cuenta propia).
    /// Bloqueados y mejores amigos se unen con los públicos; si la lectura falla se mantiene lo público.
    private func ownPrivateAccountMerger(
        userId: String,
        source: FirestoreSource = .default
    ) -> ((Result<AppUser, Error>, @escaping (Result<AppUser, Error>) -> Void) -> Void)? {
        guard !userId.isEmpty, userId == Auth.auth().currentUser?.uid else { return nil }

        let group = DispatchGroup()
        var privateData: [String: Any]?
        group.enter()
        db.collection("users").document(userId).collection("private").document("account")
            .getDocument(source: source) { snapshot, _ in
                privateData = snapshot?.data()
                group.leave()
            }

        return { result, completion in
            group.notify(queue: .main) {
                guard case .success(let user) = result, let privateData else {
                    completion(result)
                    return
                }
                completion(.success(user.overlayingPrivateAccount(privateData)))
            }
        }
    }

    /// Asegura `id` = documentID cuando el doc no trae `id` (o viene vacío).
    private static func decodeAppUser(from document: DocumentSnapshot) throws -> AppUser {
        var payload = document.data() ?? [:]
        if (payload["id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false {
            payload["id"] = document.documentID
        }
        return try Firestore.Decoder().decode(AppUser.self, from: payload)
    }

    private static func publicProfileAvailability(from data: [String: Any]) -> PublicProfileAvailability {
        let isActive = data["isActive"] as? Bool ?? true
        guard isActive else { return .unavailable }

        let isSuspended = data["isSuspended"] as? Bool ?? false
        guard isSuspended else { return .available }

        if let suspendedUntil = data["suspendedUntil"] as? Timestamp,
           Date() > suspendedUntil.dateValue() {
            return .available
        }
        return .unavailable
    }

    func checkPublicProfileAvailability(userId: String, completion: @escaping (PublicProfileAvailability) -> Void) {
        db.collection("users").document(userId).getDocument(source: .default) { snapshot, error in
            if error != nil {
                completion(.available)
                return
            }

            guard let document = snapshot, document.exists, let data = document.data() else {
                completion(.unavailable)
                return
            }

            let isActive = data["isActive"] as? Bool ?? true
            guard isActive else {
                completion(.unavailable)
                return
            }

            let isSuspended = data["isSuspended"] as? Bool ?? false
            guard isSuspended else {
                completion(.available)
                return
            }

            if let suspendedUntil = data["suspendedUntil"] as? Timestamp,
               Date() > suspendedUntil.dateValue() {
                completion(.available)
            } else {
                completion(.unavailable)
            }
        }
    }

    func fetchMutuals(userId: String, completion: @escaping (Result<[AppUser], Error>) -> Void) {
        db.collection("users").document(userId).collection("mutuals")
            .order(by: "timestamp", descending: true)
            .limit(to: 1000)
            .getDocuments { [weak self] snapshot, error in
                guard let self else { return }

                if let error {
                    completion(.failure(error))
                    return
                }

                let userIds = snapshot?.documents.compactMap { doc -> String? in
                    let data = doc.data()
                    return data["userId"] as? String ?? doc.documentID
                } ?? []

                if userIds.isEmpty {
                    completion(.success([]))
                    return
                }

                self.fetchUsersByIdsClean(userIds: userIds) { result in
                    if case .success(let users) = result {
                        LocalPersistenceService.shared.saveMutuals(userId: userId, mutuals: users)
                    }
                    completion(result)
                }
            }
    }

    func fetchMutualsWithTimestamps(userId: String) async throws -> [(user: AppUser, timestamp: Date)] {
        let snapshot = try await db.collection("users").document(userId).collection("mutuals")
            .order(by: "timestamp", descending: true)
            .limit(to: 100)
            .getDocuments()

        let mutualData = snapshot.documents.compactMap { doc -> (id: String, timestamp: Date)? in
            let data = doc.data()
            guard let id = data["userId"] as? String,
                  let timestamp = (data["timestamp"] as? Timestamp)?.dateValue() else { return nil }
            return (id, timestamp)
        }

        if mutualData.isEmpty { return [] }

        let users = try await fetchUsersAsync(userIds: mutualData.map(\.id))
        let userDict = Dictionary(users.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        return mutualData.compactMap { item in
            guard let user = userDict[item.id] else { return nil }
            return (user, item.timestamp)
        }
    }
    func updateProfilePicture(userId: String, profileImagePath: String, completion: @escaping (Error?) -> Void) {
        self.db.collection("users").document(userId).updateData([
            "profileImagePath": profileImagePath
        ]) { error in
            if error != nil {
                // Handle error silently
            } else {
                // Success
            }
            completion(error)
        }
    }

    func removeProfilePicture(userId: String, completion: @escaping (Error?) -> Void) {
        self.db.collection("users").document(userId).updateData([
            "profileImagePath": FieldValue.delete()
        ]) { error in
            completion(error)
        }
    }
}

private extension AppUser {
    /// Copia con bloqueados, mejores amigos y email de `private/account` (listas en unión con las públicas).
    func overlayingPrivateAccount(_ data: [String: Any]) -> AppUser {
        let privateBlocked = ((data["blockedUsers"] as? [String]) ?? []).filter { !$0.isEmpty }
        let privateBestFriends = ((data["bestFriends"] as? [String]) ?? []).filter { !$0.isEmpty }
        let privateEmail = (data["email"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        func union(_ base: [String], _ extra: [String]) -> [String] {
            var seen = Set(base)
            return base + extra.filter { seen.insert($0).inserted }
        }

        return AppUser(
            id: id,
            username: username,
            email: privateEmail.isEmpty ? email : privateEmail,
            interests: interests,
            isPlusSubscriber: isPlusSubscriber,
            profileImagePath: profileImagePath,
            bio: bio,
            blockedUsers: union(blockedUsers, privateBlocked),
            isPrivate: isPrivate,
            showMutuals: showMutuals,
            showFollowing: showFollowing,
            showFollowers: showFollowers,
            activeHoursStart: activeHoursStart,
            activeHoursEnd: activeHoursEnd,
            notificationPreferences: notificationPreferences,
            bestFriends: union(bestFriends, privateBestFriends),
            websiteUrl: websiteUrl,
            profileNote: profileNote,
            followersCount: followersCount,
            followingCount: followingCount,
            momentsCount: momentsCount,
            mutualsCount: mutualsCount,
            profileVisitorsCount: profileVisitorsCount,
            isActive: isActive,
            deactivatedAt: deactivatedAt,
            deactivatedBy: deactivatedBy,
            ownedBadges: ownedBadges,
            plusSubscription: plusSubscription,
            primaryBadgeId: primaryBadgeId,
            showBadge: showBadge,
            showPlusBadge: showPlusBadge,
            selectedProfileTheme: selectedProfileTheme,
            isVerified: isVerified,
            onlineStatus: onlineStatus,
            lastSeen: lastSeen,
            isOnline: isOnline,
            showReadReceipts: showReadReceipts,
            messageRequestPolicy: messageRequestPolicy,
            lastUsernameChange: lastUsernameChange
        )
    }
}
