import WidgetKit
import FirebaseAuth
@preconcurrency import FirebaseFirestore
import FirebaseStorage
import FirebaseFunctions
import Combine
import Foundation
import UIKit
import AuthenticationServices
import CryptoKit

@MainActor
class AuthService: ObservableObject {
    @Published var isLoggedIn: Bool = false
    @Published var currentUser: AppUser?
    @Published var currentFirebaseUser: User?
    @Published var isAccountDeactivated: Bool = false
    @Published var deactivatedUserData: AppUser? = nil
    @Published var isVerifyingAccount: Bool = false
    @Published var authState: AuthState = .loading

    // ✅ NUEVO: Flag público para controlar el flujo de registro (observado por las vistas)
    @Published var isRegistering: Bool = false
    @Published var resumingOnboardingContext: OnboardingDraftContext = .apple
    @Published var isResumingOnboarding: Bool = false

    // ✅ NUEVO: Para Sign in with Apple
    @Published var currentNonce: String?
    var pendingAppleRegistrationEmail: String?

    // ✅ NUEVO: Verificar si Apple está vinculado
    var isAppleLinked: Bool {
        return currentFirebaseUser?.providerData.contains { $0.providerID == "apple.com" } ?? false
    }

    private var linkedProviderIDs: [String] {
        (Auth.auth().currentUser ?? currentFirebaseUser)?
            .providerData
            .map(\.providerID) ?? []
    }

    var isPasswordLinked: Bool {
        linkedProviderIDs.contains("password")
    }

    var canUnlinkApple: Bool {
        isAppleLinked && isPasswordLinked
    }

    var isAppleOnlyAccess: Bool {
        isAppleLinked && !isPasswordLinked
    }

    enum BackupEmailStatus {
        case missing
        case appleRelay
        case usable
    }

    static func isApplePrivateRelayEmail(_ email: String) -> Bool {
        email.range(
            of: "@privaterelay\\.appleid\\.com$",
            options: [.regularExpression, .caseInsensitive]
        ) != nil
    }

    static func isValidEmail(_ email: String) -> Bool {
        let emailRegex = "^[A-Z0-9a-z._%+-]+@[A-Za-z0-9.-]+\\.[A-Za-z]{2,64}$"
        return NSPredicate(format: "SELF MATCHES %@", emailRegex)
            .evaluate(with: email.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// Idioma de la app para los correos de cuenta (la plantilla se elige en la Cloud Function).
    static var accountEmailLocale: String {
        Bundle.main.preferredLocalizations.first ?? "en"
    }

    /// Email de verificación con la plantilla propia (Cloud Function `sendAccountEmail`).
    /// Si la función falla, se envía el correo estándar de Firebase Auth para no dejar al usuario sin él.
    static func sendVerificationEmail(to user: User, name: String? = nil) {
        var payload: [String: Any] = ["kind": "verify", "locale": accountEmailLocale]
        if let name, !name.isEmpty { payload["name"] = name }
        Functions.functions(region: "europe-southwest1")
            .httpsCallable("sendAccountEmail")
            .call(payload) { _, error in
                if error != nil { user.sendEmailVerification { _ in } }
            }
    }

    /// ¿Hay ya una cuenta con este correo? Lo responde la Cloud Function
    /// `checkEmailAvailable` (Firebase Auth). Permite avisar en el propio paso del
    /// correo en vez de dejar que el registro falle al final, al pulsar "crear cuenta".
    static func isEmailAlreadyRegistered(_ email: String) async -> Bool {
        let clean = email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return false }
        do {
            let result = try await Functions.functions(region: "europe-southwest1")
                .httpsCallable("checkEmailAvailable")
                .call(["email": clean])
            if let available = (result.data as? [String: Any])?["available"] as? Bool {
                return !available
            }
        } catch {
            // Función sin desplegar o caída: respaldo con el índice `usernames` mientras
            // admita consultas. Si también falla, no bloquear el alta: ya lo resuelve
            // `register(...)` con su recuperación de conflicto.
        }
        do {
            let snapshot = try await Firestore.firestore()
                .collection("usernames")
                .whereField("email", isEqualTo: clean)
                .limit(to: 1)
                .getDocuments()
            return !snapshot.documents.isEmpty
        } catch {
            return false
        }
    }

    var backupEmailStatus: BackupEmailStatus {
        guard let email = currentFirebaseUser?.email?.trimmingCharacters(in: .whitespacesAndNewlines),
              !email.isEmpty else {
            return .missing
        }
        if Self.isApplePrivateRelayEmail(email) {
            return .appleRelay
        }
        return .usable
    }

    var requiresBackupEmailSetup: Bool {
        backupEmailStatus != .usable
    }

    // ✅ NUEVO: Queue serial para thread safety
    private let authQueue = DispatchQueue(label: "com.moments.auth", qos: .userInteractive)

    // ✅ Estado serializado por authQueue (legible desde callbacks de Firebase)
    private nonisolated(unsafe) var _registrationState: RegistrationState = .idle
    private nonisolated(unsafe) var _isAuthProcessingEnabled: Bool = true

    enum RegistrationState: Sendable {
        case idle
        case registering
        case completing
    }

    enum RegistrationRecoveryCode {
        static let accountAlreadyComplete = 9_001
    }

    private enum RegistrationSessionResolution {
        case suspended
        case accountComplete(AppUser)
        case deactivated(AppUser)
        case incompleteProfile
    }

    private enum CachedAccountDecision: String, Codable {
        case allowed
        case deactivated
        case suspended
    }

    private struct CachedAccountStatus: Codable {
        let userId: String
        let decision: CachedAccountDecision
        let reason: String?
        let expiresAt: Date?
        let verifiedAt: Date

        var isExpiredSuspension: Bool {
            guard decision == .suspended, let expiresAt else { return false }
            return Date() > expiresAt
        }
    }

    var isInRegistrationProcess: Bool {
        return authQueue.sync {
            return _registrationState != .idle
        }
    }

    private func cachedAccountStatusKey(userId: String) -> String {
        "accountStatus_\(userId)"
    }

    private func loadCachedAccountStatus(userId: String) -> CachedAccountStatus? {
        guard let data = UserDefaults.standard.data(forKey: cachedAccountStatusKey(userId: userId)) else {
            return nil
        }

        return try? JSONDecoder().decode(CachedAccountStatus.self, from: data)
    }

    private func saveCachedAccountStatus(
        userId: String,
        decision: CachedAccountDecision,
        reason: String? = nil,
        expiresAt: Date? = nil
    ) {
        let status = CachedAccountStatus(
            userId: userId,
            decision: decision,
            reason: reason,
            expiresAt: expiresAt,
            verifiedAt: Date()
        )

        guard let data = try? JSONEncoder().encode(status) else { return }
        UserDefaults.standard.set(data, forKey: cachedAccountStatusKey(userId: userId))
    }

    // ✅ NUEVO: Transition Lock para evitar que el listener interfiera durante handovers críticos
    private nonisolated(unsafe) var _transitionLock: Bool = false

    var isTransitionLocked: Bool {
        return authQueue.sync {
            return _transitionLock
        }
    }

    // ✅ NOEL: No declarar handle aquí para evitar aislamiento en deinit
    // private var authStateHandle: AuthStateDidChangeListenerHandle?
    private let db = Firestore.firestore()
    private let storage = FirebaseStorage.Storage.storage().reference()
    private let firestoreService = FirestoreService()
    private var lastChatScopedUserId: String?

    // ✅ NUEVO: Clase para manejar los listeners de forma no aislada (necesario para deinit)
    private final class CleanupHolder {
        var suspensionRegistration: ListenerRegistration?
        var authHandle: AuthStateDidChangeListenerHandle?

        func removeAll() {
            suspensionRegistration?.remove()
            suspensionRegistration = nil
            if let handle = authHandle {
                Auth.auth().removeStateDidChangeListener(handle)
                authHandle = nil
            }
        }
    }

    // ✅ NUEVO: Holder de limpieza (nonisolated let para permitir acceso en deinit)
    nonisolated private let cleanupHolder = CleanupHolder()

    // ✅ Estados de autenticación detallados
    enum AuthState: Equatable {
        case loading
        case verifyingAccount
        case authenticated
        case deactivated
        case suspended(reason: String?, expiresAt: Date?)
        case unauthenticated

        static func == (lhs: AuthState, rhs: AuthState) -> Bool {
            switch (lhs, rhs) {
            case (.loading, .loading),
                 (.verifyingAccount, .verifyingAccount),
                 (.authenticated, .authenticated),
                 (.deactivated, .deactivated),
                 (.unauthenticated, .unauthenticated):
                return true
            case (.suspended(let lhsReason, let lhsExpires), .suspended(let rhsReason, let rhsExpires)):
                return lhsReason == rhsReason && lhsExpires == rhsExpires
            default:
                return false
            }
        }
    }

    init() {
        #if DEBUG
        // Modo captura: sesión ficticia fija, sin listener de Auth (nunca cambia).
        if ScreenshotMode.isActive {
            currentUser = ScreenshotFixtures.me
            isLoggedIn = true
            authState = .authenticated
            return
        }
        #endif
        cleanupExpiredOnboardingDraft()

        cleanupHolder.authHandle = Auth.auth().addStateDidChangeListener { [weak self] auth, user in
            guard let self = self else { return }
            guard user?.uid == auth.currentUser?.uid else { return }
            Task { @MainActor in
                self.invalidateChatScopedStateIfNeeded(userId: user?.uid)
            }


            // ✅ THREAD-SAFE: Verificar estado de registro y LOCK
            let registrationState = self.authQueue.sync { self._registrationState }
            let isAuthProcessingEnabled = self.authQueue.sync { self._isAuthProcessingEnabled }
            let isTransitionLocked = self.authQueue.sync { self._transitionLock }

            // ✅ CRÍTICO: Si hay un LOCK de transición, IGNORAR CUALQUIER CAMBIO
            if isTransitionLocked {
                // Solo actualizamos el usuario interno silenciosamente si es necesario
                if let user = user {
                    DispatchQueue.main.async {
                         // Evitar disparar cambios de UI
                        self.currentFirebaseUser = user
                    }
                }
                return
            }


            // ✅ CRÍTICO: Si está en proceso de registro O procesamiento deshabilitado, pausar
            if registrationState == .registering || !isAuthProcessingEnabled {
                DispatchQueue.main.async {
                    self.currentFirebaseUser = user
                }
                return
            }

            // ✅ NUEVO: Si está completando registro, usar proceso especial
            if registrationState == .completing {
                self.handleRegistrationCompletion(user: user)
                return
            }

            // ✅ CRÍTICO: NUEVA VERIFICACIÓN - Si hay usuario pero es muy reciente (< 5 segundos)
            // probablemente es un registro recién completado
            if let user = user {
                let userCreationTime = user.metadata.creationDate?.timeIntervalSinceNow ?? -999
                let isVeryRecentUser = userCreationTime > -5.0 // Creado hace menos de 5 segundos

                if isVeryRecentUser {

                    DispatchQueue.main.async {
                        self.authState = .verifyingAccount
                        self.isVerifyingAccount = true
                        self.currentFirebaseUser = user
                    }

                    // Usar retry con delay más generoso para usuarios recién creados
                    self.retryUserFetchForNewUser(userId: user.uid) { isActive, userData, isSuspended in
                        DispatchQueue.main.async {
                            self.isVerifyingAccount = false

                            if isSuspended {
                                return
                            }

                            if isActive, let userData = userData {
                                self.saveCachedAccountStatus(userId: user.uid, decision: .allowed)
                                self.isLoggedIn = true
                                self.currentUser = userData
                                self.currentFirebaseUser = user
                                self.isAccountDeactivated = false
                                self.deactivatedUserData = nil
                                self.authState = .authenticated
                                self.startSuspensionListener()

                                // ✅ SwiftData: Guardar usuario actual para acceso offline
                                LocalPersistenceService.shared.saveCurrentUser(userData)

                            } else {
                                self.handleMissingFirestoreProfile(userId: user.uid)
                            }
                        }
                    }
                    return
                }
            }

            // ✅ NUEVO: Si detectamos un usuario durante registro pero los flags no están listos, IGNORAR
            if let user = user, self.isRegistering {
                DispatchQueue.main.async {
                    self.currentFirebaseUser = user
                }
                return
            }

            // Si es la primera vez que se dispara el listener y no hay usuario, establecer el estado inicial.
            if self.authState == .loading && user == nil {
                DispatchQueue.main.async {
                    guard Auth.auth().currentUser == nil, !self.isInRegistrationProcess else { return }
                    self.authState = .unauthenticated
                }
                return
            }

            // Para todas las demás activaciones (después del chequeo inicial o un login/registro real)
            if let user = user {
                // ✅ CRÍTICO: Si ya estamos logueados con el MISMO usuario, NO resetear el estado.
                // Esto evita el parpadeo o logout involuntario cuando Firebase actualiza el token o el perfil.
                if self.isLoggedIn && self.currentFirebaseUser?.uid == user.uid {
                    DispatchQueue.main.async {
                        self.currentFirebaseUser = user
                    }
                    return
                }

                // ✅ Caché local: útil para offline, pero no debe saltarse controles de estado.
                if let cachedUser = LocalPersistenceService.shared.loadUser(userId: user.uid) {
                    let cachedAccountStatus = self.loadCachedAccountStatus(userId: user.uid)

                    if cachedAccountStatus?.decision == .suspended && cachedAccountStatus?.isExpiredSuspension == false {
                        DispatchQueue.main.async {
                            self.isLoggedIn = false
                            self.currentUser = nil
                            self.currentFirebaseUser = user
                            self.isAccountDeactivated = false
                            self.deactivatedUserData = nil
                            self.authState = .suspended(reason: cachedAccountStatus?.reason, expiresAt: cachedAccountStatus?.expiresAt)
                            self.isVerifyingAccount = false
                        }
                        return
                    }

                    if !cachedUser.isActive || cachedAccountStatus?.decision == .deactivated {
                        DispatchQueue.main.async {
                            self.isLoggedIn = false
                            self.currentUser = nil
                            self.currentFirebaseUser = user
                            self.isAccountDeactivated = true
                            self.deactivatedUserData = cachedUser
                            self.authState = .deactivated
                            self.isVerifyingAccount = false
                        }
                        return
                    }

                    DispatchQueue.main.async {
                        self.isLoggedIn = true
                        self.currentUser = cachedUser
                        self.currentFirebaseUser = user
                        self.isAccountDeactivated = false
                        self.deactivatedUserData = nil
                        self.authState = .authenticated
                        self.isVerifyingAccount = false
                    }

                    if !NetworkMonitor.shared.isConnected {
                        return
                    }

                    // Verificación silenciosa: si el servidor confirma bloqueo, se corrige el estado al instante.
                    self.checkAccountStatus(userId: user.uid) { isActive, userData, isSuspended in
                        if isSuspended {
                            DispatchQueue.main.async {
                                self.isLoggedIn = false
                                self.currentUser = nil
                                self.currentFirebaseUser = user
                                self.isVerifyingAccount = false
                            }
                             return
                        }
                        if isActive {
                            let resolvedUser = userData ?? cachedUser
                            DispatchQueue.main.async {
                                self.saveCachedAccountStatus(userId: user.uid, decision: .allowed)
                                self.isLoggedIn = true
                                self.currentUser = resolvedUser
                                self.currentFirebaseUser = user
                                self.isAccountDeactivated = false
                                self.deactivatedUserData = nil
                                self.authState = .authenticated
                                self.isVerifyingAccount = false
                                self.startSuspensionListener()
                                self.syncProfileDataToWidget(userData: resolvedUser)
                            }
                        } else if let userData = userData {
                            DispatchQueue.main.async {
                                self.saveCachedAccountStatus(userId: user.uid, decision: .deactivated)
                                self.isLoggedIn = false
                                self.currentUser = nil
                                self.currentFirebaseUser = user
                                self.isAccountDeactivated = true
                                self.deactivatedUserData = userData
                                self.authState = .deactivated
                                self.isVerifyingAccount = false
                            }
                        } else {
                            DispatchQueue.main.async {
                                self.isLoggedIn = true
                                self.currentUser = cachedUser
                                self.currentFirebaseUser = user
                                self.authState = .authenticated
                                self.isVerifyingAccount = false
                            }
                        }
                    }
                    return
                }

                // Si NO hay caché o estamos forzando verificación (Online)
                DispatchQueue.main.async {
                    self.authState = .verifyingAccount
                    self.isVerifyingAccount = true
                    // ✅ IMPORTANTE: Resetear estados previos
                    self.isLoggedIn = false
                    self.isAccountDeactivated = false
                    self.deactivatedUserData = nil
                    self.currentFirebaseUser = user
                    self.currentUser = nil
                }

                // Verificar estado de cuenta y cargar AppUser completo
                self.checkAccountStatus(userId: user.uid) { isActive, userData, isSuspended in

                    DispatchQueue.main.async {
                        self.isVerifyingAccount = false

                        // ✅ CORREGIDO: Verificar suspensión PRIMERO
                        if isSuspended {
                            return
                        }

                        if isActive {
                            OnboardingDraftStore.clear()
                            if let userData {
                                self.saveCachedAccountStatus(userId: user.uid, decision: .allowed)
                                LocalPersistenceService.shared.saveCurrentUser(userData)
                            }
                            self.isLoggedIn = true
                            self.currentUser = userData
                            self.currentFirebaseUser = user
                            self.isAccountDeactivated = false
                            self.deactivatedUserData = nil
                            self.authState = .authenticated

                            // ✅ NUEVO: Iniciar listener de suspensión
                            self.startSuspensionListener()

                            // ✅ Sincronizar datos de perfil para el widget
                            self.syncProfileDataToWidget(userData: userData)

                        } else if let userData {
                            self.saveCachedAccountStatus(userId: user.uid, decision: .deactivated)
                            self.isLoggedIn = false
                            self.currentUser = nil
                            self.currentFirebaseUser = user
                            self.isAccountDeactivated = true
                            self.deactivatedUserData = userData
                            self.authState = .deactivated
                        } else if self.isRegistering || self.isInRegistrationProcess {
                            return
                        } else {
                            self.handleMissingFirestoreProfile(userId: user.uid)
                        }

                    }
                }
            } else {
                DispatchQueue.main.async {
                    // Un callback sin usuario puede quedar encolado antes del alta.
                    guard Auth.auth().currentUser == nil, !self.isInRegistrationProcess else { return }
                    // ✅ CORREGIDO: No limpiar si está suspended
                    if case .suspended = self.authState {
                        return
                    }

                    // ✅ NUEVO: Detener listener al limpiar estado
                    self.stopSuspensionListener()
                    PrivateAccountStore.shared.stop()

                    self.isLoggedIn = false
                    self.currentUser = nil
                    self.currentFirebaseUser = nil
                    self.isAccountDeactivated = false
                    self.deactivatedUserData = nil
                    self.isVerifyingAccount = false
                    self.isRegistering = false
                    self.authState = .unauthenticated

                    // ✅ Thread-safe cleanup
                    self.authQueue.async {
                        self._registrationState = .idle
                        self._isAuthProcessingEnabled = true
                    }
                }
            }
        }

        DispatchQueue.main.async { [weak self] in
            self?.bootstrapIncompleteOnboardingIfNeeded()
        }
    }

    private func invalidateChatScopedStateIfNeeded(userId: String?) {
        guard lastChatScopedUserId != userId else { return }
        // Al arrancar con la sesión ya iniciada la caché es de esta misma cuenta.
        if lastChatScopedUserId != nil || userId == nil {
            NotificationService.shared.resetForAccountChange()
        }
        lastChatScopedUserId = userId
        ChatAccessCoordinator.shared.invalidateAll()
        ChatSessionEngine.shared.invalidateAll()
        MessageIngestService.shared.resetOnSignOut()
        MessageCatchUpService.shared.resetOnSignOut()
    }

    private func cleanupExpiredOnboardingDraft() {
        guard let draft = OnboardingDraftStore.load(), OnboardingDraftStore.isExpired(draft) else { return }
        OnboardingDraftStore.clear()
    }

    private func bootstrapIncompleteOnboardingIfNeeded() {
        guard Auth.auth().currentUser == nil else { return }
        guard let draft = OnboardingDraftStore.load(), !OnboardingDraftStore.isExpired(draft) else { return }
        guard draft.context == .email else { return }
        beginOnboardingResumeWithoutAuthenticatedUser(draft: draft)
    }

    func persistOnboardingDraft(
        context: OnboardingDraftContext,
        step: Int,
        username: String,
        email: String,
        selectedInterests: [String],
        privacyPolicyAccepted: Bool,
        birthDate: Date? = nil,
        profileImage: UIImage?,
        firebaseUID: String? = nil,
        pendingAppleEmail: String? = nil
    ) {
        if OnboardingDraftStore.load() == nil {
            OnboardingDraftStore.markStarted(
                context: context,
                firebaseUID: firebaseUID,
                pendingAppleEmail: pendingAppleEmail
            )
        }

        OnboardingDraftStore.update(
            step: step,
            username: username,
            email: email,
            selectedInterests: selectedInterests,
            privacyPolicyAccepted: privacyPolicyAccepted,
            birthDate: birthDate,
            profileImage: profileImage,
            firebaseUID: firebaseUID ?? Auth.auth().currentUser?.uid,
            pendingAppleEmail: pendingAppleEmail
        )
    }

    private func inferredOnboardingContext(for user: User, draft: OnboardingDraft?) -> OnboardingDraftContext {
        if let draft, draft.firebaseUID == user.uid || draft.firebaseUID == nil {
            return draft.context
        }
        if user.providerData.contains(where: { $0.providerID == "apple.com" }) {
            return .apple
        }
        return .email
    }

    private func beginOnboardingResume(for user: User) {
        let draft = OnboardingDraftStore.load()
        let context = inferredOnboardingContext(for: user, draft: draft)

        if draft == nil || draft?.firebaseUID != user.uid {
            OnboardingDraftStore.markStarted(
                context: context,
                firebaseUID: user.uid,
                pendingAppleEmail: user.email
            )
        } else {
            OnboardingDraftStore.updateUID(user.uid)
        }

        authQueue.sync {
            self._registrationState = .registering
            self._isAuthProcessingEnabled = false
        }

        DispatchQueue.main.async {
            self.resumingOnboardingContext = context
            self.isResumingOnboarding = true
            self.isRegistering = true
            self.isVerifyingAccount = false
            self.isAccountDeactivated = false
            self.deactivatedUserData = nil
            self.isLoggedIn = false
            self.currentUser = nil
            self.currentFirebaseUser = user
            self.authState = .unauthenticated

            if context == .apple {
                self.pendingAppleRegistrationEmail = draft?.pendingAppleEmail ?? user.email
            }
        }

    }

    private func beginOnboardingResumeWithoutAuthenticatedUser(draft: OnboardingDraft) {
        authQueue.sync {
            self._registrationState = .registering
            self._isAuthProcessingEnabled = false
        }

        DispatchQueue.main.async {
            self.resumingOnboardingContext = draft.context
            self.isResumingOnboarding = true
            self.isRegistering = true
            self.isVerifyingAccount = false
            self.isAccountDeactivated = false
            self.deactivatedUserData = nil
            self.isLoggedIn = false
            self.currentUser = nil
            self.authState = .unauthenticated

            if draft.context == .apple {
                self.pendingAppleRegistrationEmail = draft.pendingAppleEmail
            }
        }

    }

    /// Resultado de la verificación definitiva contra el servidor de `users/{uid}`.
    private enum ServerProfileCheck {
        case missing            // El servidor confirma que el perfil NO existe
        case exists(AppUser?)   // El perfil existe (con datos parseados si fue posible)
        case unreachable        // No se pudo contactar al servidor (red, timeout...)
    }

    /// Verificación definitiva contra el servidor antes de mandar a nadie a reanudar onboarding.
    /// Un fallo transitorio de red NUNCA debe confundirse con "el perfil no existe".
    private func confirmProfileMissingOnServer(userId: String, completion: @escaping (ServerProfileCheck) -> Void) {
        db.collection("users").document(userId).getDocument(source: .server) { snapshot, error in
            DispatchQueue.main.async {
                if error != nil {
                    completion(.unreachable)
                    return
                }

                guard let snapshot, snapshot.exists else {
                    completion(.missing)
                    return
                }

                completion(.exists(try? snapshot.data(as: AppUser.self)))
            }
        }
    }

    private func handleMissingFirestoreProfile(userId: String) {
        guard let user = Auth.auth().currentUser, user.uid == userId else {
            forceLogout(signOut: true)
            return
        }

        confirmProfileMissingOnServer(userId: userId) { [weak self] result in
            guard let self, let currentAuthUser = Auth.auth().currentUser, currentAuthUser.uid == userId else { return }

            switch result {
            case .missing:
                // Confirmado por el servidor: registro incompleto real
                self.beginOnboardingResume(for: currentAuthUser)

            case .exists(let appUser):
                // El perfil SÍ existe: el fallo anterior fue transitorio. Restaurar sesión.
                if let appUser {
                    if appUser.isActive {
                        self.hydrateAuthenticatedSession(user: currentAuthUser, userData: appUser)
                    } else {
                        self.saveCachedAccountStatus(userId: userId, decision: .deactivated)
                        self.applyDeactivatedSession(user: currentAuthUser, userData: appUser)
                    }
                } else {
                    // Existe pero no se pudo parsear directamente: usar el fetch normal
                    // (incluye decodificación manual de respaldo). Nunca reanudar onboarding aquí.
                    self.firestoreService.fetchUser(userId: userId) { result in
                        DispatchQueue.main.async {
                            switch result {
                            case .success(let userData):
                                if userData.isActive {
                                    self.hydrateAuthenticatedSession(user: currentAuthUser, userData: userData)
                                } else {
                                    self.saveCachedAccountStatus(userId: userId, decision: .deactivated)
                                    self.applyDeactivatedSession(user: currentAuthUser, userData: userData)
                                }
                            case .failure:
                                self.forceLogout(signOut: true)
                            }
                        }
                    }
                }

            case .unreachable:
                // Sin red no podemos afirmar nada. Solo reanudar onboarding si hay un
                // borrador local de ESTE usuario (registro incompleto genuino offline).
                if let draft = OnboardingDraftStore.load(),
                   draft.firebaseUID == userId,
                   !OnboardingDraftStore.isExpired(draft) {
                    self.beginOnboardingResume(for: currentAuthUser)
                } else {
                    self.forceLogout(signOut: true)
                }
            }
        }
    }

    private func resolveAuthenticatedUserForRegistration(
        user: User,
        completion: @escaping (Result<RegistrationSessionResolution, Error>) -> Void
    ) {
        checkAccountStatus(userId: user.uid, allowMissingProfile: true) { isActive, userData, isSuspended in
            DispatchQueue.main.async {
                if isSuspended {
                    completion(.success(.suspended))
                    return
                }

                if let userData {
                    if userData.isActive {
                        completion(.success(.accountComplete(userData)))
                    } else {
                        completion(.success(.deactivated(userData)))
                    }
                    return
                }

                completion(.success(.incompleteProfile))
            }
        }
    }

    private func hydrateAuthenticatedSession(user: User, userData: AppUser) {
        OnboardingDraftStore.clear()
        saveCachedAccountStatus(userId: user.uid, decision: .allowed)
        LocalPersistenceService.shared.saveCurrentUser(userData)
        isLoggedIn = true
        currentUser = userData
        currentFirebaseUser = user
        isAccountDeactivated = false
        deactivatedUserData = nil
        isResumingOnboarding = false
        authState = .authenticated
        startSuspensionListener()
        syncProfileDataToWidget(userData: userData)
    }

    private func applyDeactivatedSession(user: User, userData: AppUser) {
        saveCachedAccountStatus(userId: user.uid, decision: .deactivated)
        isLoggedIn = false
        currentUser = nil
        currentFirebaseUser = user
        isAccountDeactivated = true
        deactivatedUserData = userData
        authState = .deactivated
    }

    private func handleRegistrationSessionResolution(
        _ resolution: RegistrationSessionResolution,
        user: User,
        finalizeRegistration: ((User, String) -> Void)?,
        completion: @escaping (Result<Void, Error>) -> Void
    ) {
        switch resolution {
        case .suspended:
            clearRegistrationState()
            completion(.failure(NSError(
                domain: "",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: NSLocalizedString("auth.error.userDisabled", comment: "User disabled")]
            )))

        case .accountComplete(let userData):
            hydrateAuthenticatedSession(user: user, userData: userData)
            clearRegistrationState()
            completion(.failure(NSError(
                domain: "AuthService",
                code: RegistrationRecoveryCode.accountAlreadyComplete,
                userInfo: [NSLocalizedDescriptionKey: NSLocalizedString("auth.error.accountAlreadyComplete", comment: "Account already complete")]
            )))

        case .deactivated(let userData):
            clearRegistrationState()
            applyDeactivatedSession(user: user, userData: userData)
            completion(.failure(NSError(
                domain: "",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: NSLocalizedString("auth.error.userDisabled", comment: "User disabled")]
            )))

        case .incompleteProfile:
            guard let finalizeRegistration else {
                completion(.failure(NSError(
                    domain: "",
                    code: -1,
                    userInfo: [NSLocalizedDescriptionKey: NSLocalizedString("login.error.unknown", comment: "Unknown login error")]
                )))
                return
            }
            OnboardingDraftStore.updateUID(user.uid)
            currentFirebaseUser = user
            finalizeRegistration(user, user.uid)
        }
    }

    private func isMissingFirestoreProfileFailure(_ error: Error) -> Bool {
        isMissingUserProfileError(error)
    }

    // ✅ NUEVA FUNCIÓN: Retry especial para usuarios recién creados
    private func retryUserFetchForNewUser(userId: String, completion: @escaping (Bool, AppUser?, Bool) -> Void) {

        // Para usuarios recién creados, dar más tiempo (hasta 10 segundos)
        retryUserFetchWithCustomParams(userId: userId, maxRetries: 8, baseDelay: 0.5, maxDelay: 1.5, completion: completion)
    }

    // ✅ FUNCIÓN MEJORADA: Retry con parámetros personalizables
    private func retryUserFetchWithCustomParams(userId: String, maxRetries: Int, baseDelay: TimeInterval, maxDelay: TimeInterval, retryCount: Int = 0, completion: @escaping (Bool, AppUser?, Bool) -> Void) {

        let delay = min(Double(retryCount) * baseDelay, maxDelay)

        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {

            // Verificar suspensión primero
            self.checkUserSuspension(userId: userId) { [weak self] isSuspended, reason, expiresAt in
                if isSuspended {
                    DispatchQueue.main.async {
                        self?.authState = .suspended(reason: reason, expiresAt: expiresAt)
                    }
                    completion(false, nil, true)
                    return
                }

                // Intentar obtener usuario de Firestore
                self?.firestoreService.fetchUser(userId: userId) { result in
                    switch result {
                    case .success(let appUser):
                        self?.saveCachedAccountStatus(
                            userId: userId,
                            decision: appUser.isActive ? .allowed : .deactivated
                        )
                        completion(appUser.isActive, appUser, false)

                    case .failure:

                        if retryCount < maxRetries - 1 {
                            // Continuar reintentando
                            self?.retryUserFetchWithCustomParams(userId: userId, maxRetries: maxRetries, baseDelay: baseDelay, maxDelay: maxDelay, retryCount: retryCount + 1, completion: completion)
                        } else {
                            self?.handleMissingFirestoreProfile(userId: userId)
                            completion(false, nil, false)
                        }
                    }
                }
            }
        }
    }

    deinit {
        stopSuspensionListener()
    }

    // ✅ NUEVA FUNCIÓN: Manejar finalización de registro
    private func handleRegistrationCompletion(user: User?) {
        guard let user = user else {
            return
        }
        let registrationUserId = user.uid

        DispatchQueue.main.async {
            guard Auth.auth().currentUser?.uid == registrationUserId else { return }
            self.authState = .verifyingAccount
            self.isVerifyingAccount = true
            self.currentFirebaseUser = user
        }

        // ✅ Dar tiempo para que Firestore esté completamente listo
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {

            guard Auth.auth().currentUser?.uid == user.uid else { return }

            // NO limpiar el estado aquí. Mantener .completing para bloquear el listener default.

            self.checkAccountStatus(userId: user.uid) { isActive, userData, isSuspended in
                DispatchQueue.main.async {
                    guard Auth.auth().currentUser?.uid == user.uid else { return }
                    self.isVerifyingAccount = false

                    if isSuspended {
                        return
                    }

                    if isActive, let userData = userData {
                        // New accounts start with discovery before they follow anyone.
                        UserDefaults.standard.selectedFeedType = .forYou
                        // ✅ ÉXITO: Primero establecemos estado autenticado
                        OnboardingDraftStore.clear()
                        self.isLoggedIn = true
                        self.currentUser = userData
                        self.currentFirebaseUser = user
                        self.isAccountDeactivated = false
                        self.deactivatedUserData = nil
                        self.isResumingOnboarding = false
                        self.authState = .authenticated

                        self.startSuspensionListener()

                        // ✅ CRÍTICO: No limpiar isRegistering inmediatamente.
                        // Esperamos a que TabBarView desmonte LoginView completamente.
                        // Si lo ponemos a false ahora, el fullScreenCover se cierra antes de que TabBarView cambie.
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                            guard Auth.auth().currentUser?.uid == registrationUserId else { return }
                            self.isRegistering = false
                            self.authQueue.async {
                                self._registrationState = .idle
                                self._isAuthProcessingEnabled = true
                            }
                        }

                        self.objectWillChange.send()

                        // ✅ NUEVO: Liberar el Transition Lock después de un tiempo seguro
                        DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) {
                            guard Auth.auth().currentUser?.uid == registrationUserId else { return }
                            self.authQueue.async {
                                self._transitionLock = false
                            }
                        }

                    } else {
                        // Si falla, reintentar una vez más
                        self.retryUserFetchForNewUser(userId: user.uid) { success, user, suspended in
                            DispatchQueue.main.async {
                                guard Auth.auth().currentUser?.uid == registrationUserId else { return }
                                if success, let user = user {
                                    UserDefaults.standard.selectedFeedType = .forYou
                                    OnboardingDraftStore.clear()
                                    self.isLoggedIn = true
                                    self.currentUser = user
                                    self.currentFirebaseUser = Auth.auth().currentUser
                                    self.isResumingOnboarding = false
                                    self.authState = .authenticated
                                    self.startSuspensionListener()

                                    // Limpiar flags en retry success CON DELAY
                                    DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                                        guard Auth.auth().currentUser?.uid == registrationUserId else { return }
                                        self.isRegistering = false
                                        self.authQueue.async {
                                            self._registrationState = .idle
                                            self._isAuthProcessingEnabled = true
                                        }
                                    }

                                    // ✅ NUEVO: Liberar Lock en retry
                                    DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) {
                                        guard Auth.auth().currentUser?.uid == registrationUserId else { return }
                                        self.authQueue.async {
                                            self._transitionLock = false
                                        }
                                    }

                                } else {
                                    // Si falla definitivamente, entonces limpiamos para mostrar error
                                    self.authState = .deactivated
                                    self.isAccountDeactivated = true
                                    self.deactivatedUserData = userData

                                    self.isRegistering = false
                                    self.authQueue.async {
                                        self._registrationState = .idle
                                        self._isAuthProcessingEnabled = true
                                        // Liberar lock inmediatamente en fallo
                                        self._transitionLock = false
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }
    // ✅ NUEVO: Listener de suspensión en tiempo real
        func startSuspensionListener() {
            guard let userId = currentUser?.id else {
                return
            }



            let registration = db.collection("users").document(userId)
                .addSnapshotListener { [weak self] snapshot, error in
                    if error != nil {
                        return
                    }

                    guard let data = snapshot?.data() else {
                        return
                    }

                    let isSuspended = data["isSuspended"] as? Bool ?? false

                    if isSuspended {

                        // Verificar si no expiró
                        if let suspendedUntil = data["suspendedUntil"] as? Timestamp {
                            if Date() > suspendedUntil.dateValue() {
                                return
                            }
                        }

                        DispatchQueue.main.async {
                            self?.logout()
                        }
                    }
                }

            cleanupHolder.suspensionRegistration = registration
            PrivateAccountStore.shared.start(userId: userId)
        }

        nonisolated func stopSuspensionListener() {
            cleanupHolder.removeAll()
        }

        // ✅ Login mejorado con mejor manejo de estados
        func login(identifier: String, password: String, completion: @escaping (Result<Void, Error>) -> Void) {

            guard !identifier.isEmpty, !password.isEmpty else {
                completion(.failure(NSError(domain: "", code: -1, userInfo: [NSLocalizedDescriptionKey: NSLocalizedString("auth.error.emptyFields", comment: "Empty fields")])))
                return
            }

            let emailRegex = "^[A-Z0-9a-z._%+-]+@[A-Za-z0-9.-]+\\.[A-Za-z]{2,64}$"
            let predicate = NSPredicate(format: "SELF MATCHES %@", emailRegex)

            if predicate.evaluate(with: identifier) {
                // Inicio de sesión con email
                Auth.auth().signIn(withEmail: identifier, password: password) { result, error in
                    if let error = error {
                        completion(.failure(self.mapAuthError(error)))
                    } else if let user = result?.user {
                        self.finishCredentialLogin(for: user, completion: completion)
                    } else {
                        completion(.failure(NSError(domain: "", code: -1, userInfo: [NSLocalizedDescriptionKey: NSLocalizedString("login.error.unknown", comment: "Unknown login error")])))
                    }
                }
            } else {
                // Inicio de sesión con username
                if let cachedEmail = UserDefaults.standard.string(forKey: "cachedEmail_\(identifier.lowercased())") {
                    Auth.auth().signIn(withEmail: cachedEmail, password: password) { result, error in
                        if let error = error {
                            completion(.failure(self.mapAuthError(error)))
                        } else if let user = result?.user {
                            DispatchQueue.main.async {
                                self.finishCredentialLogin(for: user, completion: completion)
                            }
                        } else {
                            completion(.failure(NSError(domain: "", code: -1, userInfo: [NSLocalizedDescriptionKey: NSLocalizedString("login.error.unknown", comment: "Unknown login error")])))
                        }
                    }
                } else {
                    // No hay caché: resolver el email en servidor (`resolveLoginEmail`).
                    resolveLoginEmail(forUsername: identifier) { result in
                        switch result {
                        case .failure(let error):
                            completion(.failure(error))
                        case .success(let email):
                            Auth.auth().signIn(withEmail: email, password: password) { result, error in
                                if let error = error {
                                    completion(.failure(self.mapAuthError(error)))
                                } else if let user = result?.user {
                                    UserDefaults.standard.set(email, forKey: "cachedEmail_\(identifier.lowercased())")
                                    DispatchQueue.main.async {
                                        self.finishCredentialLogin(for: user, completion: completion)
                                    }
                                } else {
                                    completion(.failure(NSError(domain: "", code: -1, userInfo: [NSLocalizedDescriptionKey: NSLocalizedString("login.error.unknown", comment: "Unknown login error")])))
                                }
                            }
                        }
                    }
                }
            }
        }

    /// username → email vía Cloud Function, para no depender del email guardado en el
    /// índice público `usernames`. Si la función no responde (sin desplegar, caída), se
    /// usa el índice como respaldo mientras siga guardando el email.
    private func resolveLoginEmail(forUsername identifier: String, completion: @escaping (Result<String, Error>) -> Void) {
        let username = identifier.lowercased()
        let notFound = NSError(domain: "", code: -1, userInfo: [NSLocalizedDescriptionKey: NSLocalizedString("auth.error.usernameNotFound", comment: "Username not found")])

        Functions.functions(region: "europe-southwest1")
            .httpsCallable("resolveLoginEmail")
            .call(["username": username]) { result, error in
                if let email = (result?.data as? [String: Any])?["email"] as? String, !email.isEmpty {
                    completion(.success(email))
                    return
                }

                let nsError = error as NSError?
                if nsError?.domain == FunctionsErrorDomain {
                    switch FunctionsErrorCode(rawValue: nsError?.code ?? -1) {
                    case .notFound, .invalidArgument:
                        completion(.failure(notFound))
                        return
                    case .resourceExhausted:
                        completion(.failure(NSError(domain: "", code: -1, userInfo: [NSLocalizedDescriptionKey: NSLocalizedString("auth.error.tooManyRequests", comment: "Too many requests")])))
                        return
                    default:
                        break
                    }
                }

                Firestore.firestore().collection("usernames").document(username).getDocument { document, error in
                    if let error = error {
                        completion(.failure(error))
                    } else if let email = document?.data()?["email"] as? String, !email.isEmpty {
                        completion(.success(email))
                    } else {
                        completion(.failure(notFound))
                    }
                }
            }
    }

    private func finishCredentialLogin(for user: User, completion: @escaping (Result<Void, Error>) -> Void) {
        authQueue.async {
            self._transitionLock = true
            self._registrationState = .idle
            self._isAuthProcessingEnabled = true
        }

        DispatchQueue.main.async {
            self.currentFirebaseUser = user
            self.isLoggedIn = false
            self.currentUser = nil
            self.isAccountDeactivated = false
            self.deactivatedUserData = nil
            self.isVerifyingAccount = true
            self.isRegistering = false
            self.authState = .verifyingAccount
        }

        checkAccountStatus(userId: user.uid, allowMissingProfile: true) { isActive, userData, isSuspended in
            DispatchQueue.main.async {
                self.isVerifyingAccount = false

                if isSuspended {
                    self.authQueue.async { self._transitionLock = false }
                    completion(.success(()))
                    return
                }

                if isActive {
                    if let userData {
                        self.hydrateAuthenticatedSession(user: user, userData: userData)
                    } else {
                        self.isLoggedIn = true
                        self.currentUser = nil
                        self.currentFirebaseUser = user
                        self.isAccountDeactivated = false
                        self.deactivatedUserData = nil
                        self.authState = .authenticated
                        self.startSuspensionListener()
                    }

                    self.authQueue.async { self._transitionLock = false }
                    completion(.success(()))
                    return
                }

                if let userData {
                    self.applyDeactivatedSession(user: user, userData: userData)
                    self.authQueue.async { self._transitionLock = false }
                    completion(.success(()))
                    return
                }

                // ✅ No hay datos de perfil: antes de mandar al usuario a "continuar donde
                // lo dejaste", confirmar contra el SERVIDOR que el perfil realmente no existe.
                // Un fallo transitorio de red no debe disparar el flujo de onboarding.
                self.isVerifyingAccount = true
                self.authState = .verifyingAccount

                self.confirmProfileMissingOnServer(userId: user.uid) { result in
                    self.isVerifyingAccount = false

                    switch result {
                    case .missing:
                        self.authQueue.async { self._transitionLock = false }
                        self.beginOnboardingResume(for: user)
                        completion(.success(()))

                    case .exists(let appUser):
                        if let appUser {
                            if appUser.isActive {
                                self.hydrateAuthenticatedSession(user: user, userData: appUser)
                            } else {
                                self.saveCachedAccountStatus(userId: user.uid, decision: .deactivated)
                                self.applyDeactivatedSession(user: user, userData: appUser)
                            }
                            self.authQueue.async { self._transitionLock = false }
                            completion(.success(()))
                        } else {
                            self.firestoreService.fetchUser(userId: user.uid) { fetchResult in
                                DispatchQueue.main.async {
                                    self.authQueue.async { self._transitionLock = false }
                                    switch fetchResult {
                                    case .success(let userData):
                                        if userData.isActive {
                                            self.hydrateAuthenticatedSession(user: user, userData: userData)
                                        } else {
                                            self.saveCachedAccountStatus(userId: user.uid, decision: .deactivated)
                                            self.applyDeactivatedSession(user: user, userData: userData)
                                        }
                                        completion(.success(()))
                                    case .failure(let error):
                                        self.failCredentialLogin(error: error, completion: completion)
                                    }
                                }
                            }
                        }

                    case .unreachable:
                        self.authQueue.async { self._transitionLock = false }
                        self.failCredentialLogin(
                            error: NSError(
                                domain: "",
                                code: -1009,
                                userInfo: [NSLocalizedDescriptionKey: NSLocalizedString("auth.error.network", comment: "Network error")]
                            ),
                            completion: completion
                        )
                    }
                }
            }
        }
    }

    /// El sign-in de Firebase tuvo éxito pero no pudimos verificar la cuenta.
    /// Cerramos sesión y devolvemos el error para que el usuario reintente,
    /// en lugar de mostrarle un flujo de onboarding que no le corresponde.
    private func failCredentialLogin(error: Error, completion: @escaping (Result<Void, Error>) -> Void) {
        try? Auth.auth().signOut()
        currentFirebaseUser = nil
        isLoggedIn = false
        currentUser = nil
        isVerifyingAccount = false
        authState = .unauthenticated
        completion(.failure(error))
    }

    private nonisolated func isMissingUserProfileError(_ error: Error) -> Bool {
        let nsError = error as NSError
        let documentNotFound = NSLocalizedString("errors.documentNotFound", comment: "Document not found")
        return nsError.code == -1 && nsError.localizedDescription == documentNotFound
    }

    // ✅ FUNCIÓN CORREGIDA: Verificar estado y suspensión con retry para registro
    private func checkAccountStatus(
        userId: String,
        allowMissingProfile: Bool = false,
        completion: @escaping (Bool, AppUser?, Bool) -> Void
    ) {

        // ✅ THREAD-SAFE: Verificar estado de registro
        let registrationState = authQueue.sync { _registrationState }

        // ✅ CRÍTICO: Si estamos registrando, usar sistema de retry
        if registrationState == .registering || self.isRegistering {
            retryUserFetch(userId: userId, maxRetries: 5, completion: completion)
            return
        }

        // ✅ NUEVO: Si estamos offline, cargar perfil de SwiftData inmediatamente
        if !NetworkMonitor.shared.isConnected {
            let cachedUser = LocalPersistenceService.shared.loadUser(userId: userId)
            let cachedStatus = loadCachedAccountStatus(userId: userId)

            if cachedStatus?.decision == .suspended && cachedStatus?.isExpiredSuspension == false {
                completion(false, cachedUser, true)
            } else if cachedStatus?.decision == .deactivated || cachedUser?.isActive == false {
                completion(false, cachedUser, false)
            } else {
                completion(cachedUser != nil, cachedUser, false)
            }
            return
        }

        // ✅ SAFE COMPLETION WRAPPER: Evita que el timeout y la red disparen dos veces
        var hasCompleted = false
        let userIdToFetch = userId
        let safeCompletion: (Bool, AppUser?, Bool) -> Void = { isActive, userData, isSuspended in
            if !hasCompleted {
                hasCompleted = true
                completion(isActive, userData, isSuspended)
            }
        }

        // Bootstrap de sesión: si no podemos confirmar estado pero hay caché válida, mantenemos sesión local.
        DispatchQueue.main.asyncAfter(deadline: .now() + 8.0) { [weak self] in
            if !hasCompleted {
                let cachedUser = LocalPersistenceService.shared.loadUser(userId: userIdToFetch)
                let cachedStatus = self?.loadCachedAccountStatus(userId: userIdToFetch)

                if cachedStatus?.decision == .suspended && cachedStatus?.isExpiredSuspension == false {
                    safeCompletion(false, cachedUser, true)
                    return
                }

                if cachedStatus?.decision == .deactivated || cachedUser?.isActive == false {
                    safeCompletion(false, cachedUser, false)
                    return
                }

                if let cachedUser {
                    DispatchQueue.main.async {
                        if self?.currentFirebaseUser?.uid == userIdToFetch {
                            self?.isLoggedIn = true
                            self?.currentUser = cachedUser
                            self?.isVerifyingAccount = false
                            self?.authState = .authenticated
                        }
                    }
                    safeCompletion(true, cachedUser, false)
                    return
                }

                DispatchQueue.main.async {
                    if self?.currentFirebaseUser?.uid == userIdToFetch {
                        self?.isLoggedIn = false
                        self?.currentUser = nil
                        self?.isVerifyingAccount = false
                        self?.authState = .unauthenticated
                    }
                }
                safeCompletion(false, nil, false)
            }
        }

        // PRIMERO verificar suspensión (solo para usuarios existentes)
        checkUserSuspension(userId: userId) { [weak self] isSuspended, reason, expiresAt in
            if hasCompleted { return }

            if isSuspended {
                self?.saveCachedAccountStatus(userId: userId, decision: .suspended, reason: reason, expiresAt: expiresAt)

                DispatchQueue.main.async {
                    self?.authState = .suspended(reason: reason, expiresAt: expiresAt)
                }

                safeCompletion(false, nil, true)

                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                    do {
                        try Auth.auth().signOut()
                    } catch {
                        AppLog.error("Failed to sign out a suspended account: \(error.localizedDescription)")
                    }
                }
                return
            }

            // Si no está suspendido, verificar estado normal
            self?.firestoreService.fetchUser(userId: userId) { result in
                DispatchQueue.main.async {
                    if hasCompleted { return }

                    switch result {
                    case .success(let appUser):
                        self?.saveCachedAccountStatus(userId: userId, decision: appUser.isActive ? .allowed : .deactivated)
                        safeCompletion(appUser.isActive, appUser, false)

                    case .failure(let error):
                        // ✅ Verificar nuevamente si estamos en registro (para evitar falsos negativos)
                        let currentRegistrationState = self?.authQueue.sync { self?._registrationState } ?? .idle

                        if allowMissingProfile && self?.isMissingUserProfileError(error) == true {
                            safeCompletion(false, nil, false)
                        } else if currentRegistrationState == .registering || self?.isRegistering == true {
                            safeCompletion(false, nil, false)
                        } else {
                            // Si la red falla después de arrancar online, no asumimos cuenta válida.
                            let nsError = error as NSError
                            if nsError.domain == FirestoreErrorDomain && (nsError.code == FirestoreErrorCode.unavailable.rawValue || nsError.code == FirestoreErrorCode.deadlineExceeded.rawValue) {
                                let cachedUser = LocalPersistenceService.shared.loadUser(userId: userId)
                                let cachedStatus = self?.loadCachedAccountStatus(userId: userId)

                                if cachedStatus?.decision == .suspended && cachedStatus?.isExpiredSuspension == false {
                                    safeCompletion(false, cachedUser, true)
                                } else if cachedStatus?.decision == .deactivated || cachedUser?.isActive == false {
                                    safeCompletion(false, cachedUser, false)
                                } else if let cachedUser {
                                    safeCompletion(true, cachedUser, false)
                                } else {
                                    safeCompletion(false, nil, false)
                                }
                            } else if self?.isMissingFirestoreProfileFailure(error) == true {
                                self?.handleMissingFirestoreProfile(userId: userId)
                                safeCompletion(false, nil, false)
                            } else {
                                self?.forceLogout(signOut: true)
                                safeCompletion(false, nil, false)
                            }
                        }
                    }
                }
            }
        }
    }

        // ✅ NUEVA FUNCIÓN: Retry con backoff exponencial para usuarios en registro
        private func retryUserFetch(userId: String, maxRetries: Int, retryCount: Int = 0, completion: @escaping (Bool, AppUser?, Bool) -> Void) {

            let delay = Double(retryCount) * 0.5 // 0, 0.5, 1.0, 1.5, 2.0 segundos

            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {

                // Verificar suspensión primero
                self.checkUserSuspension(userId: userId) { [weak self] isSuspended, reason, expiresAt in
                    if isSuspended {
                        DispatchQueue.main.async {
                            self?.authState = .suspended(reason: reason, expiresAt: expiresAt)
                        }
                        completion(false, nil, true)
                        return
                    }

                    // Intentar obtener usuario de Firestore
                    self?.firestoreService.fetchUser(userId: userId) { result in
                        switch result {
                        case .success(let appUser):
                            self?.saveCachedAccountStatus(
                                userId: userId,
                                decision: appUser.isActive ? .allowed : .deactivated
                            )
                            completion(appUser.isActive, appUser, false)

                        case .failure(let error):

                            if retryCount < maxRetries - 1 {
                                // Continuar reintentando
                                self?.retryUserFetch(userId: userId, maxRetries: maxRetries, retryCount: retryCount + 1, completion: completion)
                            } else {
                                // Se acabaron los reintentos

                                // ✅ Thread-safe check del estado de registro
                                let registrationState = self?.authQueue.sync { self?._registrationState } ?? .idle

                                if registrationState == .registering || self?.isRegistering == true {
                                    completion(true, nil, false) // Asumir activo temporalmente
                                } else {
                                    self?.handleMissingFirestoreProfile(userId: userId)
                                    completion(false, nil, false)
                                }
                            }
                        }
                    }
                }
            }
        }

        // ✅ NUEVA FUNCIÓN: Limpiar estado y forzar logout
        // ✅ Sincronizar datos básicos del perfil con el Widget
        private func syncProfileDataToWidget(userData: AppUser?) {
            guard let userData = userData else { return }
            let defaults = UserDefaults(suiteName: "group.com.glowsyapp")
            defaults?.set(userData.username, forKey: "widget_user_name")
            defaults?.set(userData.profileImagePath, forKey: "widget_user_profile_image")

            // Forzar recarga del widget
            WidgetCenter.shared.reloadTimelines(ofKind: "GlowsyWidgetExtension")
        }

        private func forceLogout(signOut: Bool = false) {
            DispatchQueue.main.async {
                self.isLoggedIn = false
                self.currentUser = nil
                self.isAccountDeactivated = false
                self.deactivatedUserData = nil
                self.isVerifyingAccount = false
                self.isRegistering = false
                self.isResumingOnboarding = false
                self.authState = .unauthenticated

                if signOut {
                    try? Auth.auth().signOut()
                    self.currentFirebaseUser = nil
                }

                // ✅ Thread-safe cleanup
                self.authQueue.async {
                    self._registrationState = .idle
                    self._isAuthProcessingEnabled = true
                    self._transitionLock = false
                }
            }
        }

        // ✅ NUEVA FUNCIÓN: Limpiar estado de registro thread-safe
        private func clearRegistrationState() {

            authQueue.async {
                self._registrationState = .idle
                self._isAuthProcessingEnabled = true
            }

            DispatchQueue.main.async {
                self.isRegistering = false
                self.isResumingOnboarding = false
                self.pendingAppleRegistrationEmail = nil
            }
        }

        func cancelOnboardingRegistration(
            deleteIncompleteAccount: Bool = false,
            signOut: Bool = true,
            completion: ((Result<Void, Error>) -> Void)? = nil
        ) {
            let finish: (Result<Void, Error>) -> Void = { [weak self] result in
                guard let self else { return }
                self.authQueue.async {
                    self._registrationState = .idle
                    self._isAuthProcessingEnabled = true
                    self._transitionLock = false
                }

                DispatchQueue.main.async {
                    self.isRegistering = false
                    self.isResumingOnboarding = false
                    self.pendingAppleRegistrationEmail = nil
                    self.isLoggedIn = false
                    self.currentUser = nil
                    self.isAccountDeactivated = false
                    self.deactivatedUserData = nil
                    self.isVerifyingAccount = false
                    self.authState = .unauthenticated
                    OnboardingDraftStore.clear()

                    if signOut {
                        try? Auth.auth().signOut()
                    }
                    self.currentFirebaseUser = nil
                    completion?(result)
                }
            }

            guard deleteIncompleteAccount, let user = Auth.auth().currentUser else {
                if deleteIncompleteAccount {
                    OnboardingDraftStore.clear()
                }
                finish(.success(()))
                return
            }

            let userId = user.uid

            Firestore.firestore().collection("users").document(userId).getDocument { [weak self] snapshot, error in
                guard let self else { return }

                if let error {
                    finish(.failure(error))
                    return
                }

                if snapshot?.exists == true {
                    finish(.success(()))
                    return
                }

                user.delete { deleteError in
                    if let deleteError {
                        finish(.failure(self.mapAuthError(deleteError)))
                    } else {
                        finish(.success(()))
                    }
                }
            }
        }

        // ✅ NUEVA FUNCIÓN: Verificar suspensión de usuario
        public func checkUserSuspension(userId: String, completion: @escaping (Bool, String?, Date?) -> Void) {

            // ✅ NUEVO: Si estamos offline, usar caché local o asumir que no está suspendido
        // para evitar esperas de timeout innecesarias.
        if !NetworkMonitor.shared.isConnected {
            completion(false, nil, nil)
            return
        }

        Firestore.firestore().collection("users").document(userId).getDocument { snapshot, _ in
                guard let data = snapshot?.data() else {
                    completion(false, nil, nil)
                    return
                }

                let isSuspended = data["isSuspended"] as? Bool ?? false

                if isSuspended {
                    // ✅ Verificar si la suspensión ya expiró
                    if let suspendedUntil = data["suspendedUntil"] as? Timestamp {
                        let expirationDate = suspendedUntil.dateValue()
                        if Date() > expirationDate {
                            // Suspensión expirada - reactivar usuario automáticamente
                            Firestore.firestore().collection("users").document(userId).updateData([
                                "isSuspended": false,
                                "suspendedUntil": FieldValue.delete(),
                                "suspensionReason": FieldValue.delete()
                            ]) { _ in }
                            completion(false, nil, nil)
                            return
                        } else {
                            // Suspensión aún válida
                            let reason = data["suspensionReason"] as? String
                            completion(true, reason, expirationDate)
                            return
                        }
                    } else {
                        // Suspensión sin fecha de expiración (permanente)
                        let reason = data["suspensionReason"] as? String
                        completion(true, reason, nil)
                        return
                    }
                }

                completion(false, nil, nil)
            }
        }

        // ✅ MODIFICAR: Completar registro con estado thread-safe
        @discardableResult
        func completeRegistration() -> Bool {
            guard let user = Auth.auth().currentUser else { return false }

            // ✅ THREAD-SAFE: Cambiar a estado de finalización y ACTIVAR LOCK
            authQueue.sync {
                self._registrationState = .completing
                self._isAuthProcessingEnabled = true
                self._transitionLock = true
            }

            DispatchQueue.main.async {

                self.handleRegistrationCompletion(user: user)
            }
            return true
        }

    // ✅ NUEVA FUNCIÓN: Completar registro para logins sociales (Apple)
    func completeSocialRegistration(
        username: String,
        interests: [String],
        profileImage: UIImage?,
        birthDate: Date,
        privacyPolicyAccepted: Bool,
        fallbackEmail: String? = nil,
        completion: @escaping (Result<Void, Error>) -> Void
    ) {
        guard privacyPolicyAccepted else {
            completion(.failure(NSError(domain: "", code: -1, userInfo: [NSLocalizedDescriptionKey: NSLocalizedString("auth.error.privacyPolicyRequired", comment: "Privacy policy required")])))
            return
        }
        guard MomentsAgePolicy.isEligibleForAccount(birthDate: birthDate) else {
            completion(.failure(NSError(domain: "", code: -1, userInfo: [NSLocalizedDescriptionKey: NSLocalizedString("auth.error.minimumAgeRequired", comment: "Minimum age required")])))
            return
        }
        // ✅ USAR AUTH DIRECTAMENTE: A veces el @Published currentFirebaseUser tarda un ciclo en actualizarse
        let firebaseUser = Auth.auth().currentUser

        guard let userId = firebaseUser?.uid else {
            completion(.failure(NSError(domain: "", code: -1, userInfo: [NSLocalizedDescriptionKey: "No se encontró el ID de usuario de Firebase"])))
            return
        }

        // Apple solo entrega el email en la primera autorización; en reintentos llega
        // el fallback introducido manualmente en el onboarding.
        guard let email = firebaseUser?.email ?? pendingAppleRegistrationEmail ?? fallbackEmail, !email.isEmpty else {
            completion(.failure(NSError(domain: "", code: -1, userInfo: [NSLocalizedDescriptionKey: NSLocalizedString("onboarding.apple.email.missing", comment: "Email required to finish registration")])))
            return
        }

        // 1. Upload imagen si hay
        uploadProfileImageIfNeeded(image: profileImage, userId: userId) { [weak self] profileImagePath in
            guard let self = self else { return }

            // 2. Crear usuario en Firestore
            self.firestoreService.createUser(
                userId: userId,
                username: username,
                email: email,
                interests: interests,
                profileImagePath: profileImagePath,
                birthDate: birthDate,
                privacyPolicyAccepted: privacyPolicyAccepted
            ) { error in
                if let error = error {
                    completion(.failure(error))
                } else {
                    // 3. Todo listo, devolver éxito
                // NO llamamos a completeRegistration() aquí. Dejamos que la Vista lo haga
                // para sincronizarlo con la animación (igual que en RegisterView).
                completion(.success(()))
                }
            }
        }
    }

    // ✅ REGISTRO CORREGIDO - Establecer flags SÍNCRONAMENTE antes de crear usuario
    func register(username: String, email: String, password: String, interests: [String], privacyPolicyAccepted: Bool, birthDate: Date, profileImage: UIImage?, completion: @escaping (Result<Void, Error>) -> Void) {
        guard privacyPolicyAccepted else {
            completion(.failure(NSError(domain: "", code: -1, userInfo: [NSLocalizedDescriptionKey: NSLocalizedString("auth.error.privacyPolicyRequired", comment: "Privacy policy required")])))
            return
        }
        guard MomentsAgePolicy.isEligibleForAccount(birthDate: birthDate) else {
            completion(.failure(NSError(domain: "", code: -1, userInfo: [NSLocalizedDescriptionKey: NSLocalizedString("auth.error.minimumAgeRequired", comment: "Minimum age required")])))
            return
        }


        // ✅ CRÍTICO: Establecer flags SÍNCRONAMENTE antes de cualquier operación
        authQueue.sync {
            self._registrationState = .registering
            self._isAuthProcessingEnabled = false
        }

        // ✅ CORREGIDO: usar async en lugar de sync para evitar deadlock
        DispatchQueue.main.async {
            self.isRegistering = true

        }

        OnboardingDraftStore.markStarted(context: .email)
        OnboardingDraftStore.update(
            step: 5,
            username: username,
            email: email,
            selectedInterests: interests,
            privacyPolicyAccepted: privacyPolicyAccepted
        )

        // ✅ Pequeño delay para asegurar que los flags se propaguen
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            // Verificar disponibilidad de username
            self.db.collection("usernames").document(username.lowercased()).getDocument { document, error in
                if let error = error {
                    DispatchQueue.main.async {
                        self.clearRegistrationState()
                        completion(.failure(error))
                    }
                    return
                }
                let existingUser = Auth.auth().currentUser
                let isResumingExistingAuth = existingUser?.email?.lowercased() == email.lowercased()
                let ownsUsername = isResumingExistingAuth && existingUser != nil
                    && (document?.data()?["userId"] as? String) == existingUser?.uid
                if document?.exists == true && !ownsUsername {
                    DispatchQueue.main.async {
                        self.clearRegistrationState()
                        completion(.failure(NSError(domain: "", code: -1, userInfo: [NSLocalizedDescriptionKey: NSLocalizedString("auth.error.usernameUnavailable", comment: "Username unavailable")])))
                    }
                    return
                }

                let finalizeRegistration: (User, String) -> Void = { user, userId in
                    OnboardingDraftStore.updateUID(userId)

                    self.uploadProfileImageIfNeeded(image: profileImage, userId: userId) { profileImagePath in
                        self.firestoreService.createUser(
                            userId: userId,
                            username: username,
                            email: email,
                            interests: interests,
                            profileImagePath: profileImagePath,
                            birthDate: birthDate,
                            privacyPolicyAccepted: privacyPolicyAccepted
                        ) { error in
                            DispatchQueue.main.async {
                                if let error = error {
                                    if !isResumingExistingAuth {
                                        user.delete { _ in }
                                        OnboardingDraftStore.update(firebaseUID: nil)
                                    }
                                    self.clearRegistrationState()
                                    completion(.failure(error))
                                } else {
                                    completion(.success(()))
                                }
                            }
                        }
                    }
                }

                if let existingUser, isResumingExistingAuth {
                    self.resolveAuthenticatedUserForRegistration(user: existingUser) { result in
                        DispatchQueue.main.async {
                            switch result {
                            case .failure(let error):
                                self.clearRegistrationState()
                                completion(.failure(error))
                            case .success(let resolution):
                                self.handleRegistrationSessionResolution(
                                    resolution,
                                    user: existingUser,
                                    finalizeRegistration: finalizeRegistration,
                                    completion: completion
                                )
                            }
                        }
                    }
                    return
                }

                // ✅ Crear usuario en Firebase Auth
                Auth.auth().createUser(withEmail: email, password: password) { result, error in
                    DispatchQueue.main.async {
                        if let error = error {
                            if AuthErrorCode(rawValue: (error as NSError).code) == .emailAlreadyInUse {
                                self.attemptResumeEmailRegistrationAfterConflict(
                                    email: email,
                                    password: password,
                                    username: username,
                                    interests: interests,
                                    profileImage: profileImage,
                                    finalizeRegistration: finalizeRegistration,
                                    completion: completion
                                )
                                return
                            }

                            self.clearRegistrationState()
                            completion(.failure(self.mapAuthError(error)))
                            return
                        }
                        guard let user = result?.user else {
                            self.clearRegistrationState()
                            completion(.failure(NSError(domain: "", code: -1, userInfo: [NSLocalizedDescriptionKey: NSLocalizedString("auth.error.userIdNotFound", comment: "User ID not found")])))
                            return
                        }

                        Self.sendVerificationEmail(to: user, name: username)
                        finalizeRegistration(user, user.uid)
                    }
                }
            }
        }
    }

    private func attemptResumeEmailRegistrationAfterConflict(
        email: String,
        password: String,
        username: String,
        interests: [String],
        profileImage: UIImage?,
        finalizeRegistration: @escaping (User, String) -> Void,
        completion: @escaping (Result<Void, Error>) -> Void
    ) {
        self.authQueue.sync {
            self._registrationState = .registering
            self._isAuthProcessingEnabled = false
        }

        DispatchQueue.main.async {
            self.isRegistering = true
            self.isResumingOnboarding = true
            self.resumingOnboardingContext = .email
        }

        Auth.auth().signIn(withEmail: email, password: password) { [weak self] authResult, error in
            guard let self else { return }

            if let error = error {
                self.clearRegistrationState()
                DispatchQueue.main.async {
                    self.isResumingOnboarding = false
                }

                let authCode = AuthErrorCode(rawValue: (error as NSError).code)
                if authCode == .wrongPassword || authCode == .invalidCredential {
                    completion(.failure(NSError(
                        domain: "AuthService",
                        code: -1,
                        userInfo: [NSLocalizedDescriptionKey: NSLocalizedString("auth.error.incompleteRegistrationWrongPassword", comment: "Wrong password for incomplete registration")]
                    )))
                } else {
                    completion(.failure(self.mapAuthError(error)))
                }
                return
            }

            guard let user = authResult?.user else {
                self.clearRegistrationState()
                completion(.failure(NSError(domain: "", code: -1, userInfo: [NSLocalizedDescriptionKey: NSLocalizedString("auth.error.userIdNotFound", comment: "User ID not found")])))
                return
            }

            self.resolveAuthenticatedUserForRegistration(user: user) { result in
                DispatchQueue.main.async {
                    switch result {
                    case .failure(let error):
                        self.clearRegistrationState()
                        completion(.failure(error))
                    case .success(let resolution):
                        self.handleRegistrationSessionResolution(
                            resolution,
                            user: user,
                            finalizeRegistration: finalizeRegistration,
                            completion: completion
                        )
                    }
                }
            }
        }
    }

        // ✅ NUEVA FUNCIÓN: Upload imagen con mejor control
        private func uploadProfileImageIfNeeded(image: UIImage?, userId: String, completion: @escaping (String?) -> Void) {
            guard let image = image else {
                completion(nil)
                return
            }

            StorageService().uploadProfileImage(userId: userId, image: image) { result in
                switch result {
                case .success(let url):
                    completion(url)
                case .failure:
                    completion(nil)
                }
            }
        }

        // ✅ Función de reactivación mejorada
        func reactivateAccount(completion: @escaping (Result<Void, Error>) -> Void) {
            guard let userId = currentFirebaseUser?.uid else {
                completion(.failure(NSError(domain: "", code: -1, userInfo: [NSLocalizedDescriptionKey: "Usuario no autenticado"])))
                return
            }


            // ✅ Mostrar estado de verificación
            DispatchQueue.main.async {
                self.isVerifyingAccount = true
                self.authState = .verifyingAccount
            }

            let accountService = AccountManagementService()
            accountService.reactivateAccount(userId: userId) { [weak self] result in
                switch result {
                case .success:
                    // ✅ IMPORTANTE: Forzar re-verificación del estado
                    self?.checkAccountStatus(userId: userId) { isActive, userData, _ in
                        DispatchQueue.main.async {
                            self?.isVerifyingAccount = false
                            if isActive, let userData = userData {
                                self?.isLoggedIn = true
                                self?.currentUser = userData
                                self?.isAccountDeactivated = false
                                self?.deactivatedUserData = nil
                                self?.authState = .authenticated

                                // ✅ NUEVO: Iniciar listener después de reactivación
                                self?.startSuspensionListener()

                            } else {
                                // Algo salió mal, mantener estado desactivado
                                self?.authState = .deactivated
                            }
                        }
                    }
                    completion(.success(()))
                case .failure(let error):
                    DispatchQueue.main.async {
                        self?.isVerifyingAccount = false
                        self?.authState = .deactivated
                    }
                    completion(.failure(error))
                }
            }
        }

        // ✅ NUEVA FUNCIÓN: Actualizar currentUser después de cambios
        func refreshCurrentUser() {
            guard let userId = currentFirebaseUser?.uid else {
                return
            }


            firestoreService.fetchUser(userId: userId) { [weak self] result in
                switch result {
                case .success(let appUser):
                    DispatchQueue.main.async {
                        self?.currentUser = appUser
                    }
                case .failure(_):
                    break
                }
            }
        }

        // ✅ NUEVA FUNCIÓN: Actualizar un campo específico del usuario
        func updateUserField<T: Codable>(_ field: String, value: T, completion: @escaping (Bool) -> Void) {
            guard let userId = currentUser?.id else {
                completion(false)
                return
            }

            db.collection("users").document(userId).updateData([
                field: value,
                "updatedAt": FieldValue.serverTimestamp()
            ]) { [weak self] error in
                if error == nil {
                    // Refrescar usuario después de actualización exitosa
                    DispatchQueue.main.async {
                        self?.refreshCurrentUser()
                    }
                    completion(true)
                } else {
                    completion(false)
                }
            }
        }

        func checkUsernameAvailability(username: String, interests: [String], completion: @escaping (Bool, [String]?) -> Void) {
            let cleanUsername = username.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)

            guard !cleanUsername.isEmpty else {
                completion(true, nil)
                return
            }

            db.collection("usernames").document(cleanUsername).getDocument { document, error in
                if error != nil {
                    completion(false, nil)
                    return
                }

                if !(document?.exists ?? false) {
                    completion(true, nil)
                } else {
                    // Generar sugerencias personalizadas
                    var suggestions: [String] = []

                    // Sugerencias basadas en intereses si están disponibles
                    if !interests.isEmpty {
                        let randomInterest = interests.randomElement()!.lowercased().replacingOccurrences(of: " ", with: "")
                        suggestions.append("\(cleanUsername)_\(randomInterest)")
                    }

                    // Sugerencias con números
                    suggestions.append("\(cleanUsername)\(Int.random(in: 100...999))")
                    suggestions.append("\(cleanUsername)_\(Int.random(in: 10...99))")

                    // Sugerencia con "moments"
                    suggestions.append("\(cleanUsername).moments")

                    // Limitar a 4 sugerencias
                    completion(false, Array(suggestions.prefix(4)))
                }
            }
        }

        func resetPassword(email: String, completion: @escaping (Result<Void, Error>) -> Void) {
            let clean = email.trimmingCharacters(in: .whitespacesAndNewlines)
            Functions.functions(region: "europe-southwest1")
                .httpsCallable("sendAccountEmail")
                .call(["kind": "reset", "email": clean, "locale": Self.accountEmailLocale]) { [weak self] _, error in
                    guard let self else { return }
                    if error == nil {
                        completion(.success(()))
                        return
                    }
                    // Función caída o sin desplegar: correo estándar de Firebase Auth.
                    Auth.auth().sendPasswordReset(withEmail: clean) { error in
                        if let error = error {
                            completion(.failure(self.mapAuthError(error)))
                        } else {
                            completion(.success(()))
                        }
                    }
                }
        }

        func fetchAvailableInterests(completion: @escaping (Result<[String], Error>) -> Void) {
            firestoreService.fetchAvailableInterests(completion: completion)
        }

        func logout() {
            if let userId = Auth.auth().currentUser?.uid {
                RealLoginActivityService.shared.markCurrentSessionSignedOut(userId: userId)
            }

            // ✅ Detener listener antes de cerrar sesión
            stopSuspensionListener()
            PrivateAccountStore.shared.stop()

            // ✅ Marcar live location como detenida en servidor mientras las
            // credenciales son válidas; luego completar el cierre de sesión.
            Task { @MainActor in
                await LiveLocationSharingService.shared.endActiveSessionForSignOut()
                // La baja del topic necesita el token: va antes de soltar el dispositivo.
                YearRecapService.shared.resetOnSignOut()
                await FCMTokenService.shared.releaseDevice()
                self.finalizeLogout()
                FCMTokenService.shared.finishDeviceRelease()
            }
        }

        private func finalizeLogout() {
            InAppNotificationService.shared.stopListening()
            if let userId = Auth.auth().currentUser?.uid {
                ChatService.shared.removeConversationsListener(for: userId)
            }

            do {
                try Auth.auth().signOut()

                // ✅ Forzar limpieza inmediata del estado
                DispatchQueue.main.async {
                    PrivateAccountStore.shared.stop()
                    self.currentFirebaseUser = nil
                    self.isLoggedIn = false
                    self.currentUser = nil

                    // ✅ NUEVO: Limpiar también estados de suspensión/desactivación
                    self.isAccountDeactivated = false
                    self.deactivatedUserData = nil
                    self.isVerifyingAccount = false
                    self.authState = .unauthenticated
                    self.isRegistering = false

                    // ✅ Thread-safe cleanup
                    self.authQueue.async {
                        self._registrationState = .idle
                        self._isAuthProcessingEnabled = true
                    }

                    // ✅ Forzar notificación de cambios
                    self.objectWillChange.send()

                }

            } catch {

                // ✅ Incluso si Firebase falla, limpiar estado local
                DispatchQueue.main.async {
                    self.currentFirebaseUser = nil
                    self.isLoggedIn = false
                    self.currentUser = nil
                    self.isAccountDeactivated = false
                    self.deactivatedUserData = nil
                    self.isVerifyingAccount = false
                    self.authState = .unauthenticated
                    self.isRegistering = false

                    // ✅ Thread-safe cleanup
                    self.authQueue.async {
                        self._registrationState = .idle
                        self._isAuthProcessingEnabled = true
                    }

                    self.objectWillChange.send()

                }
            }
        }

        private nonisolated func mapAuthError(_ error: Error) -> Error {
            let nsError = error as NSError
            let errorMessage: String
            let rawDescription = nsError.localizedDescription.lowercased()

            switch AuthErrorCode(rawValue: nsError.code) {
            case .emailAlreadyInUse:
                errorMessage = NSLocalizedString("auth.error.emailInUse", comment: "Email already registered")
            case .invalidEmail:
                errorMessage = NSLocalizedString("auth.error.invalidEmail", comment: "Invalid email")
            case .wrongPassword:
                errorMessage = NSLocalizedString("auth.error.wrongPassword", comment: "Wrong password")
            case .userNotFound:
                errorMessage = NSLocalizedString("auth.error.userNotFound", comment: "User not found")
            case .weakPassword:
                errorMessage = NSLocalizedString("auth.error.weakPassword", comment: "Weak password")
            case .networkError:
                errorMessage = NSLocalizedString("auth.error.network", comment: "Network error")
            case .tooManyRequests:
                errorMessage = NSLocalizedString("auth.error.tooManyRequests", comment: "Too many requests")
            case .invalidCredential:
                errorMessage = NSLocalizedString("auth.error.invalidCredentials", comment: "Invalid credentials")
            case .userDisabled:
                errorMessage = NSLocalizedString("auth.error.userDisabled", comment: "User disabled")
            case .requiresRecentLogin:
                errorMessage = NSLocalizedString("settings.security.appleId.error.requiresRecentLogin", comment: "Recent login required to unlink Apple ID")
            default:
                // ✅ Mensaje más user-friendly basado en el contenido del error
                if rawDescription.contains("malformed") || rawDescription.contains("expired") || rawDescription.contains("invalid credential") {
                    errorMessage = NSLocalizedString("auth.error.invalidCredentials", comment: "Invalid credentials")
                } else if rawDescription.contains("password") || rawDescription.contains("contraseña") || rawDescription.contains("contrasenya") {
                    errorMessage = NSLocalizedString("auth.error.wrongPassword", comment: "Wrong password")
                } else if rawDescription.contains("user") || rawDescription.contains("usuario") || rawDescription.contains("usuari") || rawDescription.contains("not found") {
                    errorMessage = NSLocalizedString("auth.error.userNotFound", comment: "User not found")
                } else if rawDescription.contains("network") || rawDescription.contains("conexión") || rawDescription.contains("connexió") || rawDescription.contains("connection") {
                    errorMessage = NSLocalizedString("auth.error.network", comment: "Network error")
                } else {
                    errorMessage = NSLocalizedString("auth.error.generic", comment: "Generic login error")
                }
            }

            return NSError(domain: "", code: nsError.code, userInfo: [NSLocalizedDescriptionKey: errorMessage])
        }

    // MARK: - Sign in with Apple Logic

    func startAppleSignIn() -> String {
        let nonce = randomNonceString()
        currentNonce = nonce
        return sha256(nonce)
    }

    // ✅ NUEVA FUNCIÓN: Vincular cuenta existente con Apple
    func linkWithApple(idToken: String, nonce: String, completion: @escaping (Result<Void, Error>) -> Void) {
        let credential = OAuthProvider.credential(providerID: .apple, idToken: idToken, rawNonce: nonce)

        Auth.auth().currentUser?.link(with: credential) { [weak self] authResult, error in
            if let error = error {
                completion(.failure(self?.mapAuthError(error) ?? error))
            } else {
                // Actualizar usuario interno para reflejar los nuevos providerData
                DispatchQueue.main.async {
                    self?.currentFirebaseUser = authResult?.user
                    completion(.success(()))
                }
            }
        }
    }

    func refreshLinkedProviders(completion: (() -> Void)? = nil) {
        guard let user = Auth.auth().currentUser else {
            currentFirebaseUser = nil
            completion?()
            return
        }

        user.reload { [weak self] _ in
            DispatchQueue.main.async {
                self?.currentFirebaseUser = Auth.auth().currentUser
                completion?()
            }
        }
    }

    func reauthenticateWithApple(idToken: String, nonce: String, completion: @escaping (Result<Void, Error>) -> Void) {
        guard let user = Auth.auth().currentUser else {
            completion(.failure(NSError(
                domain: "",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: NSLocalizedString("auth.error.userNotFound", comment: "User not found")]
            )))
            return
        }

        let credential = OAuthProvider.credential(providerID: .apple, idToken: idToken, rawNonce: nonce)
        user.reauthenticate(with: credential) { [weak self] _, error in
            DispatchQueue.main.async {
                if let error {
                    completion(.failure(self?.mapAuthError(error) ?? error))
                } else {
                    completion(.success(()))
                }
            }
        }
    }

    func updateAccountEmail(_ email: String, completion: @escaping (Result<Void, Error>) -> Void) {
        guard let user = Auth.auth().currentUser else {
            completion(.failure(NSError(
                domain: "",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: NSLocalizedString("auth.error.userNotFound", comment: "User not found")]
            )))
            return
        }

        let normalizedEmail = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard Self.isValidEmail(normalizedEmail) else {
            completion(.failure(NSError(
                domain: "",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: NSLocalizedString("auth.error.invalidEmail", comment: "Invalid email")]
            )))
            return
        }

        if Self.isApplePrivateRelayEmail(normalizedEmail) {
            completion(.failure(NSError(
                domain: "",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: NSLocalizedString("settings.security.password.relayNotAllowed", comment: "Relay email not allowed")]
            )))
            return
        }

        user.updateEmail(to: normalizedEmail) { [weak self] error in
            DispatchQueue.main.async {
                if let error {
                    completion(.failure(self?.mapAuthError(error) ?? error))
                    return
                }

                self?.currentFirebaseUser = Auth.auth().currentUser
                Self.sendVerificationEmail(to: user)
                self?.updateUserField("email", value: normalizedEmail) { _ in }
                completion(.success(()))
            }
        }
    }

    func linkPassword(email: String, password: String, completion: @escaping (Result<Void, Error>) -> Void) {
        guard let user = Auth.auth().currentUser else {
            completion(.failure(NSError(
                domain: "",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: NSLocalizedString("auth.error.userNotFound", comment: "User not found")]
            )))
            return
        }

        guard !isPasswordLinked else {
            completion(.failure(NSError(
                domain: "",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: NSLocalizedString("settings.security.password.alreadySet", comment: "Password already set")]
            )))
            return
        }

        let normalizedEmail = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard Self.isValidEmail(normalizedEmail) else {
            completion(.failure(NSError(
                domain: "",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: NSLocalizedString("auth.error.invalidEmail", comment: "Invalid email")]
            )))
            return
        }

        if Self.isApplePrivateRelayEmail(normalizedEmail) {
            completion(.failure(NSError(
                domain: "",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: NSLocalizedString("settings.security.password.relayNotAllowed", comment: "Relay email not allowed")]
            )))
            return
        }

        let credential = EmailAuthProvider.credential(withEmail: normalizedEmail, password: password)
        user.link(with: credential) { [weak self] authResult, error in
            DispatchQueue.main.async {
                if let error {
                    completion(.failure(self?.mapAuthError(error) ?? error))
                } else {
                    self?.currentFirebaseUser = authResult?.user
                    completion(.success(()))
                }
            }
        }
    }

    func unlinkFromApple(completion: @escaping (Result<Void, Error>) -> Void) {
        guard let user = Auth.auth().currentUser else {
            completion(.failure(NSError(
                domain: "",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: NSLocalizedString("auth.error.userNotFound", comment: "User not found")]
            )))
            return
        }

        guard canUnlinkApple else {
            completion(.failure(NSError(
                domain: "",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: NSLocalizedString("settings.security.appleId.error.noAlternative", comment: "Cannot unlink Apple ID without another sign-in method")]
            )))
            return
        }

        user.unlink(fromProvider: "apple.com") { [weak self] updatedUser, error in
            if let error = error {
                completion(.failure(self?.mapAuthError(error) ?? error))
            } else {
                DispatchQueue.main.async {
                    self?.currentFirebaseUser = updatedUser
                    completion(.success(()))
                }
            }
        }
    }

    func signInWithApple(idToken: String, nonce: String, fullName: String?, email: String?, completion: @escaping (Result<Bool, Error>) -> Void) {
        if let email, !email.isEmpty {
            pendingAppleRegistrationEmail = email
        }

        // 1. ACTIVAR LOCK: Silenciar listener global inmediatamente
        authQueue.async {
            self._transitionLock = true
        }

        let credential = OAuthProvider.credential(providerID: .apple, idToken: idToken, rawNonce: nonce)

        Auth.auth().signIn(with: credential) { [weak self] authResult, error in
            guard let self = self else { return }

            if let error = error {
                // Liberar lock en error
                self.authQueue.async { self._transitionLock = false }
                completion(.failure(self.mapAuthError(error)))
                return
            }

            guard let user = authResult?.user else {
                self.authQueue.async { self._transitionLock = false }
                completion(.failure(NSError(domain: "", code: -1, userInfo: [NSLocalizedDescriptionKey: "Auth failed"])))
                return
            }


            // Verificar si el usuario ya existe en Firestore
            // El lock sigue activo, por lo que el listener global ignorará los eventos de Auth
            self.checkAccountStatus(userId: user.uid, allowMissingProfile: true) { isActive, userData, isSuspended in
                DispatchQueue.main.async {
                    if isSuspended {
                        // Usuario existente suspendido: no debe entrar al flujo de registro social.
                        self.isLoggedIn = false
                        self.currentUser = nil
                        self.currentFirebaseUser = user
                        self.isAccountDeactivated = false
                        self.deactivatedUserData = nil
                        self.isRegistering = false
                        self.isVerifyingAccount = false
                        self.authQueue.async { self._transitionLock = false }
                        completion(.success(false))
                        return
                    }

                    if isActive, let userData = userData {
                        // USUARIO EXISTENTE: Login normal MANUAL
                        // Hidratamos el estado nosotros mismos para saltarnos el listener
                        self.saveCachedAccountStatus(userId: user.uid, decision: .allowed)
                        LocalPersistenceService.shared.saveCurrentUser(userData)
                        self.isLoggedIn = true
                        self.currentUser = userData
                        self.currentFirebaseUser = user
                        self.isAccountDeactivated = false
                        self.deactivatedUserData = nil
                        self.authState = .authenticated

                        // Iniciar listeners
                        self.startSuspensionListener()

                        // Liberar lock ahora que el estado es consistente
                        self.authQueue.async { self._transitionLock = false }

                        completion(.success(true))
                    } else if let userData = userData {
                        // Usuario existente desactivado: mostrar pantalla de cuenta en reposo.
                        self.saveCachedAccountStatus(userId: user.uid, decision: .deactivated)
                        self.isLoggedIn = false
                        self.currentUser = nil
                        self.currentFirebaseUser = user
                        self.isAccountDeactivated = true
                        self.deactivatedUserData = userData
                        self.isRegistering = false
                        self.isVerifyingAccount = false
                        self.authState = .deactivated
                        self.authQueue.async { self._transitionLock = false }
                        completion(.success(false))
                    } else {
                        // USUARIO NUEVO: Preparar registro
                        // 1. Establecer flags de registro PROTEGIDOS
                        self.authQueue.async {
                            self._registrationState = .registering
                            self._isAuthProcessingEnabled = false

                            // 2. Transición atómica: Cambiamos de Lock -> Registering
                            // Al quitar el lock, ya estamos en .registering, así que el listener seguirá bloqueado
                            self._transitionLock = false
                        }

                        self.isRegistering = true
                        self.resumingOnboardingContext = .apple
                        self.currentFirebaseUser = user
                        OnboardingDraftStore.markStarted(
                            context: .apple,
                            firebaseUID: user.uid,
                            pendingAppleEmail: user.email
                        )

                        completion(.success(false))
                    }
                }
            }
        }
    }

    private func randomNonceString(length: Int = 32) -> String {
        precondition(length > 0)
        let charset: [Character] = Array("0123456789ABCDEFGHIJKLMNOPQRSTUVXYZabcdefghijklmnopqrstuvwxyz-._")
        var result = ""
        var remainingLength = length

        while remainingLength > 0 {
            let randoms: [UInt8] = (0..<16).map { _ in UInt8.random(in: 0...255) }

            randoms.forEach { random in
                if remainingLength == 0 { return }

                if random < charset.count {
                    result.append(charset[Int(random)])
                    remainingLength -= 1
                }
            }
        }

        return result
    }

    private func sha256(_ input: String) -> String {
        let inputData = Data(input.utf8)
        let hashedData = SHA256.hash(data: inputData)
        let hashString = hashedData.compactMap { String(format: "%02x", $0) }.joined()
        return hashString
    }

    // MARK: - Passkey Custom Token Login

    func signInWithPasskeyToken(_ customToken: String, completion: @escaping (Result<Void, Error>) -> Void) {
        // 1. ACTIVAR LOCK para evitar listeners
        authQueue.async {
            self._transitionLock = true
        }

        Auth.auth().signIn(withCustomToken: customToken) { [weak self] authResult, error in
            guard let self = self else { return }

            if let error = error {
                self.authQueue.async { self._transitionLock = false }
                completion(.failure(self.mapAuthError(error)))
                return
            }

            guard let user = authResult?.user else {
                self.authQueue.async { self._transitionLock = false }
                completion(.failure(NSError(domain: "", code: -1, userInfo: [NSLocalizedDescriptionKey: "Auth failed"])))
                return
            }

            // Reutilizamos el check para asegurarnos de que la cuenta sigue activa
            self.checkAccountStatus(userId: user.uid) { isActive, userData, isSuspended in
                DispatchQueue.main.async {
                    if isSuspended {
                        self.isLoggedIn = false
                        self.currentUser = nil
                        self.currentFirebaseUser = user
                        self.isAccountDeactivated = false
                        self.authQueue.async { self._transitionLock = false }
                        completion(.failure(NSError(domain: "", code: 403, userInfo: [NSLocalizedDescriptionKey: "Cuenta suspendida"])))
                        return
                    }

                    if isActive, let userData = userData {
                        self.saveCachedAccountStatus(userId: user.uid, decision: .allowed)
                        LocalPersistenceService.shared.saveCurrentUser(userData)
                        self.isLoggedIn = true
                        self.currentUser = userData
                        self.currentFirebaseUser = user
                        self.authState = .authenticated

                        self.startSuspensionListener()

                        self.authQueue.async { self._transitionLock = false }
                        completion(.success(()))
                    } else if let userData = userData {
                        self.saveCachedAccountStatus(userId: user.uid, decision: .deactivated)
                        self.isLoggedIn = false
                        self.isAccountDeactivated = true
                        self.deactivatedUserData = userData
                        self.authState = .deactivated
                        self.authQueue.async { self._transitionLock = false }
                        completion(.failure(NSError(domain: "", code: 403, userInfo: [NSLocalizedDescriptionKey: "Cuenta desactivada"])))
                    } else {
                        // Un Passkey no debería llegar aquí si el usuario no tiene cuenta,
                        // ya que requerimos que ya esté logueado para registrar el passkey.
                        self.authQueue.async { self._transitionLock = false }
                        completion(.failure(NSError(domain: "", code: 404, userInfo: [NSLocalizedDescriptionKey: "Datos de usuario no encontrados en Firestore"])))
                    }
                }
            }
        }
    }
}
