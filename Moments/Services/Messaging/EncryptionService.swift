// MARK: - 📊 ENHANCED SUPPORTING TYPES
struct EncryptionMetrics {
    var successfulEncryptions: Int = 0
    var successfulDecryptions: Int = 0
    var encryptionErrors: Int = 0
    var decryptionErrors: Int = 0
    var cacheHits: Int = 0
    var keychainHits: Int = 0
    var firestoreHits: Int = 0
    var firestoreErrors: Int = 0
    var newKeysCreated: Int = 0
    var keyRotations: Int = 0
    var batchPreloadRequests: Int = 0
    var averagePreloadTime: Double = 0.0
    var initializationErrors: Int = 0
    var toggleEvents: Int = 0
    var fullResets: Int = 0
    var cacheLoadTime: Double = 0.0
    var totalKeysLoaded: Int = 0
    var lastError: String?
    
    var totalOperations: Int {
        successfulEncryptions + successfulDecryptions + encryptionErrors + decryptionErrors
    }
    
    var successRate: Double {
        guard totalOperations > 0 else { return 1.0 }
        return Double(successfulEncryptions + successfulDecryptions) / Double(totalOperations)
    }
    
    var cacheEfficiency: Double {
        let totalHits = cacheHits + keychainHits + firestoreHits
        guard totalHits > 0 else { return 0.0 }
        return Double(cacheHits) / Double(totalHits)
    }
}

struct KeychainStatistics {
    let userKeysInKeychain: Int
    let conversationKeysInKeychain: Int
    let otherKeysInKeychain: Int
    let totalSizeBytes: Int
    let userKeysInCache: Int
    let conversationKeysInCache: Int
    
    init(userKeysInKeychain: Int = 0, conversationKeysInKeychain: Int = 0, otherKeysInKeychain: Int = 0, totalSizeBytes: Int = 0, userKeysInCache: Int = 0, conversationKeysInCache: Int = 0) {
        self.userKeysInKeychain = userKeysInKeychain
        self.conversationKeysInKeychain = conversationKeysInKeychain
        self.otherKeysInKeychain = otherKeysInKeychain
        self.totalSizeBytes = totalSizeBytes
        self.userKeysInCache = userKeysInCache
        self.conversationKeysInCache = conversationKeysInCache
    }
    
    var totalKeysInKeychain: Int {
        userKeysInKeychain + conversationKeysInKeychain + otherKeysInKeychain
    }
    
    var totalKeysInCache: Int {
        userKeysInCache + conversationKeysInCache
    }
    
    var cacheToKeychainRatio: Double {
        guard totalKeysInKeychain > 0 else { return 0.0 }
        return Double(totalKeysInCache) / Double(totalKeysInKeychain)
    }
    
    var formattedSize: String {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useBytes, .useKB, .useMB]
        return formatter.string(fromByteCount: Int64(totalSizeBytes))
    }
    
    var healthStatus: String {
        if cacheToKeychainRatio > 0.9 {
            return "✅ Excelente sincronización"
        } else if cacheToKeychainRatio > 0.7 {
            return "⚠️ Buena sincronización"
        } else {
            return "❌ Baja sincronización"
        }
    }
}

struct CacheStatistics {
    let userKeysCached: Int
    let conversationKeysCached: Int
    let expiredKeys: Int
    let activePreloadTasks: Int
}

struct DetailedEncryptionInfo {
    let isEnabled: Bool
    let status: EncryptionStatus
    let userKeysCount: Int
    let conversationKeysCount: Int
    let hasValidMasterKey: Bool
    let metrics: EncryptionMetrics
    let cacheStatistics: CacheStatistics
    let keyVersions: [String: Int]
    
    var statusDescription: String {
        if !isEnabled {
            return "🔒 Encriptación deshabilitada"
        }
        
        switch status {
        case .ready:
            return "✅ Activa y funcionando (\(String(format: "%.1f", metrics.successRate * 100))% éxito)"
        case .initializing:
            return "⏳ Inicializando sistema de encriptación..."
        case .degraded(let issue):
            return "⚠️ Funcionando con problemas: \(issue) (\(String(format: "%.1f", metrics.successRate * 100))% éxito)"
        case .error(let message):
            return "❌ Error: \(message)"
        }
    }
    
    var performanceReport: String {
        return """
        📊 Reporte de Rendimiento:
        • Operaciones totales: \(metrics.totalOperations)
        • Tasa de éxito: \(String(format: "%.1f", metrics.successRate * 100))%
        • Eficiencia de caché: \(String(format: "%.1f", metrics.cacheEfficiency * 100))%
        • Claves en caché: \(cacheStatistics.userKeysCached + cacheStatistics.conversationKeysCached)
        • Tiempo promedio de precarga: \(String(format: "%.2f", metrics.averagePreloadTime))s
        • Rotaciones de claves: \(metrics.keyRotations)
        """
    }
}

// MARK: - 🔄 ENHANCED STATUS ENUM
enum EncryptionStatus: Equatable {
    case ready
    case initializing
    case degraded(String) // Funcionando pero con problemas
    case error(String)
    
    var description: String {
        switch self {
        case .ready:
            return "Listo"
        case .initializing:
            return "Inicializando..."
        case .degraded(let issue):
            return "Funcionando (⚠️ \(issue))"
        case .error(let message):
            return "Error: \(message)"
        }
    }
    
    var isOperational: Bool {
        switch self {
        case .ready, .degraded:
            return true
        case .initializing, .error:
            return false
        }
    }
}

// MARK: - 🚨 ENHANCED ERROR HANDLING
enum EncryptionError: LocalizedError, Equatable {
    case invalidInput
    case encryptionFailed
    case decryptionFailed
    case peerKeyUnavailable
    case invalidPIN
    case recoveryLocked(TimeInterval)
    case keychainError(String)
    case keyNotFound
    case timeout
    case networkError(String)
    case keyCorrupted
    case versionMismatch(String)
    case concurrencyError
    case quotaExceeded
    case migrationExpired
    case migrationConsumed
    case migrationInvalid
    
    var errorDescription: String? {
        switch self {
        case .invalidInput:
            return "Datos de entrada inválidos para encriptación"
        case .encryptionFailed:
            return NSLocalizedString("chat.error.encryptionFailed", comment: "Message could not be encrypted, send aborted")
        case .decryptionFailed:
            return "Error en el proceso de desencriptación"
        case .peerKeyUnavailable:
            return NSLocalizedString("chat.error.peerKeyUnavailable", comment: "Recipient has no active encryption keys yet, send blocked")
        case .invalidPIN:
            return NSLocalizedString("chatRecovery.error.invalidPin", comment: "Incorrect recovery PIN")
        case .recoveryLocked(let remainingSeconds):
            let totalSeconds = max(1, Int(ceil(remainingSeconds)))
            let minutes = totalSeconds / 60
            let seconds = totalSeconds % 60
            return String(
                format: NSLocalizedString("chatRecovery.error.locked", comment: "Recovery locked"),
                String(format: "%d:%02d", minutes, seconds)
            )
        case .keychainError(let message):
            return "Error en Keychain: \(message)"
        case .keyNotFound:
            return "Clave de encriptación no encontrada"
        case .timeout:
            return "Timeout al obtener clave de encriptación"
        case .networkError(let message):
            return "Error de red: \(message)"
        case .keyCorrupted:
            return "Clave de encriptación corrompida"
        case .versionMismatch(let version):
            return "Versión de clave incompatible: \(version)"
        case .concurrencyError:
            return "Error de concurrencia en acceso a claves"
        case .quotaExceeded:
            return "Cuota de operaciones excedida"
        case .migrationExpired:
            return NSLocalizedString("chatRecovery.error.migrationExpired", comment: "Migration code expired")
        case .migrationConsumed:
            return NSLocalizedString("chatRecovery.error.migrationConsumed", comment: "Migration code already used")
        case .migrationInvalid:
            return NSLocalizedString("chatRecovery.error.migrationInvalid", comment: "Invalid migration code")
        }
    }
    
    var recoverySuggestion: String? {
        switch self {
        case .keyCorrupted, .versionMismatch:
            return "Intenta rotar la clave de la conversación"
        case .invalidPIN:
            return NSLocalizedString("chatRecovery.error.invalidPinSuggestion", comment: "Verify the recovery PIN and try again")
        case .recoveryLocked:
            return NSLocalizedString("chatRecovery.error.lockedSuggestion", comment: "Wait before retrying the recovery PIN")
        case .timeout, .networkError:
            return "Verifica tu conexión a internet"
        case .keychainError:
            return "Reinicia la app e intenta de nuevo"
        case .quotaExceeded:
            return "Espera unos minutos antes de intentar de nuevo"
        default:
            return "Contacta soporte si el problema persiste"
        }
    }
    
    var severity: ErrorSeverity {
        switch self {
        case .keyCorrupted, .versionMismatch:
            return .high
        case .keychainError, .concurrencyError:
            return .medium
        case .timeout, .networkError:
            return .low
        default:
            return .medium
        }
    }
}

enum ErrorSeverity {
    case low, medium, high
    
    var emoji: String {
        switch self {
        case .low: return "⚠️"
        case .medium: return "🚨"
        case .high: return "🔥"
        }
    }
}

// MARK: - 🎯 EXTENSION para Better UX
extension EncryptionService {
    
    /// 🚀 Encrypt multiple messages in batch for better performance
    func encryptChatMessagesBatch(_ messages: [(text: String, conversationId: String)]) async -> [String?] {
        await withTaskGroup(of: (Int, String?).self, returning: [String?].self) { group in
            
            for (index, message) in messages.enumerated() {
                group.addTask {
                    let encrypted = try? await self.encryptChatMessage(message.text, for: message.conversationId)
                    return (index, encrypted)
                }
            }
            
            var results: [String?] = Array(repeating: nil, count: messages.count)
            for await (index, encrypted) in group {
                results[index] = encrypted
            }
            
            await updateMetrics { $0.successfulEncryptions += results.compactMap { $0 }.count }
            return results
        }
    }
    
    /// 🔍 Health check for encryption system
    func performHealthCheck() async -> EncryptionHealthReport {
        var report = EncryptionHealthReport()
        
        // Test master key
        report.masterKeyStatus = masterKey != nil ? .healthy : .unhealthy("Master key missing")
        
        // Test cache performance
        let cacheTestStart = Date()
        let testConversationId = "health_check_test"
        
        do {
            _ = try await getConversationKey(for: testConversationId)
            report.cachePerformance = Date().timeIntervalSince(cacheTestStart)
            await deleteConversationKeys(for: testConversationId)
        } catch {
            report.cachePerformance = -1
            report.lastError = error.localizedDescription
        }
        
        // Test encryption/decryption
        let testMessage = "health_check_\(Date().timeIntervalSince1970)"
        let testKey = SymmetricKey(size: .bits256)
        do {
            let encrypted = try encrypt(text: testMessage, with: testKey)
            let decrypted = try decrypt(encryptedText: encrypted, with: testKey)
            report.encryptionStatus = decrypted == testMessage ? .healthy : .unhealthy("Encryption test failed")
        } catch {
            report.encryptionStatus = .unhealthy("Encryption error: \(error.localizedDescription)")
        }
        
        // Check keychain accessibility
        do {
            let testKey = SymmetricKey(size: .bits256)
            try storeKeyInKeychain(key: testKey, tag: "health_check_keychain")
            _ = try retrieveKeyFromKeychain(tag: "health_check_keychain")
            report.keychainStatus = .healthy
            
            // Cleanup
            let query: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: keyChainService,
                kSecAttrAccount as String: "health_check_keychain"
            ]
            SecItemDelete(query as CFDictionary)
        } catch {
            report.keychainStatus = .unhealthy("Keychain error: \(error.localizedDescription)")
        }
        
        // Memory usage analysis
        report.memoryUsage = calculateMemoryUsage()
        
        // Overall health
        report.overallHealth = determineOverallHealth(report)
        
        return report
    }
    
    private func calculateMemoryUsage() -> MemoryUsage {
        let userKeysMemory = userKeys.count * 32 // Approximate 32 bytes per key
        let conversationKeysMemory = conversationKeys.count * 32
        let totalMemory = userKeysMemory + conversationKeysMemory
        
        return MemoryUsage(
            userKeys: userKeysMemory,
            conversationKeys: conversationKeysMemory,
            total: totalMemory,
            isHealthy: totalMemory < 1024 * 1024 // Less than 1MB is healthy
        )
    }
    
    private func determineOverallHealth(_ report: EncryptionHealthReport) -> HealthStatus {
        let criticalComponents = [
            report.masterKeyStatus,
            report.encryptionStatus,
            report.keychainStatus
        ]
        
        if criticalComponents.allSatisfy({ $0.isHealthy }) {
            return report.cachePerformance < 1.0 ? .healthy : .degraded("Cache performance slow")
        } else {
            return .unhealthy("Critical components failing")
        }
    }
    
    /// 🎨 Generate encryption metrics for UI dashboard
    func getMetricsForDashboard() async -> DashboardMetrics {
        let info = await getDetailedEncryptionInfo()
        
        return DashboardMetrics(
            encryptionInfo: info,
            recentErrors: getRecentErrors(),
            performanceTrends: getPerformanceTrends(),
            securityScore: calculateSecurityScore(info)
        )
    }
    
    private func getRecentErrors() -> [ErrorEvent] {
        // In a real implementation, you'd maintain a circular buffer of recent errors
        return []
    }
    
    private func getPerformanceTrends() -> PerformanceTrends {
        return PerformanceTrends(
            encryptionLatency: [], // Would track recent latencies
            cacheHitRate: [], // Would track cache performance over time
            errorRate: [] // Would track error rates
        )
    }
    
    private func calculateSecurityScore(_ info: DetailedEncryptionInfo) -> SecurityScore {
        var score = 100
        
        // Deduct points for errors
        if info.metrics.encryptionErrors > 0 {
            score -= min(20, info.metrics.encryptionErrors * 2)
        }
        
        // Deduct points for old keys
        if info.cacheStatistics.expiredKeys > 0 {
            score -= min(10, info.cacheStatistics.expiredKeys)
        }
        
        // Bonus for recent key rotations
        if info.metrics.keyRotations > 0 {
            score = min(100, score + 5)
        }
        
        return SecurityScore(
            value: max(0, score),
            grade: gradeFromScore(score),
            recommendations: generateSecurityRecommendations(info)
        )
    }
    
    private func gradeFromScore(_ score: Int) -> String {
        switch score {
        case 90...100: return "A+"
        case 80...89: return "A"
        case 70...79: return "B"
        case 60...69: return "C"
        default: return "D"
        }
    }
    
    private func generateSecurityRecommendations(_ info: DetailedEncryptionInfo) -> [String] {
        var recommendations: [String] = []
        
        if info.metrics.keyRotations == 0 {
            recommendations.append("Considera rotar claves periódicamente")
        }
        
        if info.cacheStatistics.expiredKeys > 0 {
            recommendations.append("Limpia claves expiradas regularmente")
        }
        
        if info.metrics.encryptionErrors > info.metrics.successfulEncryptions / 10 {
            recommendations.append("Investiga errores de encriptación frecuentes")
        }
        
        return recommendations
    }
}

// MARK: - 📊 SUPPORTING TYPES for Enhanced Features
struct EncryptionHealthReport {
    var masterKeyStatus: HealthStatus = .unknown
    var encryptionStatus: HealthStatus = .unknown
    var keychainStatus: HealthStatus = .unknown
    var cachePerformance: TimeInterval = 0
    var memoryUsage: MemoryUsage = MemoryUsage(userKeys: 0, conversationKeys: 0, total: 0, isHealthy: true)
    var overallHealth: HealthStatus = .unknown
    var lastError: String?
    var timestamp: Date = Date()
}

enum HealthStatus {
    case healthy
    case degraded(String)
    case unhealthy(String)
    case unknown
    
    var isHealthy: Bool {
        switch self {
        case .healthy: return true
        default: return false
        }
    }
    
    var emoji: String {
        switch self {
        case .healthy: return "✅"
        case .degraded: return "⚠️"
        case .unhealthy: return "❌"
        case .unknown: return "❓"
        }
    }
    
    var description: String {
        switch self {
        case .healthy: return "Sistema saludable"
        case .degraded(let message): return "Degradado: \(message)"
        case .unhealthy(let message): return "No saludable: \(message)"
        case .unknown: return "Estado desconocido"
        }
    }
}

struct MemoryUsage {
    let userKeys: Int
    let conversationKeys: Int
    let total: Int
    let isHealthy: Bool
    
    var formattedSize: String {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useKB, .useMB]
        return formatter.string(fromByteCount: Int64(total))
    }
}

struct DashboardMetrics {
    let encryptionInfo: DetailedEncryptionInfo
    let recentErrors: [ErrorEvent]
    let performanceTrends: PerformanceTrends
    let securityScore: SecurityScore
}

struct ErrorEvent {
    let timestamp: Date
    let error: EncryptionError
    let context: String
}

struct PerformanceTrends {
    let encryptionLatency: [TimeInterval]
    let cacheHitRate: [Double]
    let errorRate: [Double]
}

struct SecurityScore {
    let value: Int
    let grade: String
    let recommendations: [String]
    
    var color: String {
        switch value {
        case 90...100: return "green"
        case 70...89: return "yellow"
        case 50...69: return "orange"
        default: return "red"
        }
    }
}
import Foundation
import CryptoKit
import Security
import FirebaseAuth
import FirebaseFirestore

// MARK: - EncryptionService ULTRA OPTIMIZADO para Moments 🚀
// `Foundation.` explícito: la app define su propio tipo `Notification`.
extension Foundation.Notification.Name {
    /// userInfo["conversationId"]: la clave de esa conversación acaba de cargarse en memoria.
    static let chatConversationKeyDidLoad = Foundation.Notification.Name("ChatConversationKeyDidLoad")
}

@MainActor
class EncryptionService: ObservableObject {
    static let shared = EncryptionService()
    
    // MARK: - Constants
    private let keyChainService = "com.Momentsapp.encryption.v2"
    private let masterKeyTag = "master_encryption_key_v2"
    private let userKeysPrefix = "user_key_v2_"
    private let conversationKeysPrefix = "conversation_key_v2_"
    private let keyMetadataPrefix = "key_metadata_"
    private let chatIdentityKeyPrefix = "chat_identity_private_v1_"
    private let chatIdentityKeyIdPrefix = "chat_identity_key_id_v1_"
    private let chatRecoveryMarkerPrefix = "chat_recovery_marker_v1_"
    private let chatRecoveryICloudPromptSnoozePrefix = "chatRecoveryICloudPromptSnooze_v1_"
    private let chatRecoveryAttemptsPrefix = "chat_recovery_attempts_v1_"
    private let chatRecoveryLockoutPrefix = "chat_recovery_lockout_v1_"
    private let chatRecoveryMaxAttempts = 5
    private let chatRecoveryLockoutDuration: TimeInterval = 5 * 60
    private let chatWrapInfo = Data("moments.chat.wrap.v1".utf8)
    private let db = Firestore.firestore()
    
    // MARK: - Published Properties
    @Published var isEncryptionEnabled: Bool = true
    @Published var encryptionStatus: EncryptionStatus = .ready
    @Published var encryptionMetrics: EncryptionMetrics = EncryptionMetrics()
    @Published var enhancedEncryptionMetrics: EnhancedEncryptionMetrics = EnhancedEncryptionMetrics()
    
    // MARK: - Private Properties
    private var masterKey: SymmetricKey?
    private var userKeys: [String: CachedKey] = [:]
    private var conversationKeys: [String: CachedKey] = [:]
    private let keyAccessQueue = DispatchQueue(label: "encryption.keys", qos: .userInitiated)
    private var preloadTasks: [String: Task<SymmetricKey, Error>] = [:]
    
    // MARK: - 🔑 Enhanced Key Structure (FIXED)
    private struct CachedKey {
        let key: SymmetricKey
        let createdAt: Date
        var lastUsed: Date
        let version: String
        var usageCount: Int
        
        init(key: SymmetricKey, version: String = "2.0") {
            self.key = key
            self.version = version
            let now = Date()
            self.createdAt = now
            self.lastUsed = now
            self.usageCount = 0
        }
        
        mutating func markUsed() {
            usageCount += 1
            lastUsed = Date()
        }
        
        var isExpired: Bool {
            // Claves expiran después de 30 días sin uso
            Date().timeIntervalSince(lastUsed) > 30 * 24 * 60 * 60
        }
    }
    
    // MARK: - 📊 MÉTRICAS MEJORADAS PARA ROBUSTEZ (FIXED - Moved outside CachedKey)
    struct EnhancedEncryptionMetrics {
        // Métricas existentes básicas
        var successfulEncryptions: Int = 0
        var successfulDecryptions: Int = 0
        var encryptionErrors: Int = 0
        var decryptionErrors: Int = 0
        var cacheHits: Int = 0
        var keychainHits: Int = 0
        var firestoreHits: Int = 0
        var firestoreErrors: Int = 0
        var newKeysCreated: Int = 0
        var keyRotations: Int = 0
        
        // Nuevas métricas de robustez
        var deviceRecoveries: Int = 0
        var firstInstalls: Int = 0
        var recoveryErrors: Int = 0
        var keyRecoveryFailures: Int = 0
        var validatedKeys: Int = 0
        var corruptedKeys: Int = 0
        var emergencyRotations: Int = 0
        var backupLocationHits: Int = 0
        var legacyLocationHits: Int = 0
        var initializationErrors: Int = 0
        var lastRecoveryDate: Date?
        var lastError: String?
        
        var recoverySuccessRate: Double {
            let totalRecoveries = deviceRecoveries + recoveryErrors
            guard totalRecoveries > 0 else { return 1.0 }
            return Double(deviceRecoveries) / Double(totalRecoveries)
        }
        
        var keyIntegrityRate: Double {
            let totalValidated = validatedKeys + corruptedKeys
            guard totalValidated > 0 else { return 1.0 }
            return Double(validatedKeys) / Double(totalValidated)
        }
        
        var robustnessScore: Int {
            var score = 100
            
            // Deduct for recovery failures
            if recoveryErrors > 0 {
                score -= min(30, recoveryErrors * 10)
            }
            
            // Deduct for corrupted keys
            if corruptedKeys > 0 {
                score -= min(20, corruptedKeys * 5)
            }
            
            // Bonus for successful recoveries
            if deviceRecoveries > 0 {
                score = min(100, score + 10)
            }
            
            return max(0, score)
        }
    }
    
    private struct LocalChatIdentity {
        let record: ChatIdentityRecord
        let privateKey: Curve25519.KeyAgreement.PrivateKey
    }
    
    // MARK: - Initialization
    private init() {
        Task {
            await setupEncryptionRobust()
            await cleanupExpiredKeys()
            
            // Iniciar schedule de métricas
            startMetricsUploadSchedule()
        }
    }
    
    // MARK: - Sistema robusto de cifrado
    private func setupEncryptionRobust() async {
        encryptionStatus = .initializing
        
        do {
            // 1. Setup básico
            masterKey = try await getOrCreateMasterKey()
            
            // 2. Sistema de recuperación
            await setupRecoverySystem()
            
            // 3. Cargar claves
            await loadCachedKeys()
            
            // 4. Limpieza
            await scanAndCleanupKeychain()
            
            encryptionStatus = .ready
            
        } catch {
            encryptionStatus = .error(error.localizedDescription)
            isEncryptionEnabled = false
            
            await updateEnhancedMetrics { metrics in
                metrics.initializationErrors += 1
                metrics.lastError = error.localizedDescription
            }
        }
    }
    
    // MARK: - 🚀 RECOVERY SYSTEM ULTRA ROBUSTO
    private func setupRecoverySystem() async {
        await detectAndRecoverFromDeviceChange()
        await validateExistingKeys()
        await syncWithFirestore()
    }
    
    // MARK: - ✅ VALIDAR CLAVES EXISTENTES
    private func validateExistingKeys() async {
        
        var validKeys = 0
        var invalidKeys = 0
        
        // Validar user keys
        for (userId, cachedKey) in userKeys {
            if await isKeyValid(cachedKey.key) {
                validKeys += 1
            } else {
                invalidKeys += 1
                // Eliminar clave inválida
                userKeys.removeValue(forKey: userId)
                await cleanupKeychainKey(tag: userKeysPrefix + userId)
            }
        }
        
        // Validar conversation keys
        for (conversationId, cachedKey) in conversationKeys {
            if await isKeyValid(cachedKey.key) {
                validKeys += 1
            } else {
                invalidKeys += 1
                await handleCorruptedKey(conversationId: conversationId)
            }
        }
        
        
        await updateEnhancedMetrics { metrics in
            metrics.validatedKeys = validKeys
            metrics.corruptedKeys = invalidKeys
        }
    }
    
    // MARK: - 🔑 HELPER: Verificar si una clave es válida
    private func isKeyValid(_ key: SymmetricKey) async -> Bool {
        do {
            let testMessage = "validation_test_\(Date().timeIntervalSince1970)"
            let encrypted = try encrypt(text: testMessage, with: key)
            let decrypted = try decrypt(encryptedText: encrypted, with: key)
            return decrypted == testMessage
        } catch {
            return false
        }
    }
    
    // MARK: - 📱 DETECCIÓN DE CAMBIO DE DISPOSITIVO
    private func detectAndRecoverFromDeviceChange() async {
        let currentDeviceId = UIDevice.current.identifierForVendor?.uuidString ?? "unknown"
        let storedDeviceId = UserDefaults.standard.string(forKey: "encryption_device_id")
        let isFirstInstall = storedDeviceId == nil
        
        if isFirstInstall {
            UserDefaults.standard.set(currentDeviceId, forKey: "encryption_device_id")
            UserDefaults.standard.set(Date(), forKey: "encryption_first_install")
            await updateEnhancedMetrics { $0.firstInstalls += 1 }
        } else if storedDeviceId != currentDeviceId {
            await performDeviceRecovery(oldDeviceId: storedDeviceId ?? "unknown", newDeviceId: currentDeviceId)
            UserDefaults.standard.set(currentDeviceId, forKey: "encryption_device_id")
        } else {
        }
    }
    
    // MARK: - 🔄 RECUPERACIÓN TOTAL DE DISPOSITIVO
    private func performDeviceRecovery(oldDeviceId: String, newDeviceId: String) async {
        
        encryptionStatus = .degraded("Recuperando claves del dispositivo anterior")
        
        await updateEnhancedMetrics {
            $0.deviceRecoveries += 1
            $0.lastRecoveryDate = Date()
        }
        
        // 1. Recuperar todas las conversaciones del usuario
        await recoverAllUserConversations()
        
        // 2. Validar integridad de claves recuperadas
        await validateRecoveredKeys()
        
        encryptionStatus = .ready
    }
    
    // MARK: - 🔍 RECUPERAR TODAS LAS CONVERSACIONES
    private func recoverAllUserConversations() async {
        guard let currentUserId = Auth.auth().currentUser?.uid else {
            return
        }
        
        
        do {
            // Obtener todas las conversaciones del usuario
            let conversationsSnapshot = try await db.collection("conversations")
                .whereField("participants", arrayContains: currentUserId)
                .getDocuments()
            
            
            // Recuperar claves en paralelo
            await withTaskGroup(of: Void.self) { group in
                for document in conversationsSnapshot.documents {
                    group.addTask {
                        await self.recoverConversationKey(
                            conversationId: document.documentID,
                            conversationData: document.data()
                        )
                    }
                }
            }
            
            
        } catch {
            await updateEnhancedMetrics {
                $0.recoveryErrors += 1
                $0.lastError = error.localizedDescription
            }
        }
    }
    
    // MARK: - 🔑 RECUPERAR CLAVE INDIVIDUAL CON MÁXIMA ROBUSTEZ
    private func recoverConversationKey(conversationId: String, conversationData: [String: Any]) async {
        
        // Verificar si ya tenemos la clave localmente
        if conversationKeys[conversationId] != nil {
            return
        }
        
        // Buscar clave en Firestore con múltiples intentos
        if let recoveredKey = await recoverKeyFromFirestoreWithRetry(
            conversationId: conversationId,
            conversationData: conversationData
        ) {
            await cacheConversationKey(conversationId: conversationId, key: recoveredKey)
        } else {
            await updateEnhancedMetrics { $0.keyRecoveryFailures += 1 }
        }
    }
    
    // MARK: - Recuperación con reintentos
    private func recoverKeyFromFirestoreWithRetry(
        conversationId: String,
        conversationData: [String: Any],
        maxRetries: Int = 5
    ) async -> SymmetricKey? {
        
        for attempt in 1...maxRetries {
            
            do {
                // Buscar en múltiples ubicaciones
                if let key = await tryRecoverFromPrimaryLocation(conversationData: conversationData) {
                    await updateEnhancedMetrics { $0.firestoreHits += 1 }
                    return key
                }
                
                if let key = await tryRecoverFromBackupLocation(conversationId: conversationId) {
                    await updateEnhancedMetrics { $0.backupLocationHits += 1 }
                    return key
                }
                
                if let key = await tryRecoverFromLegacyLocation(conversationId: conversationId) {
                    await updateEnhancedMetrics { $0.legacyLocationHits += 1 }
                    return key
                }
                
                // Si no encontramos la clave, esperar antes del siguiente intento
                if attempt < maxRetries {
                    let delay = Double(attempt) * 0.5 // Backoff exponencial
                    try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                }
                
            } catch {
                if attempt < maxRetries {
                    try? await Task.sleep(nanoseconds: 500_000_000) // 0.5s
                }
            }
        }
        
        return nil
    }
    
    // MARK: - 📍 MÚLTIPLES UBICACIONES DE RECUPERACIÓN
    private func tryRecoverFromPrimaryLocation(conversationData: [String: Any]) async -> SymmetricKey? {
        // Ubicación primaria: campo sharedEncryptionKey
        guard let keyDataString = conversationData["sharedEncryptionKey"] as? String,
              let keyData = Data(base64Encoded: keyDataString) else {
            return nil
        }
        
        return SymmetricKey(data: keyData)
    }
    
    private func tryRecoverFromBackupLocation(conversationId: String) async -> SymmetricKey? {
        // Ubicación de respaldo: subcollection dedicada
        do {
            let keyDoc = try await db.collection("conversations")
                .document(conversationId)
                .collection("encryption")
                .document("shared_key")
                .getDocument()
            
            guard let data = keyDoc.data(),
                  let keyDataString = data["encryptionKey"] as? String,
                  let keyData = Data(base64Encoded: keyDataString) else {
                return nil
            }
            
            return SymmetricKey(data: keyData)
        } catch {
            return nil
        }
    }
    
    private func tryRecoverFromLegacyLocation(conversationId: String) async -> SymmetricKey? {
        // Ubicación legacy: campo encryptionKey (versión anterior)
        do {
            let doc = try await db.collection("conversations")
                .document(conversationId)
                .getDocument()
            
            guard let data = doc.data(),
                  let keyDataString = data["encryptionKey"] as? String,
                  let keyData = Data(base64Encoded: keyDataString) else {
                return nil
            }
            
            return SymmetricKey(data: keyData)
        } catch {
            return nil
        }
    }
    
    // MARK: - ✅ VALIDACIÓN DE CLAVES RECUPERADAS
    private func validateRecoveredKeys() async {
        
        var validKeys = 0
        var corruptedKeys = 0
        
        for (conversationId, _) in conversationKeys {
            let status = await verifyKeyIntegrity(for: conversationId)
            
            switch status {
            case .valid:
                validKeys += 1
            case .corrupted, .notFound:
                corruptedKeys += 1
                await handleCorruptedKey(conversationId: conversationId)
            }
        }
        
        
        await updateEnhancedMetrics { metrics in
            metrics.validatedKeys = validKeys
            metrics.corruptedKeys = corruptedKeys
        }
    }
    
    // MARK: - 🚨 MANEJO DE CLAVES CORROMPIDAS
    private func handleCorruptedKey(conversationId: String) async {
        
        // 1. Eliminar clave corrompida
        conversationKeys.removeValue(forKey: conversationId)
        await cleanupKeychainKey(tag: conversationKeysPrefix + conversationId)
        
        // 2. Intentar recuperación desde múltiples fuentes
        await recoverConversationKey(conversationId: conversationId, conversationData: [:])
        
        // 3. Si todo falla, crear nueva clave y notificar
        if conversationKeys[conversationId] == nil {

            do {
                guard let currentUserId = Auth.auth().currentUser?.uid else {
                    throw EncryptionError.keyNotFound
                }
                let snapshot = try await db.collection("conversations").document(conversationId).getDocument()
                let participants = (snapshot.data()?["participants"] as? [String]) ?? [currentUserId]

                let newKey = try await createNewSharedConversationKey(
                    conversationId: conversationId,
                    participants: participants,
                    currentUserId: currentUserId
                )
                await cacheConversationKey(conversationId: conversationId, key: newKey)
                
                // Marcar que hubo rotación por corrupción
                await updateEnhancedMetrics { $0.emergencyRotations += 1 }
                
            } catch {
                encryptionStatus = .error("No se pudo recuperar clave para \(conversationId)")
            }
        }
    }
    
    // MARK: - 🔄 SINCRONIZACIÓN CON FIRESTORE
    private func syncWithFirestore() async {
        
        guard let currentUserId = Auth.auth().currentUser?.uid else { return }
        
        // Actualizar estado del dispositivo en Firestore
        let deviceInfo: [String: Any] = [
            "deviceId": UIDevice.current.identifierForVendor?.uuidString ?? "unknown",
            "lastSyncDate": FieldValue.serverTimestamp(),
            "encryptionVersion": "2.0",
            "keysRecovered": conversationKeys.count,
            "appVersion": Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "unknown"
        ]
        
        do {
            try await db.collection("users")
                .document(currentUserId)
                .collection("devices")
                .document("current")
                .setData(deviceInfo, merge: true)
            
        } catch {
        }
    }
    
    // MARK: - Master Key Management Async
    private func getOrCreateMasterKey() async throws -> SymmetricKey {
        return try await withCheckedThrowingContinuation { continuation in
            keyAccessQueue.async {
                do {
                    // Try to retrieve existing key
                    if let existingKey = try? self.retrieveKeyFromKeychain(tag: self.masterKeyTag) {
                        continuation.resume(returning: existingKey)
                        return
                    }
                    
                    // Create new master key
                    let newKey = SymmetricKey(size: .bits256)
                    try self.storeKeyInKeychain(key: newKey, tag: self.masterKeyTag)
                    
                    continuation.resume(returning: newKey)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }
    
    // MARK: - 🚀 OPTIMIZED User Keys con Cache Inteligente
    private func getUserKey(for userId: String) async throws -> SymmetricKey {
        // Input validation
        guard !userId.isEmpty else {
            throw EncryptionError.invalidInput
        }
        
        // 1. Check hot cache first
        if var cachedKey = userKeys[userId] {
            if !cachedKey.isExpired {
                cachedKey.markUsed()
                userKeys[userId] = cachedKey
                await updateMetrics { $0.cacheHits += 1 }
                return cachedKey.key
            } else {
                // Clean expired key
                userKeys.removeValue(forKey: userId)
                await cleanupKeychainKey(tag: userKeysPrefix + userId)
            }
        }
        
        return try await withCheckedThrowingContinuation { continuation in
            keyAccessQueue.async {
                do {
                    let keyTag = self.userKeysPrefix + userId
                    
                    // Try keychain
                    if let storedKey = try? self.retrieveKeyFromKeychain(tag: keyTag) {
                        let cachedKey = CachedKey(key: storedKey)
                        Task { @MainActor in
                            self.userKeys[userId] = cachedKey
                            Task {
                                await self.updateMetrics { $0.keychainHits += 1 }
                            }
                        }
                        continuation.resume(returning: storedKey)
                        return
                    }
                    
                    // Create new user key
                    let newKey = SymmetricKey(size: .bits256)
                    try self.storeKeyInKeychain(key: newKey, tag: keyTag)
                    
                    let cachedKey = CachedKey(key: newKey)
                    Task { @MainActor in
                        self.userKeys[userId] = cachedKey
                        Task {
                            await self.updateMetrics { $0.newKeysCreated += 1 }
                        }
                    }
                    
                    continuation.resume(returning: newKey)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    // MARK: - Chat Identity & Recovery
    func chatAccessState() async -> ChatAccessState {
        guard let currentUserId = Auth.auth().currentUser?.uid else {
            return .unavailable(NSLocalizedString("messaging.error.notAuthenticated", comment: "User not authenticated"))
        }

        do {
            let hasLocalIdentity = hasLocalChatIdentity(for: currentUserId)
            let hasRecoveryBundle = try await hasChatRecoveryBundle(for: currentUserId)
            let markerKey = chatRecoveryMarkerPrefix + currentUserId
            let hasRecoveryMarker = UserDefaults.standard.bool(forKey: markerKey)

            if hasLocalIdentity && hasRecoveryBundle && !hasRecoveryMarker {
                try deleteLocalChatIdentity(for: currentUserId)
                UserDefaults.standard.set(true, forKey: markerKey)
                if await tryRestoreFromDeviceVault(for: currentUserId) {
                    return .available
                }
                return .needsRestore
            }

            if hasLocalIdentity {
                if hasRecoveryBundle {
                    UserDefaults.standard.set(true, forKey: markerKey)
                    return .available
                }
                return .needsPinSetup
            }

            if hasRecoveryBundle {
                UserDefaults.standard.set(true, forKey: markerKey)
                if await tryRestoreFromDeviceVault(for: currentUserId) {
                    return .available
                }
                return .needsRestore
            }

            _ = try await ensureChatIdentity()
            return .needsPinSetup
        } catch {
            return .unavailable(error.localizedDescription)
        }
    }

    func hasLocalChatIdentity(for userId: String? = Auth.auth().currentUser?.uid) -> Bool {
        guard let userId else { return false }
        let keyTag = chatIdentityKeyPrefix + userId
        return (try? retrieveDataFromKeychain(tag: keyTag)) != nil
    }

    func hasChatRecoveryBundle(for userId: String) async throws -> Bool {
        let snapshot = try await db.collection("users")
            .document(userId)
            .collection("chatRecovery")
            .document("default")
            .getDocument()
        return snapshot.exists
    }

    /// Existing users may have a recovery PIN that never synced to iCloud Keychain.
    /// Re-saving the PIN (even the same digits) writes a synchronizable Keychain item.
    func shouldPromptICloudKeychainPINRefresh(for userId: String? = Auth.auth().currentUser?.uid) async -> Bool {
        guard let userId else { return false }

        if let snoozeUntil = UserDefaults.standard.object(
            forKey: chatRecoveryICloudPromptSnoozePrefix + userId
        ) as? Date, snoozeUntil > Date() {
            return false
        }

        guard hasLocalChatIdentity(for: userId) else { return false }
        guard (try? await hasChatRecoveryBundle(for: userId)) == true else { return false }
        return !ChatRecoveryDeviceVault.hasSynchronizedPIN(uid: userId)
    }

    func snoozeICloudKeychainPINRefreshPrompt(
        for userId: String? = Auth.auth().currentUser?.uid,
        days: Int = 7
    ) {
        guard let userId else { return }
        let snoozeUntil = Calendar.current.date(byAdding: .day, value: days, to: Date()) ?? Date()
        UserDefaults.standard.set(snoozeUntil, forKey: chatRecoveryICloudPromptSnoozePrefix + userId)
    }

    func chatRecoveryAttemptState(for userId: String? = Auth.auth().currentUser?.uid) -> ChatRecoveryAttemptState {
        guard let userId else {
            return ChatRecoveryAttemptState(maxAttempts: chatRecoveryMaxAttempts)
        }
        return currentRecoveryAttemptState(for: userId)
    }

    func chatRecoveryLockoutMessage(for state: ChatRecoveryAttemptState) -> String? {
        guard let remaining = state.remainingLockoutInterval else { return nil }
        return String(
            format: NSLocalizedString("chatRecovery.error.lockedTimer", comment: "Recovery locked timer"),
            formatRecoveryLockoutDuration(remaining)
        )
    }

    func ensureChatIdentity() async throws -> ChatIdentityRecord {
        guard let currentUserId = Auth.auth().currentUser?.uid else {
            throw EncryptionError.keyNotFound
        }

        let localIdentity = try await loadOrCreateLocalChatIdentity(for: currentUserId)
        try await syncChatIdentityRecord(localIdentity.record, for: currentUserId)
        return localIdentity.record
    }

    func createRecoveryBundle(pin: String) async throws {
        guard let currentUserId = Auth.auth().currentUser?.uid else {
            throw EncryptionError.keyNotFound
        }

        let trimmedPIN = pin.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmedPIN.count == 6, trimmedPIN.allSatisfy(\.isNumber) else {
            throw EncryptionError.invalidPIN
        }

        let localIdentity = try await loadOrCreateLocalChatIdentity(for: currentUserId)
        let salt = ChatRecoveryCrypto.randomSalt()
        let kdfParams = ChatRecoveryKDFParams()
        let pinKey = try ChatRecoveryCrypto.derivePINKey(
            pin: trimmedPIN,
            salt: salt,
            iterations: kdfParams.iterations,
            keyLength: kdfParams.keyLength
        )

        let privateKeyData = localIdentity.privateKey.rawRepresentation
        let sealedBox = try AES.GCM.seal(privateKeyData, using: pinKey)
        guard let combined = sealedBox.combined else {
            throw EncryptionError.encryptionFailed
        }

        let userKey = try await getUserKey(for: currentUserId)
        let userKeyData = userKey.withUnsafeBytes { Data($0) }
        let sealedUserKeyBox = try AES.GCM.seal(userKeyData, using: pinKey)
        guard let sealedUserKeyCombined = sealedUserKeyBox.combined else {
            throw EncryptionError.encryptionFailed
        }

        let bundle = ChatRecoveryBundle(
            keyId: localIdentity.record.keyId,
            encryptedPrivateKey: combined.base64EncodedString(),
            nonce: sealedBox.nonce.dataRepresentation.base64EncodedString(),
            salt: salt.base64EncodedString(),
            kdfParams: kdfParams,
            encryptedUserKey: sealedUserKeyCombined.base64EncodedString()
        )

        try await db.collection("users")
            .document(currentUserId)
            .collection("chatRecovery")
            .document("default")
            .setData(bundle.asFirestoreData(), merge: true)

        try await syncChatIdentityRecord(localIdentity.record, for: currentUserId)
        UserDefaults.standard.set(true, forKey: chatRecoveryMarkerPrefix + currentUserId)
        clearRecoveryAttemptState(for: currentUserId)
        ChatRecoveryDeviceVault.savePIN(uid: currentUserId, pin: trimmedPIN)
    }

    func restoreChatIdentity(pin: String) async throws {
        try await restoreChatIdentity(pin: pin, registerFailures: true, saveToVault: true)
    }

    /// Silent OS-vault restore. Wrong/stale vault PIN must not lock the user out.
    @discardableResult
    func tryRestoreFromDeviceVault(for userId: String? = Auth.auth().currentUser?.uid) async -> Bool {
        guard let userId, let pin = ChatRecoveryDeviceVault.loadPIN(uid: userId) else {
            return false
        }

        do {
            try await restoreChatIdentity(pin: pin, registerFailures: false, saveToVault: false)
            MessageIngestService.shared.resetAfterIdentityRestore()
            return true
        } catch {
            return false
        }
    }

    func saveRecoveryPINToDeviceVault(_ pin: String) async throws {
        guard let currentUserId = Auth.auth().currentUser?.uid else {
            throw EncryptionError.keyNotFound
        }
        let trimmedPIN = pin.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmedPIN.count == 6, trimmedPIN.allSatisfy(\.isNumber) else {
            throw EncryptionError.invalidPIN
        }
        guard await verifyRecoveryPIN(trimmedPIN) else {
            throw EncryptionError.invalidPIN
        }
        ChatRecoveryDeviceVault.savePIN(uid: currentUserId, pin: trimmedPIN)
    }

    func clearRecoveryPINFromDeviceVault() {
        guard let currentUserId = Auth.auth().currentUser?.uid else { return }
        ChatRecoveryDeviceVault.clear(uid: currentUserId)
    }

    /// Wipe local identity and force a new PIN. Old ciphertext stays unreadable.
    func resetRecoveryLosingHistory() async throws {
        guard let currentUserId = Auth.auth().currentUser?.uid else {
            throw EncryptionError.keyNotFound
        }

        ChatRecoveryDeviceVault.clear(uid: currentUserId)
        try? deleteLocalChatIdentity(for: currentUserId)
        await deleteUserKeys(for: currentUserId)
        UserDefaults.standard.removeObject(forKey: chatIdentityKeyIdPrefix + currentUserId)
        UserDefaults.standard.removeObject(forKey: chatRecoveryMarkerPrefix + currentUserId)
        clearRecoveryAttemptState(for: currentUserId)
        await purgeConversationKeys()

        try? await db.collection("users")
            .document(currentUserId)
            .collection("chatRecovery")
            .document("default")
            .delete()

        _ = try await ensureChatIdentity()
        MessageIngestService.shared.resetAfterIdentityRestore()
    }

    func beginDeviceMigration() async throws -> ChatRecoveryMigrationSession {
        guard let currentUserId = Auth.auth().currentUser?.uid else {
            throw EncryptionError.keyNotFound
        }
        guard hasLocalChatIdentity(for: currentUserId) else {
            throw EncryptionError.keyNotFound
        }

        let keyTag = chatIdentityKeyPrefix + currentUserId
        let privateKeyData = try retrieveDataFromKeychain(tag: keyTag)
        let privateKey = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: privateKeyData)
        let publicKeyBase64 = privateKey.publicKey.rawRepresentation.base64EncodedString()
        let keyId = try await resolveStableChatKeyId(for: currentUserId, publicKeyBase64: publicKeyBase64)

        var userKeyBase64: String?
        if let userKey = try? await getUserKey(for: currentUserId) {
            let userKeyData = userKey.withUnsafeBytes { Data($0) }
            userKeyBase64 = userKeyData.base64EncodedString()
        }

        let payload = ChatRecoveryMigrationPayload(
            uid: currentUserId,
            keyId: keyId,
            privateKey: privateKeyData.base64EncodedString(),
            userKey: userKeyBase64
        )
        let payloadData = try JSONEncoder().encode(payload)
        let migrationKey = SymmetricKey(data: ChatRecoveryCrypto.randomBytes(count: 32))
        let sealedBox = try AES.GCM.seal(payloadData, using: migrationKey)
        guard let combined = sealedBox.combined else {
            throw EncryptionError.encryptionFailed
        }

        let migrationId = UUID().uuidString
        let expiresAt = Date().addingTimeInterval(10 * 60)
        let migrationKeyData = migrationKey.withUnsafeBytes { Data($0) }
        let qrPayload = "moments-migrate://v1?uid=\(currentUserId)&id=\(migrationId)&k=\(ChatRecoveryCrypto.base64URLEncoded(migrationKeyData))"

        try await db.collection("users")
            .document(currentUserId)
            .collection("chatRecoveryMigrations")
            .document(migrationId)
            .setData([
                "migrationId": migrationId,
                "keyId": keyId,
                "scheme": "aes-gcm-v1",
                "wrappedPayload": combined.base64EncodedString(),
                "createdAt": FieldValue.serverTimestamp(),
                "expiresAt": Timestamp(date: expiresAt),
                "consumedAt": NSNull()
            ])

        return ChatRecoveryMigrationSession(
            migrationId: migrationId,
            qrPayload: qrPayload,
            expiresAt: expiresAt
        )
    }

    func completeDeviceMigration(qrOrCode: String) async throws {
        guard let currentUserId = Auth.auth().currentUser?.uid else {
            throw EncryptionError.keyNotFound
        }

        guard let parsed = Self.parseMigrationPayload(qrOrCode) else {
            throw EncryptionError.migrationInvalid
        }
        guard parsed.uid == currentUserId else {
            throw EncryptionError.migrationInvalid
        }
        guard let migrationKeyData = ChatRecoveryCrypto.base64URLDecoded(parsed.keyBase64URL),
              migrationKeyData.count == 32 else {
            throw EncryptionError.migrationInvalid
        }

        let docRef = db.collection("users")
            .document(currentUserId)
            .collection("chatRecoveryMigrations")
            .document(parsed.migrationId)

        let snapshot = try await docRef.getDocument()
        guard let data = snapshot.data(),
              let wrappedPayloadB64 = data["wrappedPayload"] as? String,
              let wrappedPayload = Data(base64Encoded: wrappedPayloadB64) else {
            throw EncryptionError.migrationInvalid
        }

        if data["consumedAt"] is Timestamp {
            throw EncryptionError.migrationConsumed
        }

        if let expiresAt = (data["expiresAt"] as? Timestamp)?.dateValue(),
           expiresAt.timeIntervalSinceNow <= 0 {
            throw EncryptionError.migrationExpired
        }

        let sealedBox: AES.GCM.SealedBox
        let opened: Data
        do {
            sealedBox = try AES.GCM.SealedBox(combined: wrappedPayload)
            opened = try AES.GCM.open(sealedBox, using: SymmetricKey(data: migrationKeyData))
        } catch {
            throw EncryptionError.migrationInvalid
        }

        let payload: ChatRecoveryMigrationPayload
        do {
            payload = try JSONDecoder().decode(ChatRecoveryMigrationPayload.self, from: opened)
        } catch {
            throw EncryptionError.migrationInvalid
        }
        guard payload.uid == currentUserId else {
            throw EncryptionError.migrationInvalid
        }

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            db.runTransaction({ transaction, errorPointer -> Any? in
                let latest: DocumentSnapshot
                do {
                    latest = try transaction.getDocument(docRef)
                } catch let error as NSError {
                    errorPointer?.pointee = error
                    return nil
                }

                guard let latestData = latest.data() else {
                    errorPointer?.pointee = NSError(
                        domain: "ChatRecoveryMigration",
                        code: 1,
                        userInfo: [NSLocalizedDescriptionKey: "invalid"]
                    )
                    return nil
                }

                if latestData["consumedAt"] is Timestamp {
                    errorPointer?.pointee = NSError(
                        domain: "ChatRecoveryMigration",
                        code: 2,
                        userInfo: [NSLocalizedDescriptionKey: "consumed"]
                    )
                    return nil
                }

                if let expiresAt = (latestData["expiresAt"] as? Timestamp)?.dateValue(),
                   expiresAt.timeIntervalSinceNow <= 0 {
                    errorPointer?.pointee = NSError(
                        domain: "ChatRecoveryMigration",
                        code: 3,
                        userInfo: [NSLocalizedDescriptionKey: "expired"]
                    )
                    return nil
                }

                transaction.updateData(["consumedAt": FieldValue.serverTimestamp()], forDocument: docRef)
                return true
            }, completion: { _, error in
                if let error {
                    let nsError = error as NSError
                    if nsError.domain == "ChatRecoveryMigration" {
                        switch nsError.code {
                        case 2:
                            continuation.resume(throwing: EncryptionError.migrationConsumed)
                        case 3:
                            continuation.resume(throwing: EncryptionError.migrationExpired)
                        default:
                            continuation.resume(throwing: EncryptionError.migrationInvalid)
                        }
                    } else {
                        continuation.resume(throwing: error)
                    }
                    return
                }
                continuation.resume(returning: ())
            })
        }

        guard let privateKeyData = Data(base64Encoded: payload.privateKey) else {
            throw EncryptionError.migrationInvalid
        }
        let privateKey = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: privateKeyData)
        let keyTag = chatIdentityKeyPrefix + currentUserId
        try storeDataInKeychain(data: privateKey.rawRepresentation, tag: keyTag)

        let publicKeyBase64 = privateKey.publicKey.rawRepresentation.base64EncodedString()
        let restoredKeyId = try await resolveStableChatKeyId(
            for: currentUserId,
            publicKeyBase64: publicKeyBase64,
            preferredKeyId: payload.keyId
        )
        let restoredRecord = ChatIdentityRecord(
            keyId: restoredKeyId,
            publicKeyBase64: publicKeyBase64
        )
        try await syncChatIdentityRecord(restoredRecord, for: currentUserId)

        if let userKeyB64 = payload.userKey, let userKeyData = Data(base64Encoded: userKeyB64), userKeyData.count == 32 {
            let restoredKey = SymmetricKey(data: userKeyData)
            let userKeyTag = userKeysPrefix + currentUserId
            try storeKeyInKeychain(key: restoredKey, tag: userKeyTag)
            userKeys[currentUserId] = CachedKey(key: restoredKey)
        }

        UserDefaults.standard.set(true, forKey: chatRecoveryMarkerPrefix + currentUserId)
        clearRecoveryAttemptState(for: currentUserId)
        await purgeConversationKeys()
        MessageIngestService.shared.resetAfterIdentityRestore()
    }

    private struct ParsedMigrationLink {
        let uid: String
        let migrationId: String
        let keyBase64URL: String
    }

    private static func parseMigrationPayload(_ raw: String) -> ParsedMigrationLink? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              url.scheme == "moments-migrate",
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return nil
        }
        let items = Dictionary((components.queryItems ?? []).compactMap { item -> (String, String)? in
            guard let value = item.value, !value.isEmpty else { return nil }
            return (item.name, value)
        }, uniquingKeysWith: { first, _ in first })
        guard let uid = items["uid"], let id = items["id"], let key = items["k"] else {
            return nil
        }
        return ParsedMigrationLink(uid: uid, migrationId: id, keyBase64URL: key)
    }

    private func restoreChatIdentity(
        pin: String,
        registerFailures: Bool,
        saveToVault: Bool
    ) async throws {
        guard let currentUserId = Auth.auth().currentUser?.uid else {
            throw EncryptionError.keyNotFound
        }

        let attemptState = currentRecoveryAttemptState(for: currentUserId)
        if attemptState.isLocked {
            throw EncryptionError.recoveryLocked(attemptState.remainingLockout)
        }

        let trimmedPIN = pin.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmedPIN.count == 6, trimmedPIN.allSatisfy(\.isNumber) else {
            throw EncryptionError.invalidPIN
        }

        let snapshot = try await db.collection("users")
            .document(currentUserId)
            .collection("chatRecovery")
            .document("default")
            .getDocument()

        guard
            let data = snapshot.data(),
            let bundle = ChatRecoveryBundle(map: data),
            let salt = Data(base64Encoded: bundle.salt),
            let encryptedPrivateKey = Data(base64Encoded: bundle.encryptedPrivateKey)
        else {
            throw EncryptionError.keyNotFound
        }

        let pinKey = try ChatRecoveryCrypto.derivePINKey(
            pin: trimmedPIN,
            salt: salt,
            iterations: bundle.kdfParams.iterations,
            keyLength: bundle.kdfParams.keyLength
        )

        do {
            let sealedBox = try AES.GCM.SealedBox(combined: encryptedPrivateKey)
            let privateKeyData = try AES.GCM.open(sealedBox, using: pinKey)
            let privateKey = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: privateKeyData)
            let keyTag = chatIdentityKeyPrefix + currentUserId

            try storeDataInKeychain(data: privateKey.rawRepresentation, tag: keyTag)

            let publicKeyBase64 = privateKey.publicKey.rawRepresentation.base64EncodedString()
            let restoredKeyId = try await resolveStableChatKeyId(
                for: currentUserId,
                publicKeyBase64: publicKeyBase64,
                preferredKeyId: bundle.keyId
            )

            let restoredRecord = ChatIdentityRecord(
                keyId: restoredKeyId,
                publicKeyBase64: publicKeyBase64
            )

            try await syncChatIdentityRecord(restoredRecord, for: currentUserId)
            do {
                try restoreUserKeyIfPresent(from: bundle, pinKey: pinKey, userId: currentUserId)
            } catch {
                // Chat identity restored; Nova key stays unavailable until recovery bundle is refreshed.
            }
            UserDefaults.standard.set(true, forKey: chatRecoveryMarkerPrefix + currentUserId)
            clearRecoveryAttemptState(for: currentUserId)
            // Al cambiar de identidad, toda clave de conversación derivada con la anterior queda
            // inservible: si no se tiran, getConversationKey seguiría devolviendo la cacheada y los
            // mensajes se verían cifrados aun con la identidad ya correcta.
            await purgeConversationKeys()
            if saveToVault {
                ChatRecoveryDeviceVault.savePIN(uid: currentUserId, pin: trimmedPIN)
            }
        } catch {
            if registerFailures {
                registerFailedRecoveryAttempt(for: currentUserId)
                let updatedAttemptState = currentRecoveryAttemptState(for: currentUserId)
                if updatedAttemptState.isLocked {
                    throw EncryptionError.recoveryLocked(updatedAttemptState.remainingLockout)
                }
            }
            throw EncryptionError.invalidPIN
        }
    }

    func verifyRecoveryPIN(_ pin: String) async -> Bool {
        guard let currentUserId = Auth.auth().currentUser?.uid else { return false }

        let trimmedPIN = pin.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmedPIN.count == 6, trimmedPIN.allSatisfy(\.isNumber) else { return false }

        guard
            let data = try? await db.collection("users")
                .document(currentUserId)
                .collection("chatRecovery")
                .document("default")
                .getDocument()
                .data(),
            let bundle = ChatRecoveryBundle(map: data),
            let salt = Data(base64Encoded: bundle.salt),
            let encryptedPrivateKey = Data(base64Encoded: bundle.encryptedPrivateKey)
        else {
            return false
        }

        guard
            let pinKey = try? ChatRecoveryCrypto.derivePINKey(
                pin: trimmedPIN,
                salt: salt,
                iterations: bundle.kdfParams.iterations,
                keyLength: bundle.kdfParams.keyLength
            )
        else {
            return false
        }

        guard let sealedBox = try? AES.GCM.SealedBox(combined: encryptedPrivateKey) else { return false }
        return (try? AES.GCM.open(sealedBox, using: pinKey)) != nil
    }

    func removeLocalChatIdentity() async throws {
        guard let currentUserId = Auth.auth().currentUser?.uid else {
            throw EncryptionError.keyNotFound
        }

        try deleteLocalChatIdentity(for: currentUserId)
    }

    func fetchChatIdentity(for userId: String) async throws -> ChatIdentityRecord? {
        if let currentUserId = Auth.auth().currentUser?.uid, currentUserId == userId {
            return try await ensureChatIdentity()
        }

        let snapshot = try await db.collection("users").document(userId).getDocument()
        guard
            let data = snapshot.data(),
            let chatKey = data["chatKey"] as? [String: Any]
        else {
            return nil
        }

        return ChatIdentityRecord(map: chatKey)
    }

    func cacheConversationKeyLocally(conversationId: String, key: SymmetricKey) async {
        await cacheConversationKey(conversationId: conversationId, key: key)
    }

    func buildWrappedConversationKeys(
        for participantIds: [String],
        conversationKey: SymmetricKey,
        wrappedBy: String
    ) async throws -> [String: [String: Any]] {
        var wrappedKeys: [String: [String: Any]] = [:]
        let conversationKeyData = conversationKey.withUnsafeBytes { Data($0) }

        for participantId in participantIds {
            guard let identity = try await fetchChatIdentity(for: participantId) else {
                continue
            }

            let wrappedKey = try wrapConversationKey(
                conversationKeyData,
                for: identity,
                wrappedBy: wrappedBy
            )
            wrappedKeys[participantId] = wrappedKey.asFirestoreData()
        }

        return wrappedKeys
    }

    /// Genera el contexto E2E compartido por conversaciones y solicitudes.
    /// La persistencia se hace después en el documento autoritativo de cada flujo.
    private func makeWrappedConversationKeyContext(
        participantIds: [String],
        wrappedBy currentUserId: String
    ) async throws -> (key: SymmetricKey, wrappedKeys: [String: [String: Any]]) {
        let participants = Array(Set(participantIds)).sorted()
        guard !participants.isEmpty, participants.contains(currentUserId) else {
            throw EncryptionError.invalidInput
        }

        let key = SymmetricKey(size: .bits256)
        let wrappedKeys = try await withTimeout(seconds: 10) {
            try await self.buildWrappedConversationKeys(
                for: participants,
                conversationKey: key,
                wrappedBy: currentUserId
            )
        }
        guard wrappedKeys.count == participants.count else {
            throw EncryptionError.peerKeyUnavailable
        }
        return (key, wrappedKeys)
    }

    /// Prepara el mismo contexto E2E que usará la conversación futura, sin
    /// crear todavía un documento de conversación. La clave nunca sale en
    /// claro: solo se devuelven sus envoltorios para los dos participantes.
    func prepareMessageRequestKey(
        threadId: String,
        participantIds: [String],
        wrappedBy currentUserId: String
    ) async throws -> [String: [String: Any]] {
        guard !threadId.isEmpty, participantIds.count == 2 else {
            throw EncryptionError.invalidInput
        }
        let context = try await makeWrappedConversationKeyContext(
            participantIds: participantIds,
            wrappedBy: currentUserId
        )
        await cacheConversationKey(conversationId: threadId, key: context.key)
        return context.wrappedKeys
    }

    private func loadOrCreateLocalChatIdentity(for userId: String) async throws -> LocalChatIdentity {
        let keyTag = chatIdentityKeyPrefix + userId

        if let existingData = try? retrieveDataFromKeychain(tag: keyTag) {
            let privateKey = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: existingData)
            let publicKeyBase64 = privateKey.publicKey.rawRepresentation.base64EncodedString()
            let stableKeyId = try await resolveStableChatKeyId(for: userId, publicKeyBase64: publicKeyBase64)
            return LocalChatIdentity(
                record: ChatIdentityRecord(
                    keyId: stableKeyId,
                    publicKeyBase64: publicKeyBase64
                ),
                privateKey: privateKey
            )
        }

        let privateKey = Curve25519.KeyAgreement.PrivateKey()
        try storeDataInKeychain(data: privateKey.rawRepresentation, tag: keyTag)
        let publicKeyBase64 = privateKey.publicKey.rawRepresentation.base64EncodedString()
        let stableKeyId = try await resolveStableChatKeyId(for: userId, publicKeyBase64: publicKeyBase64)

        return LocalChatIdentity(
            record: ChatIdentityRecord(
                keyId: stableKeyId,
                publicKeyBase64: publicKeyBase64
            ),
            privateKey: privateKey
        )
    }

    private func syncChatIdentityRecord(_ record: ChatIdentityRecord, for userId: String) async throws {
        persistLocalChatKeyId(record.keyId, for: userId)
        try await db.collection("users")
            .document(userId)
            .setData([
                "chatKey": record.asFirestoreData()
            ], merge: true)
    }

    private func resolveStableChatKeyId(
        for userId: String,
        publicKeyBase64: String,
        preferredKeyId: String? = nil
    ) async throws -> String {
        if let preferredKeyId, !preferredKeyId.isEmpty {
            persistLocalChatKeyId(preferredKeyId, for: userId)
            return preferredKeyId
        }

        if let localKeyId = storedLocalChatKeyId(for: userId), !localKeyId.isEmpty {
            return localKeyId
        }

        let userDoc = try await db.collection("users").document(userId).getDocument()
        if
            let data = userDoc.data(),
            let chatKey = data["chatKey"] as? [String: Any],
            let remoteIdentity = ChatIdentityRecord(map: chatKey),
            remoteIdentity.publicKeyBase64 == publicKeyBase64
        {
            persistLocalChatKeyId(remoteIdentity.keyId, for: userId)
            return remoteIdentity.keyId
        }

        if
            let recoveryData = try? await db.collection("users")
                .document(userId)
                .collection("chatRecovery")
                .document("default")
                .getDocument()
                .data(),
            let recoveryBundle = ChatRecoveryBundle(map: recoveryData),
            let recoveryKeyId = recoveryBundle.keyId,
            !recoveryKeyId.isEmpty
        {
            persistLocalChatKeyId(recoveryKeyId, for: userId)
            return recoveryKeyId
        }

        let generatedKeyId = UUID().uuidString
        persistLocalChatKeyId(generatedKeyId, for: userId)
        return generatedKeyId
    }

    private func persistLocalChatKeyId(_ keyId: String, for userId: String) {
        UserDefaults.standard.set(keyId, forKey: chatIdentityKeyIdPrefix + userId)
    }

    private func recoveryAttemptsKey(for userId: String) -> String {
        chatRecoveryAttemptsPrefix + userId
    }

    private func recoveryLockoutKey(for userId: String) -> String {
        chatRecoveryLockoutPrefix + userId
    }

    private func currentRecoveryAttemptState(for userId: String) -> ChatRecoveryAttemptState {
        let defaults = UserDefaults.standard
        let attemptsKey = recoveryAttemptsKey(for: userId)
        let lockoutKey = recoveryLockoutKey(for: userId)

        let failedAttempts = defaults.integer(forKey: attemptsKey)
        let lockedUntil = defaults.object(forKey: lockoutKey) as? Date

        if let lockedUntil, lockedUntil.timeIntervalSinceNow <= 0 {
            defaults.removeObject(forKey: attemptsKey)
            defaults.removeObject(forKey: lockoutKey)
            return ChatRecoveryAttemptState(maxAttempts: chatRecoveryMaxAttempts)
        }

        return ChatRecoveryAttemptState(
            failedAttempts: failedAttempts,
            maxAttempts: chatRecoveryMaxAttempts,
            lockedUntil: lockedUntil
        )
    }

    private func registerFailedRecoveryAttempt(for userId: String) {
        let defaults = UserDefaults.standard
        let attemptsKey = recoveryAttemptsKey(for: userId)
        let lockoutKey = recoveryLockoutKey(for: userId)

        let nextAttemptCount = defaults.integer(forKey: attemptsKey) + 1
        defaults.set(nextAttemptCount, forKey: attemptsKey)

        if nextAttemptCount >= chatRecoveryMaxAttempts {
            defaults.set(Date().addingTimeInterval(chatRecoveryLockoutDuration), forKey: lockoutKey)
            defaults.removeObject(forKey: attemptsKey)
        }
    }

    private func clearRecoveryAttemptState(for userId: String) {
        let defaults = UserDefaults.standard
        defaults.removeObject(forKey: recoveryAttemptsKey(for: userId))
        defaults.removeObject(forKey: recoveryLockoutKey(for: userId))
    }

    private func formatRecoveryLockoutDuration(_ interval: TimeInterval) -> String {
        let totalSeconds = max(1, Int(interval.rounded(.up)))
        let minutes = totalSeconds / 60
        let seconds = totalSeconds % 60
        return String(format: "%d:%02d", minutes, seconds)
    }

    private func storedLocalChatKeyId(for userId: String) -> String? {
        UserDefaults.standard.string(forKey: chatIdentityKeyIdPrefix + userId)
    }

    private func deleteLocalChatIdentity(for userId: String) throws {
        let keyTag = chatIdentityKeyPrefix + userId
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keyChainService,
            kSecAttrAccount as String: keyTag
        ]
        let status = SecItemDelete(query as CFDictionary)
        if status != errSecSuccess && status != errSecItemNotFound {
            throw EncryptionError.keychainError("Failed to delete key (\(keyTag)): \(status)")
        }
    }

    private func restoreUserKeyIfPresent(
        from bundle: ChatRecoveryBundle,
        pinKey: SymmetricKey,
        userId: String
    ) throws {
        guard
            let encryptedUserKeyB64 = bundle.encryptedUserKey,
            let encryptedUserKeyData = Data(base64Encoded: encryptedUserKeyB64)
        else {
            return
        }

        let sealedBox = try AES.GCM.SealedBox(combined: encryptedUserKeyData)
        let userKeyData = try AES.GCM.open(sealedBox, using: pinKey)
        guard userKeyData.count == 32 else {
            throw EncryptionError.decryptionFailed
        }

        let restoredKey = SymmetricKey(data: userKeyData)
        let keyTag = userKeysPrefix + userId
        try storeKeyInKeychain(key: restoredKey, tag: keyTag)

        Task { @MainActor in
            self.userKeys[userId] = CachedKey(key: restoredKey)
        }
    }

    private func wrapConversationKey(
        _ conversationKeyData: Data,
        for identity: ChatIdentityRecord,
        wrappedBy: String
    ) throws -> WrappedConversationKey {
        guard let recipientPublicKeyData = Data(base64Encoded: identity.publicKeyBase64) else {
            throw EncryptionError.invalidInput
        }

        let recipientPublicKey = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: recipientPublicKeyData)
        let ephemeralPrivateKey = Curve25519.KeyAgreement.PrivateKey()
        let sharedSecret = try ephemeralPrivateKey.sharedSecretFromKeyAgreement(with: recipientPublicKey)
        let wrappingKey = sharedSecret.hkdfDerivedSymmetricKey(
            using: SHA256.self,
            salt: Data(),
            sharedInfo: chatWrapInfo,
            outputByteCount: 32
        )

        let sealedBox = try AES.GCM.seal(conversationKeyData, using: wrappingKey)
        guard let combined = sealedBox.combined else {
            throw EncryptionError.encryptionFailed
        }

        return WrappedConversationKey(
            wrappedKey: combined.base64EncodedString(),
            senderPublicKey: ephemeralPrivateKey.publicKey.rawRepresentation.base64EncodedString(),
            recipientKeyId: identity.keyId,
            wrappedBy: wrappedBy
        )
    }

    /// Group-only entry point. It does not resolve, cache or mutate any direct conversation.
    func unwrapGroupKey(_ envelope: [String: Any]) throws -> SymmetricKey {
        guard let uid = Auth.auth().currentUser?.uid,
              let wrapped = WrappedConversationKey(map: envelope) else { throw EncryptionError.keyNotFound }
        return try unwrapConversationKey(wrapped, for: uid)
    }

    private func unwrapConversationKey(_ wrappedKey: WrappedConversationKey, for userId: String) throws -> SymmetricKey {
        let keyTag = chatIdentityKeyPrefix + userId
        let privateKeyData = try retrieveDataFromKeychain(tag: keyTag)
        let privateKey = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: privateKeyData)

        guard
            let senderPublicKeyData = Data(base64Encoded: wrappedKey.senderPublicKey),
            let wrappedKeyData = Data(base64Encoded: wrappedKey.wrappedKey)
        else {
            throw EncryptionError.invalidInput
        }

        let senderPublicKey = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: senderPublicKeyData)
        let sharedSecret = try privateKey.sharedSecretFromKeyAgreement(with: senderPublicKey)
        let wrappingKey = sharedSecret.hkdfDerivedSymmetricKey(
            using: SHA256.self,
            salt: Data(),
            sharedInfo: chatWrapInfo,
            outputByteCount: 32
        )
        let sealedBox = try AES.GCM.SealedBox(combined: wrappedKeyData)
        let unwrappedKeyData = try AES.GCM.open(sealedBox, using: wrappingKey)
        return SymmetricKey(data: unwrappedKeyData)
    }

    /// Migra una conversación legacy a wrappedKeys y elimina la clave en claro del doc.
    /// Solo borra los campos legacy cuando TODOS los participantes quedan cubiertos;
    /// si falta la identidad de alguno, no toca nada y se reintenta en la próxima lectura.
    private func upgradeLegacyConversationKeyIfPossible(
        conversationId: String,
        conversationData: [String: Any],
        conversationKey: SymmetricKey,
        currentUserId: String
    ) async {
        guard let participants = conversationData["participants"] as? [String],
              !participants.isEmpty,
              participants.contains(currentUserId) else {
            return
        }

        let existingWrappedKeys = conversationData["wrappedKeys"] as? [String: Any] ?? [:]
        let missingParticipants = participants.filter { existingWrappedKeys[$0] == nil }

        var newWrappedKeys: [String: [String: Any]] = [:]
        if !missingParticipants.isEmpty {
            guard let built = try? await buildWrappedConversationKeys(
                for: missingParticipants,
                conversationKey: conversationKey,
                wrappedBy: currentUserId
            ), built.count == missingParticipants.count else {
                return
            }
            newWrappedKeys = built
        }

        var upgradeData: [String: Any] = [
            "conversationKeyVersion": 1,
            "encryptionVersion": "3.0",
            "sharedEncryptionKey": FieldValue.delete(),
            "encryptionKey": FieldValue.delete(),
            "encryptionKeyCreatedAt": FieldValue.delete(),
            "keyMetadata": FieldValue.delete()
        ]
        if !newWrappedKeys.isEmpty {
            upgradeData["wrappedKeys"] = newWrappedKeys
        }

        do {
            try await db.collection("conversations")
                .document(conversationId)
                .setData(upgradeData, merge: true)
        } catch {
        }
    }

    // MARK: - 🚀 CONVERSATION KEYS ULTRA RÁPIDAS con Concurrent Loading
    private func getConversationKey(for conversationId: String) async throws -> SymmetricKey {
        // Input validation
        guard !conversationId.isEmpty else {
            throw EncryptionError.invalidInput
        }
        
        // 1. Check if there's already a task loading this key
        if let existingTask = preloadTasks[conversationId] {
            do {
                let result = try await existingTask.value
                await updateMetrics { $0.cacheHits += 1 }
                return result
            } catch {
                // Remove failed task and continue
                preloadTasks.removeValue(forKey: conversationId)
                throw error
            }
        }
        
        // 2. Check hot cache
        if var cachedKey = conversationKeys[conversationId] {
            if !cachedKey.isExpired {
                cachedKey.markUsed()
                conversationKeys[conversationId] = cachedKey
                await updateMetrics { $0.cacheHits += 1 }
                return cachedKey.key
            } else {
                conversationKeys.removeValue(forKey: conversationId)
                await cleanupKeychainKey(tag: conversationKeysPrefix + conversationId)
            }
        }
        
        // 3. Create loading task (mismo actor que el servicio; evita deadlock con upload de media)
        let loadingTask = Task { @MainActor in
            defer {
                preloadTasks.removeValue(forKey: conversationId)
            }
            return try await loadConversationKeyFromStorage(conversationId: conversationId)
        }
        
        preloadTasks[conversationId] = loadingTask
        return try await loadingTask.value
    }
    
    private func loadConversationKeyFromStorage(conversationId: String) async throws -> SymmetricKey {
        let keyTag = conversationKeysPrefix + conversationId
        
        // Try keychain first
        if let storedKey = try? retrieveKeyFromKeychain(tag: keyTag) {
            let cachedKey = CachedKey(key: storedKey)
            conversationKeys[conversationId] = cachedKey
            Self.postConversationKeyDidLoad(conversationId)
            await updateMetrics { $0.keychainHits += 1 }
            return storedKey
        }
        
        // Fetch from Firestore with timeout
        return try await withTimeout(seconds: 5) {
            try await self.getConversationKeyFromFirestore(conversationId: conversationId)
        }
    }
    
    // MARK: - 🚀 FIRESTORE OPERATIONS Optimizadas
    private func getConversationKeyFromFirestore(conversationId: String) async throws -> SymmetricKey {
        if GroupChatScope.isGroup(conversationId) {
            guard let uid = Auth.auth().currentUser?.uid else { throw EncryptionError.keyNotFound }
            let data = try await db.collection("groupConversations").document(conversationId).getDocument().data()
            guard let maps = data?["wrappedKeys"] as? [String: [String: Any]], let map = maps[uid] else { throw EncryptionError.keyNotFound }
            let key = try unwrapGroupKey(map)
            await cacheConversationKey(conversationId: conversationId, key: key)
            return key
        }
        guard let currentUserId = Auth.auth().currentUser?.uid else {
            throw EncryptionError.keyNotFound
        }

        do {
            // Cada lectura es independiente. Antes de aceptar no existe una
            // conversación legible y Firestore puede responder permission-denied
            // en vez de un snapshot vacío; ese error no debe impedir probar la
            // proyección privada o la cabecera de la solicitud.
            var data = try? await db.collection("conversations")
                .document(conversationId)
                .getDocument()
                .data()
            var keySource = "conversation"

            // Una solicitud V2 y su conversación comparten ID y AAD. Antes
            // de aceptar, el remitente consulta primero su Outbox privado y
            // el receptor usa la cabecera. Los fallos de permisos de una ruta
            // no deben impedir probar la otra.
            if data == nil {
                data = try? await db.collection("users")
                    .document(currentUserId)
                    .collection("messageRequestOutbox")
                    .document(conversationId)
                    .getDocument()
                    .data()
                if data != nil { keySource = "messageRequestOutbox" }
            }
            if data == nil {
                data = try? await db.collection("messageRequests")
                    .document(conversationId)
                    .getDocument()
                    .data()
                if data != nil { keySource = "messageRequest" }
            }

            guard let data else { throw EncryptionError.keyNotFound }
            AppLog.debug("E2E: contexto \(conversationId) recuperado desde \(keySource)")

            if
                let wrappedKeys = data["wrappedKeys"] as? [String: Any],
                let wrappedKeyMap = wrappedKeys[currentUserId] as? [String: Any],
                let wrappedKey = WrappedConversationKey(map: wrappedKeyMap)
            {
                let conversationKey = try unwrapConversationKey(wrappedKey, for: currentUserId)
                await cacheConversationKey(conversationId: conversationId, key: conversationKey)
                await updateMetrics { $0.firestoreHits += 1 }
                return conversationKey
            }

            if
                let wrappedKeyMap = data["wrappedKey"] as? [String: Any],
                let wrappedKey = WrappedConversationKey(map: wrappedKeyMap)
            {
                let conversationKey = try unwrapConversationKey(wrappedKey, for: currentUserId)
                await cacheConversationKey(conversationId: conversationId, key: conversationKey)
                await updateMetrics { $0.firestoreHits += 1 }
                return conversationKey
            }

            if let keyDataString = data["sharedEncryptionKey"] as? String,
               let keyData = Data(base64Encoded: keyDataString) {
                let sharedKey = SymmetricKey(data: keyData)
                await cacheConversationKey(conversationId: conversationId, key: sharedKey)
                await upgradeLegacyConversationKeyIfPossible(
                    conversationId: conversationId,
                    conversationData: data,
                    conversationKey: sharedKey,
                    currentUserId: currentUserId
                )
                await updateMetrics { $0.firestoreHits += 1 }
                return sharedKey
            }

            if let keyDataString = data["encryptionKey"] as? String,
               let keyData = Data(base64Encoded: keyDataString) {
                let sharedKey = SymmetricKey(data: keyData)
                await cacheConversationKey(conversationId: conversationId, key: sharedKey)
                await upgradeLegacyConversationKeyIfPossible(
                    conversationId: conversationId,
                    conversationData: data,
                    conversationKey: sharedKey,
                    currentUserId: currentUserId
                )
                await updateMetrics { $0.firestoreHits += 1 }
                return sharedKey
            }

            if let participants = data["participants"] as? [String],
               participants.contains(currentUserId) {
                let sharedKey = try await createNewSharedConversationKey(
                    conversationId: conversationId,
                    participants: participants,
                    currentUserId: currentUserId
                )
                await updateMetrics { $0.newKeysCreated += 1 }
                return sharedKey
            }

            throw EncryptionError.keyNotFound
            
        } catch {
            await updateMetrics {
                $0.firestoreErrors += 1
                $0.lastError = error.localizedDescription
            }
            throw error
        }
    }
    
    // MARK: - 🛡️ ATOMIC Key Creation (evita race conditions)
    // Sin fallback en claro: si no se puede wrappear para todos los participantes,
    // la creación falla y el envío queda bloqueado hasta que el peer registre su clave.
    private func createNewSharedConversationKey(
        conversationId: String,
        participants: [String],
        currentUserId: String
    ) async throws -> SymmetricKey {
        let docRef = db.collection("conversations").document(conversationId)

        // El doc leído antes pudo venir de caché: confirmamos con el servidor
        // antes de crear nada. Si otro dispositivo ya publicó la clave, se usa.
        if let serverData = try? await docRef.getDocument(source: .server).data(),
           let existing = Self.wrappedKeyMap(in: serverData, for: currentUserId) {
            return try await adoptExistingWrappedKey(existing, conversationId: conversationId, currentUserId: currentUserId)
        }

        let context = try await makeWrappedConversationKeyContext(
            participantIds: participants,
            wrappedBy: currentUserId
        )
        let newWrappedKeys = context.wrappedKeys

        // Transacción: solo escribe si nadie ha publicado wrappedKeys entretanto.
        // Devuelve "created", el envoltorio existente de este usuario, o falla.
        let result = try await db.runTransaction { transaction, errorPointer -> Any? in
            do {
                let snapshot = try transaction.getDocument(docRef)
                guard snapshot.exists, let latest = snapshot.data() else {
                    errorPointer?.pointee = EncryptionError.keyNotFound as NSError
                    return nil
                }
                if let mine = Self.wrappedKeyMap(in: latest, for: currentUserId) {
                    return mine
                }
                let others = latest["wrappedKeys"] as? [String: Any] ?? [:]
                if !others.isEmpty {
                    // Ya hay clave para otros participantes pero no para mí:
                    // sobrescribirla rotaría la clave de todos sin avisar.
                    errorPointer?.pointee = EncryptionError.keyNotFound as NSError
                    return nil
                }
                transaction.setData([
                    "wrappedKeys": newWrappedKeys,
                    "conversationKeyVersion": 1,
                    "encryptionVersion": "3.0"
                ], forDocument: docRef, merge: true)
                return "created"
            } catch let error as NSError {
                errorPointer?.pointee = error
                return nil
            }
        }

        if let existing = result as? [String: Any] {
            return try await adoptExistingWrappedKey(existing, conversationId: conversationId, currentUserId: currentUserId)
        }
        await cacheConversationKey(conversationId: conversationId, key: context.key)
        return context.key
    }

    /// Envoltorio de la clave de conversación para `userId`, si existe en el doc.
    nonisolated private static func wrappedKeyMap(in data: [String: Any], for userId: String) -> [String: Any]? {
        guard let wrappedKeys = data["wrappedKeys"] as? [String: Any],
              let map = wrappedKeys[userId] as? [String: Any],
              !map.isEmpty else {
            return nil
        }
        return map
    }

    /// Desenvuelve y cachea la clave que otro dispositivo publicó primero.
    private func adoptExistingWrappedKey(
        _ map: [String: Any],
        conversationId: String,
        currentUserId: String
    ) async throws -> SymmetricKey {
        guard let wrappedKey = WrappedConversationKey(map: map) else {
            throw EncryptionError.keyNotFound
        }
        let key = try unwrapConversationKey(wrappedKey, for: currentUserId)
        await cacheConversationKey(conversationId: conversationId, key: key)
        return key
    }
    
    /// Avisa de que la clave de una conversación está en memoria, para que el chat
    /// rehidrate mensajes que no se pudieron descifrar antes.
    private static func postConversationKeyDidLoad(_ conversationId: String) {
        NotificationCenter.default.post(
            name: .chatConversationKeyDidLoad,
            object: nil,
            userInfo: ["conversationId": conversationId]
        )
    }

    /// Relee la clave desde Firestore (p. ej. tras un fallo de descifrado por clave
    /// ausente u obsoleta). Devuelve true si antes no había clave en memoria o cambió.
    func refreshConversationKeyFromServer(for conversationId: String) async -> Bool {
        guard !conversationId.isEmpty else { return false }
        let previous = conversationKeys[conversationId]?.key.withUnsafeBytes { Data($0) }
        guard let fresh = try? await withTimeout(seconds: 8, operation: {
            try await self.getConversationKeyFromFirestore(conversationId: conversationId)
        }) else {
            return false
        }
        guard let previous else { return true }
        return previous != fresh.withUnsafeBytes { Data($0) }
    }

    // MARK: - 🗂️ CACHE Management
    private func cacheConversationKey(conversationId: String, key: SymmetricKey) async {
        let cachedKey = CachedKey(key: key)
        conversationKeys[conversationId] = cachedKey
        Self.postConversationKeyDidLoad(conversationId)
        
        // Store in keychain asynchronously
        let keyTag = conversationKeysPrefix + conversationId
        Task {
            await withCheckedContinuation { continuation in
                keyAccessQueue.async {
                    do {
                        try self.storeKeyInKeychain(key: key, tag: keyTag)
                    } catch {
                    }
                    continuation.resume()
                }
            }
        }
    }
    
    private func loadCachedKeys() async {
        let startTime = Date()
        
        await withTaskGroup(of: Void.self) { group in
            // Load user keys
            group.addTask {
                await self.loadUserKeysFromKeychain()
            }
            
            // Load conversation keys
            group.addTask {
                await self.loadConversationKeysFromKeychain()
            }
        }
        
        let loadTime = Date().timeIntervalSince(startTime)
        
        await updateMetrics { metrics in
            metrics.cacheLoadTime = loadTime
            metrics.totalKeysLoaded = userKeys.count + conversationKeys.count
        }
    }
    
    // MARK: - 🔍 KEYCHAIN SCANNING IMPLEMENTATION
    private func loadUserKeysFromKeychain() async {
        await withCheckedContinuation { continuation in
            keyAccessQueue.async {
                var loadedCount = 0
                
                // Query para obtener todos los user keys
                let query: [String: Any] = [
                    kSecClass as String: kSecClassGenericPassword,
                    kSecAttrService as String: self.keyChainService,
                    kSecMatchLimit as String: kSecMatchLimitAll,
                    kSecReturnAttributes as String: true,
                    kSecReturnData as String: true
                ]
                
                var result: AnyObject?
                let status = SecItemCopyMatching(query as CFDictionary, &result)
                
                guard status == errSecSuccess,
                      let items = result as? [[String: Any]] else {
                    continuation.resume()
                    return
                }
                
                for item in items {
                    guard let account = item[kSecAttrAccount as String] as? String,
                          account.hasPrefix(self.userKeysPrefix),
                          let keyData = item[kSecValueData as String] as? Data else {
                        continue
                    }
                    
                    // Extraer userId del tag
                    let userId = String(account.dropFirst(self.userKeysPrefix.count))
                    
                    let symmetricKey = SymmetricKey(data: keyData)
                    let cachedKey = CachedKey(key: symmetricKey)
                    
                    Task { @MainActor in
                        self.userKeys[userId] = cachedKey
                    }
                    
                    loadedCount += 1
                }
                
                continuation.resume()
            }
        }
    }
    
    private func loadConversationKeysFromKeychain() async {
        await withCheckedContinuation { continuation in
            keyAccessQueue.async {
                var loadedCount = 0
                
                // Query para obtener todos los conversation keys
                let query: [String: Any] = [
                    kSecClass as String: kSecClassGenericPassword,
                    kSecAttrService as String: self.keyChainService,
                    kSecMatchLimit as String: kSecMatchLimitAll,
                    kSecReturnAttributes as String: true,
                    kSecReturnData as String: true
                ]
                
                var result: AnyObject?
                let status = SecItemCopyMatching(query as CFDictionary, &result)
                
                guard status == errSecSuccess,
                      let items = result as? [[String: Any]] else {
                    continuation.resume()
                    return
                }
                
                for item in items {
                    guard let account = item[kSecAttrAccount as String] as? String,
                          account.hasPrefix(self.conversationKeysPrefix),
                          let keyData = item[kSecValueData as String] as? Data else {
                        continue
                    }
                    
                    // Migración: claves guardadas con WhenUnlocked no las puede leer la
                    // extensión de notificaciones con el dispositivo bloqueado.
                    let accessible = item[kSecAttrAccessible as String] as? String
                    if accessible != (kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String) {
                        Self.migrateKeychainItemToAfterFirstUnlock(service: self.keyChainService, account: account)
                    }

                    // Extraer conversationId del tag
                    let conversationId = String(account.dropFirst(self.conversationKeysPrefix.count))
                    
                    let symmetricKey = SymmetricKey(data: keyData)
                    let cachedKey = CachedKey(key: symmetricKey)
                    
                    Task { @MainActor in
                        self.conversationKeys[conversationId] = cachedKey
                    }
                    
                    loadedCount += 1
                }
                
                continuation.resume()
            }
        }
    }
    
    // MARK: - 🧹 ENHANCED CLEANUP con Keychain Scanning
    private func scanAndCleanupKeychain() async {
        
        await withTaskGroup(of: Void.self) { group in
            // Cleanup expired user keys
            group.addTask {
                await self.cleanupExpiredKeysFromKeychain(prefix: self.userKeysPrefix, type: "user")
            }
            
            // Cleanup expired conversation keys
            group.addTask {
                await self.cleanupExpiredKeysFromKeychain(prefix: self.conversationKeysPrefix, type: "conversation")
            }
            
            // Cleanup orphaned keys (keys without cache entries)
            group.addTask {
                await self.cleanupOrphanedKeys()
            }
        }
    }
    
    private func cleanupExpiredKeysFromKeychain(prefix: String, type: String) async {
        // Capture expired IDs on MainActor before entering queue
        let expiredIds: Set<String> = await MainActor.run {
            if type == "user" {
                return Set(self.userKeys.compactMap { $0.value.isExpired ? $0.key : nil })
            } else {
                return Set(self.conversationKeys.compactMap { $0.value.isExpired ? $0.key : nil })
            }
        }
        
        await withCheckedContinuation { continuation in
            keyAccessQueue.async {
                let query: [String: Any] = [
                    kSecClass as String: kSecClassGenericPassword,
                    kSecAttrService as String: self.keyChainService,
                    kSecMatchLimit as String: kSecMatchLimitAll,
                    kSecReturnAttributes as String: true
                ]
                
                var result: AnyObject?
                let status = SecItemCopyMatching(query as CFDictionary, &result)
                
                guard status == errSecSuccess,
                      let items = result as? [[String: Any]] else {
                    continuation.resume()
                    return
                }
                
                var deletedCount = 0
                
                for item in items {
                    guard let account = item[kSecAttrAccount as String] as? String,
                          account.hasPrefix(prefix) else {
                        continue
                    }
                    
                    // Check if this key should be deleted
                    let id = String(account.dropFirst(prefix.count))
                    let shouldDelete = expiredIds.contains(id)
                    
                    if shouldDelete {
                        let deleteQuery: [String: Any] = [
                            kSecClass as String: kSecClassGenericPassword,
                            kSecAttrService as String: self.keyChainService,
                            kSecAttrAccount as String: account
                        ]
                        
                        let deleteStatus = SecItemDelete(deleteQuery as CFDictionary)
                        if deleteStatus == errSecSuccess {
                            deletedCount += 1
                        }
                    }
                }
                
                continuation.resume()
            }
        }
    }
    
    private func cleanupOrphanedKeys() async {
        // Capture existing IDs on MainActor before entering queue
        let existingUserIds: Set<String> = await MainActor.run { Set(self.userKeys.keys) }
        let existingConversationIds: Set<String> = await MainActor.run { Set(self.conversationKeys.keys) }
        
        await withCheckedContinuation { continuation in
            keyAccessQueue.async {
                let query: [String: Any] = [
                    kSecClass as String: kSecClassGenericPassword,
                    kSecAttrService as String: self.keyChainService,
                    kSecMatchLimit as String: kSecMatchLimitAll,
                    kSecReturnAttributes as String: true
                ]
                
                var result: AnyObject?
                let status = SecItemCopyMatching(query as CFDictionary, &result)
                
                guard status == errSecSuccess,
                      let items = result as? [[String: Any]] else {
                    continuation.resume()
                    return
                }
                
                var orphanedCount = 0
                
                for item in items {
                    guard let account = item[kSecAttrAccount as String] as? String else {
                        continue
                    }
                    
                    // Skip master key
                    if account == self.masterKeyTag {
                        continue
                    }
                    
                    var isOrphaned = false
                    
                    if account.hasPrefix(self.userKeysPrefix) {
                        let userId = String(account.dropFirst(self.userKeysPrefix.count))
                        isOrphaned = !existingUserIds.contains(userId)
                    } else if account.hasPrefix(self.conversationKeysPrefix) {
                        let conversationId = String(account.dropFirst(self.conversationKeysPrefix.count))
                        isOrphaned = !existingConversationIds.contains(conversationId)
                    }
                    
                    if isOrphaned {
                        let deleteQuery: [String: Any] = [
                            kSecClass as String: kSecClassGenericPassword,
                            kSecAttrService as String: self.keyChainService,
                            kSecAttrAccount as String: account
                        ]
                        
                        let deleteStatus = SecItemDelete(deleteQuery as CFDictionary)
                        if deleteStatus == errSecSuccess {
                            orphanedCount += 1
                        }
                    }
                }
                
                continuation.resume()
            }
        }
    }
    
    // MARK: - 📊 KEYCHAIN STATISTICS
    func getKeychainStatistics() async -> KeychainStatistics {
        // Capture counts on MainActor before entering queue
        let userCacheCount = await MainActor.run { self.userKeys.count }
        let conversationCacheCount = await MainActor.run { self.conversationKeys.count }
        
        return await withCheckedContinuation { continuation in
            keyAccessQueue.async {
                let query: [String: Any] = [
                    kSecClass as String: kSecClassGenericPassword,
                    kSecAttrService as String: self.keyChainService,
                    kSecMatchLimit as String: kSecMatchLimitAll,
                    kSecReturnAttributes as String: true
                ]
                
                var result: AnyObject?
                let status = SecItemCopyMatching(query as CFDictionary, &result)
                
                guard status == errSecSuccess,
                      let items = result as? [[String: Any]] else {
                    continuation.resume(returning: KeychainStatistics())
                    return
                }
                
                var userKeysInKeychain = 0
                var conversationKeysInKeychain = 0
                var otherKeysInKeychain = 0
                var totalSizeBytes = 0
                
                for item in items {
                    guard let account = item[kSecAttrAccount as String] as? String else {
                        continue
                    }
                    
                    if let data = item[kSecValueData as String] as? Data {
                        totalSizeBytes += data.count
                    }
                    
                    if account.hasPrefix(self.userKeysPrefix) {
                        userKeysInKeychain += 1
                    } else if account.hasPrefix(self.conversationKeysPrefix) {
                        conversationKeysInKeychain += 1
                    } else {
                        otherKeysInKeychain += 1
                    }
                }
                
                let stats = KeychainStatistics(
                    userKeysInKeychain: userKeysInKeychain,
                    conversationKeysInKeychain: conversationKeysInKeychain,
                    otherKeysInKeychain: otherKeysInKeychain,
                    totalSizeBytes: totalSizeBytes,
                    userKeysInCache: userCacheCount,
                    conversationKeysInCache: conversationCacheCount
                )
                
                continuation.resume(returning: stats)
            }
        }
    }
    
    // MARK: - 🧹 CLEANUP Operations
    private func cleanupExpiredKeys() async {
        let expiredUsers = userKeys.compactMap { key, value in
            value.isExpired ? key : nil
        }
        
        let expiredConversations = conversationKeys.compactMap { key, value in
            value.isExpired ? key : nil
        }
        
        
        for userId in expiredUsers {
            userKeys.removeValue(forKey: userId)
            await cleanupKeychainKey(tag: userKeysPrefix + userId)
        }
        
        for conversationId in expiredConversations {
            conversationKeys.removeValue(forKey: conversationId)
            await cleanupKeychainKey(tag: conversationKeysPrefix + conversationId)
        }
    }
    
    private func cleanupKeychainKey(tag: String) async {
        await withCheckedContinuation { continuation in
            keyAccessQueue.async {
                let query: [String: Any] = [
                    kSecClass as String: kSecClassGenericPassword,
                    kSecAttrService as String: self.keyChainService,
                    kSecAttrAccount as String: tag
                ]
                SecItemDelete(query as CFDictionary)
                continuation.resume()
            }
        }
    }
    
    // MARK: - 🔄 KEY ROTATION (Nueva funcionalidad)
    func rotateConversationKey(for conversationId: String, reason: KeyRotationReason = .manual) async throws -> Bool {
        guard let currentUserId = Auth.auth().currentUser?.uid else {
            throw EncryptionError.keyNotFound
        }

        // Generate new key
        let newKey = SymmetricKey(size: .bits256)

        let snapshot = try await db.collection("conversations").document(conversationId).getDocument()
        let participants = (snapshot.data()?["participants"] as? [String]) ?? [currentUserId]

        let wrappedKeys = try await withTimeout(seconds: 10) {
            try await self.buildWrappedConversationKeys(
                for: participants,
                conversationKey: newKey,
                wrappedBy: currentUserId
            )
        }
        guard wrappedKeys.count == participants.count else {
            throw EncryptionError.peerKeyUnavailable
        }

        let rotationData: [String: Any] = [
            "wrappedKeys": wrappedKeys,
            "conversationKeyVersion": FieldValue.increment(Int64(1)),
            "encryptionVersion": "3.0",
            "sharedEncryptionKey": FieldValue.delete(),
            "encryptionKey": FieldValue.delete(),
            "lastKeyRotation": FieldValue.serverTimestamp(),
            "rotationReason": reason.rawValue,
            "rotatedByDevice": UIDevice.current.identifierForVendor?.uuidString ?? "unknown"
        ]
        try await db.collection("conversations").document(conversationId).setData(rotationData, merge: true)
        await cacheConversationKey(conversationId: conversationId, key: newKey)
        await updateMetrics { $0.keyRotations += 1 }
        return true
    }
    
    enum KeyRotationReason: String, CaseIterable {
        case manual = "manual"
        case userLeft = "user_left"
        case securityBreach = "security_breach"
        case scheduled = "scheduled"
        case corruption = "corruption"
    }
    
    // MARK: - 🔍 KEY VERIFICATION
    func verifyKeyIntegrity(for conversationId: String) async -> KeyIntegrityStatus {
        guard let cachedKey = conversationKeys[conversationId] else {
            return .notFound
        }
        
        do {
            // Test encryption/decryption
            let testMessage = "integrity_test_\(Date().timeIntervalSince1970)"
            let encrypted = try encrypt(text: testMessage, with: cachedKey.key)
            let decrypted = try decrypt(encryptedText: encrypted, with: cachedKey.key)
            
            if decrypted == testMessage {
                return .valid
            } else {
                return .corrupted
            }
        } catch {
            return .corrupted
        }
    }
    
    enum KeyIntegrityStatus {
        case valid
        case corrupted
        case notFound
    }

    func isConversationKeyCached(for conversationId: String) -> Bool {
        guard !conversationId.isEmpty else { return false }
        if let cachedKey = conversationKeys[conversationId], !cachedKey.isExpired {
            return true
        }
        return false
    }
    
    // MARK: - 🚀 BATCH PRELOADING Optimizado
    func preloadConversationKeys(for conversationIds: [String]) async {
        
        await updateMetrics { $0.batchPreloadRequests += 1 }
        let startTime = Date()
        
        await withTaskGroup(of: Void.self) { group in
            for conversationId in conversationIds {
                group.addTask {
                    do {
                        _ = try await self.getConversationKey(for: conversationId)
                    } catch {
                    }
                }
            }
        }
        
        let duration = Date().timeIntervalSince(startTime)
        await updateMetrics {
            $0.averagePreloadTime = (($0.averagePreloadTime * Double($0.batchPreloadRequests - 1)) + duration) / Double($0.batchPreloadRequests)
        }
        
    }

    func encryptChatMedia(
        _ data: Data,
        for conversationId: String,
        messageId: String,
        purpose: ChatMediaPurpose,
        contentType: String,
        fileExtension: String
    ) async throws -> (ciphertext: Data, metadata: EncryptedChatMediaMetadata) {
        let key = try await getConversationKey(for: conversationId)
        let mediaKey = deriveChatMediaKey(
            from: key,
            conversationId: conversationId,
            messageId: messageId,
            purpose: purpose
        )
        let authenticatedData = mediaAuthenticatedData(
            conversationId: conversationId,
            messageId: messageId,
            purpose: purpose,
            contentType: contentType
        )
        // AES sobre el blob completo fuera de MainActor: con imágenes de varios MB
        // el sellado en main congelaba la UI durante el envío.
        let mediaKeyData = mediaKey.withUnsafeBytes { Data($0) }
        let combined = try await Task.detached(priority: .userInitiated) {
            let sealedBox = try AES.GCM.seal(
                data,
                using: SymmetricKey(data: mediaKeyData),
                authenticating: authenticatedData
            )
            guard let combined = sealedBox.combined else {
                throw EncryptionError.encryptionFailed
            }
            return combined
        }.value

        return (
            combined,
            EncryptedChatMediaMetadata(
                purpose: purpose,
                mediaId: messageId,
                contentType: contentType,
                fileExtension: fileExtension,
                plaintextSize: Int64(data.count)
            )
        )
    }

    func decryptChatMedia(
        _ encryptedData: Data,
        metadata: EncryptedChatMediaMetadata,
        for conversationId: String,
        messageId: String
    ) async throws -> Data {
        let key = try await getConversationKey(for: conversationId)
        let mediaKey = deriveChatMediaKey(
            from: key,
            conversationId: conversationId,
            messageId: messageId,
            purpose: metadata.purpose
        )
        let authenticatedData = mediaAuthenticatedData(
            conversationId: conversationId,
            messageId: messageId,
            purpose: metadata.purpose,
            contentType: metadata.contentType
        )
        // Formato legacy 1.0 (blob completo): el descifrado en main congelaba el
        // scroll al hidratar media antigua. El formato por bloques ya va detached.
        let mediaKeyData = mediaKey.withUnsafeBytes { Data($0) }
        return try await Task.detached(priority: .userInitiated) {
            let sealedBox = try AES.GCM.SealedBox(combined: encryptedData)
            return try AES.GCM.open(
                sealedBox,
                using: SymmetricKey(data: mediaKeyData),
                authenticating: authenticatedData
            )
        }.value
    }

    /// Cifra media grande directamente de fichero a fichero. La CPU y el I/O se
    /// ejecutan fuera de `MainActor` y nunca existe un `Data` con el vídeo completo.
    func encryptChatMediaFile(
        at inputURL: URL,
        for conversationId: String,
        messageId: String,
        purpose: ChatMediaPurpose,
        contentType: String,
        fileExtension: String
    ) async throws -> (ciphertextURL: URL, metadata: EncryptedChatMediaMetadata) {
        let key = try await getConversationKey(for: conversationId)
        let mediaKey = deriveChatMediaKey(
            from: key,
            conversationId: conversationId,
            messageId: messageId,
            purpose: purpose
        )
        let authenticatedData = mediaAuthenticatedData(
            conversationId: conversationId,
            messageId: messageId,
            purpose: purpose,
            contentType: contentType
        )
        let mediaKeyData = mediaKey.withUnsafeBytes { Data($0) }
        let outputURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("chat-encrypted-\(UUID().uuidString).bin")

        do {
            let plaintextSize = try await Task.detached(priority: .userInitiated) {
                try ChatMediaChunkedCipher.encryptFile(
                    inputURL: inputURL,
                    outputURL: outputURL,
                    key: SymmetricKey(data: mediaKeyData),
                    authenticatedData: authenticatedData
                )
            }.value

            return (
                outputURL,
                EncryptedChatMediaMetadata(
                    version: ChatMediaChunkedCipher.metadataVersion,
                    algorithm: ChatMediaChunkedCipher.algorithm,
                    purpose: purpose,
                    mediaId: messageId,
                    contentType: contentType,
                    fileExtension: fileExtension,
                    plaintextSize: plaintextSize
                )
            )
        } catch {
            try? FileManager.default.removeItem(at: outputURL)
            throw error
        }
    }

    /// Descifra el formato por bloques directamente al destino local. Los mensajes
    /// existentes con metadata 1.0 siguen usando `decryptChatMedia`.
    func decryptChatMediaFile(
        at encryptedURL: URL,
        to outputURL: URL,
        metadata: EncryptedChatMediaMetadata,
        for conversationId: String,
        messageId: String
    ) async throws {
        guard metadata.version == ChatMediaChunkedCipher.metadataVersion,
              metadata.algorithm == ChatMediaChunkedCipher.algorithm else {
            throw EncryptionError.decryptionFailed
        }

        let key = try await getConversationKey(for: conversationId)
        let mediaKey = deriveChatMediaKey(
            from: key,
            conversationId: conversationId,
            messageId: messageId,
            purpose: metadata.purpose
        )
        let authenticatedData = mediaAuthenticatedData(
            conversationId: conversationId,
            messageId: messageId,
            purpose: metadata.purpose,
            contentType: metadata.contentType
        )
        let mediaKeyData = mediaKey.withUnsafeBytes { Data($0) }

        try await Task.detached(priority: .userInitiated) {
            try ChatMediaChunkedCipher.decryptFile(
                inputURL: encryptedURL,
                outputURL: outputURL,
                key: SymmetricKey(data: mediaKeyData),
                authenticatedData: authenticatedData,
                expectedPlaintextSize: metadata.plaintextSize
            )
        }.value
    }
    
    // MARK: - PUBLIC ENCRYPTION METHODS (Optimizadas con métricas)
    func encryptNovaData(_ text: String, for userId: String) async -> String? {
        guard isEncryptionEnabled else { return text }
        
        do {
            let key = try await getUserKey(for: userId)
            let result = try encrypt(text: text, with: key)
            await updateMetrics { $0.successfulEncryptions += 1 }
            return result
        } catch {
            await updateMetrics {
                $0.encryptionErrors += 1
                $0.lastError = error.localizedDescription
            }
            return text
        }
    }

    func encryptNovaBlob(_ data: Data, for userId: String, purpose: String) async throws -> Data {
        let key = try await getUserKey(for: userId)
        let blobKey = deriveNovaBlobKey(from: key, userId: userId, purpose: purpose)
        let authenticatedData = novaBlobAuthenticatedData(userId: userId, purpose: purpose)
        let sealedBox = try AES.GCM.seal(data, using: blobKey, authenticating: authenticatedData)
        guard let combined = sealedBox.combined else {
            throw EncryptionError.encryptionFailed
        }
        return combined
    }

    func decryptNovaBlob(_ encryptedData: Data, for userId: String, purpose: String) async throws -> Data {
        let key = try await getUserKey(for: userId)
        let blobKey = deriveNovaBlobKey(from: key, userId: userId, purpose: purpose)
        let authenticatedData = novaBlobAuthenticatedData(userId: userId, purpose: purpose)
        let sealedBox = try AES.GCM.SealedBox(combined: encryptedData)
        return try AES.GCM.open(sealedBox, using: blobKey, authenticating: authenticatedData)
    }
    
    func decryptNovaData(_ encryptedText: String, for userId: String) async -> String? {
        guard isEncryptionEnabled else { return encryptedText }
        
        do {
            let key = try await getUserKey(for: userId)
            let result = try decrypt(encryptedText: encryptedText, with: key)
            await updateMetrics { $0.successfulDecryptions += 1 }
            return result
        } catch {
            await updateMetrics {
                $0.decryptionErrors += 1
                $0.lastError = error.localizedDescription
            }
            return encryptedText
        }
    }
    
    // Fail-closed: sin clave utilizable no se devuelve nunca el texto en claro.
    func encryptChatMessage(_ text: String, for conversationId: String) async throws -> String {
        guard isEncryptionEnabled else { throw EncryptionError.encryptionFailed }

        do {
            let key = try await getConversationKey(for: conversationId)
            let result = try encrypt(text: text, with: key)
            await updateMetrics { $0.successfulEncryptions += 1 }
            return result
        } catch {
            await updateMetrics {
                $0.encryptionErrors += 1
                $0.lastError = error.localizedDescription
            }
            throw error
        }
    }
    
    /// Variante estricta para superficies que nunca deben representar el
    /// ciphertext como si fuera contenido del usuario.
    func decryptChatMessageStrict(_ encryptedText: String, for conversationId: String) async throws -> String {
        guard isEncryptionEnabled else { throw EncryptionError.encryptionFailed }

        do {
            let key = try await getConversationKey(for: conversationId)
            let result = try decrypt(encryptedText: encryptedText, with: key)
            await updateMetrics { $0.successfulDecryptions += 1 }
            return result
        } catch {
            await updateMetrics {
                $0.decryptionErrors += 1
                $0.lastError = error.localizedDescription
            }
            throw error
        }
    }

    func decryptChatMessage(_ encryptedText: String, for conversationId: String) async -> String? {
        do {
            return try await decryptChatMessageStrict(encryptedText, for: conversationId)
        } catch {
            // Ciphertext que no se pudo abrir: nil para que nadie lo muestre ni lo
            // cachee como texto. El texto legacy en claro se devuelve tal cual.
            return ChatCiphertextHeuristics.looksLikeCiphertext(encryptedText) ? nil : encryptedText
        }
    }
    
    func encryptUserData(_ text: String, for userId: String) async -> String? {
        guard isEncryptionEnabled else { return text }
        
        do {
            let key = try await getUserKey(for: userId)
            let result = try encrypt(text: text, with: key)
            await updateMetrics { $0.successfulEncryptions += 1 }
            return result
        } catch {
            await updateMetrics {
                $0.encryptionErrors += 1
                $0.lastError = error.localizedDescription
            }
            return text
        }
    }
    
    func decryptUserData(_ encryptedText: String, for userId: String) async -> String? {
        guard isEncryptionEnabled else { return encryptedText }
        
        do {
            let key = try await getUserKey(for: userId)
            let result = try decrypt(encryptedText: encryptedText, with: key)
            await updateMetrics { $0.successfulDecryptions += 1 }
            return result
        } catch {
            await updateMetrics {
                $0.decryptionErrors += 1
                $0.lastError = error.localizedDescription
            }
            return encryptedText
        }
    }
    
    // MARK: - CORE ENCRYPTION (Sin cambios, probado y funcional)
    private func encrypt(text: String, with key: SymmetricKey) throws -> String {
        guard let data = text.data(using: .utf8) else {
            throw EncryptionError.invalidInput
        }
        
        let sealedBox = try AES.GCM.seal(data, using: key)
        return sealedBox.combined?.base64EncodedString() ?? ""
    }
    
    private func decrypt(encryptedText: String, with key: SymmetricKey) throws -> String {
        guard let encryptedData = Data(base64Encoded: encryptedText) else {
            throw EncryptionError.invalidInput
        }
        
        let sealedBox = try AES.GCM.SealedBox(combined: encryptedData)
        let decryptedData = try AES.GCM.open(sealedBox, using: key)
        
        guard let decryptedString = String(data: decryptedData, encoding: .utf8) else {
            throw EncryptionError.decryptionFailed
        }
        
        return decryptedString
    }

    private func deriveChatMediaKey(
        from conversationKey: SymmetricKey,
        conversationId: String,
        messageId: String,
        purpose: ChatMediaPurpose
    ) -> SymmetricKey {
        let salt = Data("moments.chat.media.salt.v1".utf8)
        let info = Data("moments.chat.media.v1|\(conversationId)|\(messageId)|\(purpose.rawValue)".utf8)
        return HKDF<SHA256>.deriveKey(
            inputKeyMaterial: conversationKey,
            salt: salt,
            info: info,
            outputByteCount: 32
        )
    }

    private func mediaAuthenticatedData(
        conversationId: String,
        messageId: String,
        purpose: ChatMediaPurpose,
        contentType: String
    ) -> Data {
        Data("moments.chat.media.aad.v1|\(conversationId)|\(messageId)|\(purpose.rawValue)|\(contentType)".utf8)
    }

    private func deriveNovaBlobKey(
        from userKey: SymmetricKey,
        userId: String,
        purpose: String
    ) -> SymmetricKey {
        let salt = Data("moments.nova.blob.salt.v1".utf8)
        let info = Data("moments.nova.blob.v1|\(userId)|\(purpose)".utf8)
        return HKDF<SHA256>.deriveKey(
            inputKeyMaterial: userKey,
            salt: salt,
            info: info,
            outputByteCount: 32
        )
    }

    private func novaBlobAuthenticatedData(userId: String, purpose: String) -> Data {
        Data("moments.nova.blob.aad.v1|\(userId)|\(purpose)".utf8)
    }
    
    // MARK: - KEYCHAIN OPERATIONS (Mejoradas con mejor error handling)
    nonisolated private func storeKeyInKeychain(key: SymmetricKey, tag: String) throws {
        let keyData = key.withUnsafeBytes { Data($0) }

        // Las claves de conversación las lee MomentsNotificationService con el móvil
        // bloqueado: AfterFirstUnlock. El resto sigue con WhenUnlocked.
        let accessibility = tag.hasPrefix(conversationKeysPrefix)
            ? kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            : kSecAttrAccessibleWhenUnlockedThisDeviceOnly

        let identity: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keyChainService,
            kSecAttrAccount as String: tag
        ]
        var query = identity
        query[kSecValueData as String] = keyData
        query[kSecAttrAccessible as String] = accessibility
        query[kSecAttrSynchronizable as String] = false // No iCloud sync for security

        // Borrar por identidad (sin accesibilidad/valor): si no, un ítem antiguo con
        // otra accesibilidad no coincide y el SecItemAdd falla por duplicado.
        SecItemDelete(identity as CFDictionary)

        let status = SecItemAdd(query as CFDictionary, nil)
        
        guard status == errSecSuccess else {
            throw EncryptionError.keychainError("Failed to store key (\(tag)): \(status)")
        }
    }
    
    /// Cambia la accesibilidad de un ítem existente sin reescribir su valor.
    nonisolated private static func migrateKeychainItemToAfterFirstUnlock(service: String, account: String) {
        let identity: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        let update: [String: Any] = [
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        let status = SecItemUpdate(identity as CFDictionary, update as CFDictionary)
        if status != errSecSuccess && status != errSecItemNotFound {
            AppLog.error("Keychain: no se pudo migrar accesibilidad de \(account): \(status)")
        }
    }

    nonisolated private func retrieveKeyFromKeychain(tag: String) throws -> SymmetricKey {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keyChainService,
            kSecAttrAccount as String: tag,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        
        guard status == errSecSuccess else {
            throw EncryptionError.keychainError("Failed to retrieve key (\(tag)): \(status)")
        }
        
        guard let keyData = result as? Data else {
            throw EncryptionError.keychainError("Invalid key data for: \(tag)")
        }
        
        return SymmetricKey(data: keyData)
    }

    private func storeDataInKeychain(data: Data, tag: String) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keyChainService,
            kSecAttrAccount as String: tag,
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
            kSecAttrSynchronizable as String: false
        ]

        SecItemDelete(query as CFDictionary)

        let status = SecItemAdd(query as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw EncryptionError.keychainError("Failed to store data (\(tag)): \(status)")
        }
    }

    private func retrieveDataFromKeychain(tag: String) throws -> Data {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keyChainService,
            kSecAttrAccount as String: tag,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]

        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)

        guard status == errSecSuccess else {
            throw EncryptionError.keychainError("Failed to retrieve data (\(tag)): \(status)")
        }

        guard let data = result as? Data else {
            throw EncryptionError.keychainError("Invalid keychain data for: \(tag)")
        }

        return data
    }
    
    // MARK: - 📊 METRICS & MONITORING
    private func updateMetrics(_ update: (inout EncryptionMetrics) -> Void) async {
        var metrics = encryptionMetrics
        update(&metrics)
        encryptionMetrics = metrics
    }
    
    // ✅ NUEVA: Para métricas mejoradas
    private func updateEnhancedMetrics(_ update: (inout EnhancedEncryptionMetrics) -> Void) async {
        var metrics = enhancedEncryptionMetrics
        update(&metrics)
        enhancedEncryptionMetrics = metrics
    }
    
    func getDetailedEncryptionInfo() async -> DetailedEncryptionInfo {
        return DetailedEncryptionInfo(
            isEnabled: isEncryptionEnabled,
            status: encryptionStatus,
            userKeysCount: userKeys.count,
            conversationKeysCount: conversationKeys.count,
            hasValidMasterKey: masterKey != nil,
            metrics: encryptionMetrics,
            cacheStatistics: CacheStatistics(
                userKeysCached: userKeys.count,
                conversationKeysCached: conversationKeys.count,
                expiredKeys: userKeys.values.filter { $0.isExpired }.count + conversationKeys.values.filter { $0.isExpired }.count,
                activePreloadTasks: preloadTasks.count
            ),
            keyVersions: getKeyVersionDistribution()
        )
    }
    
    private func getKeyVersionDistribution() -> [String: Int] {
        var distribution: [String: Int] = [:]
        
        for key in userKeys.values {
            distribution[key.version, default: 0] += 1
        }
        
        for key in conversationKeys.values {
            distribution[key.version, default: 0] += 1
        }
        
        return distribution
    }
    
    // MARK: - 🛠️ UTILITY FUNCTIONS
    private func withTimeout<T>(seconds: TimeInterval, operation: @escaping () async throws -> T) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask {
                try await operation()
            }
            
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                throw EncryptionError.timeout
            }
            
            guard let result = try await group.next() else {
                throw EncryptionError.timeout
            }
            
            group.cancelAll()
            return result
        }
    }
    
    /// Tira todas las claves de conversación (memoria + keychain) para forzar que se vuelvan a
    /// desenvolver desde `wrappedKeys` con la identidad vigente. Se usa tras restaurar identidad.
    ///
    /// Barre el keychain por prefijo en vez de limitarse a lo cacheado en memoria: tras reiniciar
    /// la app la caché está vacía pero el keychain sigue guardando las claves inservibles.
    func purgeConversationKeys() async {
        conversationKeys.removeAll()

        for task in preloadTasks.values {
            task.cancel()
        }
        preloadTasks.removeAll()

        let service = keyChainService
        let prefix = conversationKeysPrefix

        await withCheckedContinuation { continuation in
            keyAccessQueue.async {
                let query: [String: Any] = [
                    kSecClass as String: kSecClassGenericPassword,
                    kSecAttrService as String: service,
                    kSecMatchLimit as String: kSecMatchLimitAll,
                    kSecReturnAttributes as String: true
                ]

                var result: AnyObject?
                let status = SecItemCopyMatching(query as CFDictionary, &result)

                guard status == errSecSuccess, let items = result as? [[String: Any]] else {
                    continuation.resume()
                    return
                }

                for item in items {
                    guard
                        let account = item[kSecAttrAccount as String] as? String,
                        account.hasPrefix(prefix)
                    else {
                        continue
                    }

                    let deleteQuery: [String: Any] = [
                        kSecClass as String: kSecClassGenericPassword,
                        kSecAttrService as String: service,
                        kSecAttrAccount as String: account
                    ]
                    SecItemDelete(deleteQuery as CFDictionary)
                }

                continuation.resume()
            }
        }
    }

    // MARK: - LEGACY SUPPORT & CLEANUP
    func deleteUserKeys(for userId: String) async {
        userKeys.removeValue(forKey: userId)
        await cleanupKeychainKey(tag: userKeysPrefix + userId)
    }
    
    func deleteConversationKeys(for conversationId: String) async {
        conversationKeys.removeValue(forKey: conversationId)
        preloadTasks.removeValue(forKey: conversationId)?.cancel()
        await cleanupKeychainKey(tag: conversationKeysPrefix + conversationId)
    }
    
    func deleteAllKeys() async {
        userKeys.removeAll()
        conversationKeys.removeAll()
        
        // Cancel all preload tasks
        for task in preloadTasks.values {
            task.cancel()
        }
        preloadTasks.removeAll()
        
        await withCheckedContinuation { continuation in
            keyAccessQueue.async {
                let query: [String: Any] = [
                    kSecClass as String: kSecClassGenericPassword,
                    kSecAttrService as String: self.keyChainService
                ]
                SecItemDelete(query as CFDictionary)
                continuation.resume()
            }
        }
        
        await updateMetrics { $0.fullResets += 1 }
    }
    
    func toggleEncryption(_ enabled: Bool) async {
        isEncryptionEnabled = enabled
        await updateMetrics { $0.toggleEvents += 1 }
    }
    
    // MARK: - 📊 FIRESTORE METRICS UPLOAD
    func uploadMetricsToFirestore() async {
        guard let currentUserId = Auth.auth().currentUser?.uid else {
            return
        }
        
        do {
            let deviceId = UIDevice.current.identifierForVendor?.uuidString ?? "unknown"
            let appVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "unknown"
            
            // 1. Upload encryption metrics (SISTEMA) - ✅ FIX: Usar FieldValue.serverTimestamp()
            let metricsData: [String: Any] = [
                "successfulEncryptions": enhancedEncryptionMetrics.successfulEncryptions,
                "successfulDecryptions": enhancedEncryptionMetrics.successfulDecryptions,
                "encryptionErrors": enhancedEncryptionMetrics.encryptionErrors,
                "decryptionErrors": enhancedEncryptionMetrics.decryptionErrors,
                "cacheHits": enhancedEncryptionMetrics.cacheHits,
                "keychainHits": enhancedEncryptionMetrics.keychainHits,
                "firestoreHits": enhancedEncryptionMetrics.firestoreHits,
                "firestoreErrors": enhancedEncryptionMetrics.firestoreErrors,
                "newKeysCreated": enhancedEncryptionMetrics.newKeysCreated,
                "keyRotations": enhancedEncryptionMetrics.keyRotations,
                "deviceRecoveries": enhancedEncryptionMetrics.deviceRecoveries,
                "firstInstalls": enhancedEncryptionMetrics.firstInstalls,
                "recoveryErrors": enhancedEncryptionMetrics.recoveryErrors,
                "keyRecoveryFailures": enhancedEncryptionMetrics.keyRecoveryFailures,
                "validatedKeys": enhancedEncryptionMetrics.validatedKeys,
                "corruptedKeys": enhancedEncryptionMetrics.corruptedKeys,
                "emergencyRotations": enhancedEncryptionMetrics.emergencyRotations,
                "backupLocationHits": enhancedEncryptionMetrics.backupLocationHits,
                "legacyLocationHits": enhancedEncryptionMetrics.legacyLocationHits,
                "initializationErrors": enhancedEncryptionMetrics.initializationErrors,
                "recoverySuccessRate": enhancedEncryptionMetrics.recoverySuccessRate,
                "keyIntegrityRate": enhancedEncryptionMetrics.keyIntegrityRate,
                "robustnessScore": enhancedEncryptionMetrics.robustnessScore,
                "lastRecoveryDate": enhancedEncryptionMetrics.lastRecoveryDate ?? NSNull(),
                "lastError": enhancedEncryptionMetrics.lastError ?? NSNull(),
                // ✅ FIX: Usar FieldValue.serverTimestamp() en lugar de Date()
                "timestamp": FieldValue.serverTimestamp(),
                "deviceId": deviceId,
                "appVersion": appVersion,
                "reportedByUserId": currentUserId,
                "systemMetric": true
            ]
            
            try await db.collection("encryption_metrics").addDocument(data: metricsData)
            
            // 2. Upload keychain statistics (SISTEMA) - ✅ FIX: Usar FieldValue.serverTimestamp()
            let keychainStats = await getKeychainStatistics()
            let keychainData: [String: Any] = [
                "userKeysInKeychain": keychainStats.userKeysInKeychain,
                "conversationKeysInKeychain": keychainStats.conversationKeysInKeychain,
                "otherKeysInKeychain": keychainStats.otherKeysInKeychain,
                "totalSizeBytes": keychainStats.totalSizeBytes,
                "userKeysInCache": keychainStats.userKeysInCache,
                "conversationKeysInCache": keychainStats.conversationKeysInCache,
                "totalKeysInKeychain": keychainStats.totalKeysInKeychain,
                "totalKeysInCache": keychainStats.totalKeysInCache,
                "cacheToKeychainRatio": keychainStats.cacheToKeychainRatio,
                "formattedSize": keychainStats.formattedSize,
                "healthStatus": keychainStats.healthStatus,
                // ✅ FIX: Usar FieldValue.serverTimestamp()
                "timestamp": FieldValue.serverTimestamp(),
                "deviceId": deviceId,
                "appVersion": appVersion,
                "reportedByUserId": currentUserId,
                "systemMetric": true
            ]
            
            try await db.collection("keychain_statistics").addDocument(data: keychainData)
            
            // 3. Upload health report (SISTEMA) - ✅ FIX: Usar FieldValue.serverTimestamp()
            let healthReport = await performHealthCheck()
            let healthData: [String: Any] = [
                "masterKeyStatus": healthReport.masterKeyStatus.emoji + " " + healthReport.masterKeyStatus.description,
                "encryptionStatus": healthReport.encryptionStatus.emoji + " " + healthReport.encryptionStatus.description,
                "keychainStatus": healthReport.keychainStatus.emoji + " " + healthReport.keychainStatus.description,
                "cachePerformance": healthReport.cachePerformance,
                "memoryUsage": [
                    "userKeys": healthReport.memoryUsage.userKeys,
                    "conversationKeys": healthReport.memoryUsage.conversationKeys,
                    "total": healthReport.memoryUsage.total,
                    "isHealthy": healthReport.memoryUsage.isHealthy,
                    "formattedSize": healthReport.memoryUsage.formattedSize
                ],
                "overallHealth": healthReport.overallHealth.emoji + " " + healthReport.overallHealth.description,
                "lastError": healthReport.lastError ?? NSNull(),
                // ✅ FIX: Usar FieldValue.serverTimestamp()
                "timestamp": FieldValue.serverTimestamp(),
                "deviceId": deviceId,
                "appVersion": appVersion,
                "reportedByUserId": currentUserId,
                "systemMetric": true
            ]
            
            try await db.collection("encryption_health").addDocument(data: healthData)
            
            
        } catch {
            
            // Log más detallado del error
            _ = error
        }
    }
    
    // MARK: - 🔄 SCHEDULED METRICS UPLOAD
    func startMetricsUploadSchedule() {
        // Subir métricas cada 6 horas (21600 segundos)
        Timer.scheduledTimer(withTimeInterval: 21600, repeats: true) { _ in
            Task {
                await self.uploadMetricsToFirestore()
            }
        }
        
        // También subir métricas al iniciar la app
        Task {
            await self.uploadMetricsToFirestore()
        }
    }
}
