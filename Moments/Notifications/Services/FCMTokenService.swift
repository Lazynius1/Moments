import Foundation
import FirebaseMessaging
import FirebaseAuth
import FirebaseFirestore

class FCMTokenService {
    static let shared = FCMTokenService()
    private init() {}
    
    // ✅ NUEVO: Contador de reintentos por userId para evitar loops infinitos
    private var retryCount: [String: Int] = [:]
    /// Al borrar el token, Firebase genera otro enseguida: no debe guardarse en la cuenta que sale.
    private var isReleasingDevice = false
    private static let releaseTimeoutNanos: UInt64 = 3_000_000_000
    
    // ✅ MEJORADO: Método centralizado con límite de reintentos
    func updateFCMToken() {
        guard !isReleasingDevice, let userId = Auth.auth().currentUser?.uid else {
            return
        }
        
        // ✅ NUEVO: Límite de 3 reintentos por usuario
        let currentRetries = retryCount[userId] ?? 0
        if currentRetries >= 3 {
            return
        }
        
        // ✅ NUEVO: Incrementar contador de reintentos
        retryCount[userId] = currentRetries + 1
        
        // ✅ VERIFICAR que APNs token esté configurado
        let apnsToken = Messaging.messaging().apnsToken
        if apnsToken == nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                self.updateFCMToken()
            }
            return
        }
        
        Messaging.messaging().token { [weak self] token, error in
            if error != nil {
                // Reintentar después de 5 segundos si falla
                DispatchQueue.main.asyncAfter(deadline: .now() + 5.0) {
                    self?.updateFCMToken()
                }
            } else if let token = token {
                self?.saveFCMToken(token: token, userId: userId)
                
                // ✅ NUEVO: Resetear contador de reintentos en éxito
                self?.retryCount[userId] = 0
            }
        }
    }
    
    // ✅ MÉTODO PÚBLICO para guardar token directamente (llamado desde AppDelegate)
    func saveFCMTokenDirectly(token: String, userId: String) {
        saveFCMToken(token: token, userId: userId)
    }
    
    // ✅ MÉTODO PRIVADO para guardar en Firestore
    private func saveFCMToken(token: String, userId: String) {
        guard !isReleasingDevice, Auth.auth().currentUser?.uid == userId else { return }
        let userData: [String: Any] = [
            "fcmToken": token,
            "fcmTokenUpdatedAt": FieldValue.serverTimestamp(),
            "deviceInfo": [
                "model": UIDevice.current.model,
                "systemVersion": UIDevice.current.systemVersion,
                "appVersion": Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown"
            ]
        ]
        
        let db = Firestore.firestore()
        let userRef = db.collection("users").document(userId)
        let batch = db.batch()
        batch.updateData(userData, forDocument: userRef)
        // Copia del token en el documento privado
        batch.setData([
            "fcmToken": token,
            "updatedAt": FieldValue.serverTimestamp()
        ], forDocument: userRef.collection("private").document("account"), merge: true)
        batch.commit { error in
            if error != nil {
                // ✅ RETRY: Intentar de nuevo en 30 segundos
                DispatchQueue.main.asyncAfter(deadline: .now() + 30) {
                    FCMTokenService.shared.updateFCMToken()
                }
            }
        }
    }
    
    /// Suelta este dispositivo antes de cerrar sesión, para que los avisos de la cuenta
    /// dejen de llegar aquí. Hay que esperarla con la sesión todavía abierta; sin red
    /// no bloquea la salida más de unos segundos.
    @MainActor
    func releaseDevice() async {
        guard let userId = Auth.auth().currentUser?.uid else { return }
        isReleasingDevice = true
        let deviceToken = Messaging.messaging().fcmToken

        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            var finished = false
            let finish = { @MainActor in
                guard !finished else { return }
                finished = true
                continuation.resume()
            }
            Task { @MainActor in
                async let cleared: Void = Self.clearStoredToken(deviceToken, userId: userId)
                async let deleted: Void? = try? await Messaging.messaging().deleteToken()
                _ = await (cleared, deleted)
                finish()
            }
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: Self.releaseTimeoutNanos)
                finish()
            }
        }
    }

    /// Tras cerrar sesión: la próxima cuenta vuelve a registrar su token.
    @MainActor
    func finishDeviceRelease() {
        isReleasingDevice = false
    }

    /// La cuenta guarda un solo token: si ya es el de otro dispositivo, no se toca.
    private static func clearStoredToken(_ deviceToken: String?, userId: String) async {
        guard let deviceToken else { return }
        let db = Firestore.firestore()
        let userRef = db.collection("users").document(userId)
        guard let stored = try? await userRef.getDocument().get("fcmToken") as? String,
              stored == deviceToken else { return }

        let batch = db.batch()
        batch.updateData([
            "fcmToken": FieldValue.delete(),
            "fcmTokenUpdatedAt": FieldValue.serverTimestamp()
        ], forDocument: userRef)
        batch.setData([
            "fcmToken": FieldValue.delete(),
            "updatedAt": FieldValue.serverTimestamp()
        ], forDocument: userRef.collection("private").document("account"), merge: true)
        try? await batch.commit()
    }
}
