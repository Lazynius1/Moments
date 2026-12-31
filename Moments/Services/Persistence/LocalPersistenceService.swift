import Foundation
import SwiftData
import SwiftUI
import FirebaseAuth
import FirebaseFirestore

// MARK: - ✅ Servicio de persistencia local con SwiftData
// Patrón LOCAL-FIRST: Siempre lee del caché local, luego sincroniza con Firestore en background.

@MainActor
final class LocalPersistenceService: ObservableObject {
    static let shared = LocalPersistenceService()

    static let appGroupID = "group.com.glowsyapp"
    private static let storeFileName = "MomentsLocalCache.store"
    private static let didMigrateStoreKey = "didMigrateSwiftDataToAppGroup"
    
    private var modelContainer: ModelContainer?
    private var modelContext: ModelContext?
    private var messagePersistenceStore: MessagePersistenceStore?
    private var conversationStoreTask: Task<ConversationPersistenceStore, Never>?
    private var conversationWriteTask: Task<Void, Never>?
    
    // MARK: - Configuración
    private let maxFeedMoments = 100      // Máximo moments del feed en caché
    private let maxExploreMoments = 50    // Máximo moments del explorar en caché
    private let maxCachedUsers = 200      // Máximo usuarios en caché
    private let maxDataAgeDays = 7        // Datos más viejos se limpian
    private let maxConversations = 50     // Máximo conversaciones en caché
    // Los mensajes pesan poco (texto + metadatos); un tope alto abarata el scrollback,
    // hace representativos los contadores de ajustes y habilita la búsqueda local.
    // La media pesada tiene su propia cuota LRU en ChatCacheStore.
    private let maxMessagesPerChat = 2000 // Máximo mensajes por chat en caché (disco)
    
    // MARK: - Init
    init() {
        setupContainer()
    }
    
    private func setupContainer() {
        let schema = Schema([
            CachedMoment.self,
            CachedUser.self,
            CachedStory.self,
            CachedConversation.self,
            CachedMessage.self,
            CachedNotification.self,
            CachedConnection.self,
            CachedSearch.self,
            CachedAction.self,
            UserAffinity.self
        ])

        migrateLegacyStoreToAppGroupIfNeeded()
        let storeURL = Self.appGroupStoreURL() ?? Self.defaultStoreURL()

        let config = ModelConfiguration(
            Self.storeFileName,
            schema: schema,
            url: storeURL,
            allowsSave: true
        )

        do {
            modelContainer = try ModelContainer(for: schema, configurations: [config])
            modelContext = modelContainer?.mainContext
            if let modelContainer {
                messagePersistenceStore = MessagePersistenceStore(modelContainer: modelContainer)
            }
        } catch {
            AppLog.debug("⚠️ LocalPersistence: Error de migración, reintentando con reset: \(error)")
            // FALLBACK: Si hay un error de migración (NSCocoaErrorDomain 134110), borrar el cache y reintentar
            resetAndRetry(schema: schema, config: config)
        }
    }

    private static func appGroupStoreURL() -> URL? {
        FileManager.default
            .containerURL(forSecurityApplicationGroupIdentifier: appGroupID)?
            .appendingPathComponent(storeFileName)
    }

    private static func defaultStoreURL() -> URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return appSupport.appendingPathComponent(storeFileName)
    }

    private static func legacyDefaultStoreURL() -> URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return appSupport.appendingPathComponent("default.store")
    }

    private func migrateLegacyStoreToAppGroupIfNeeded() {
        let sharedDefaults = UserDefaults(suiteName: Self.appGroupID)
        guard sharedDefaults?.bool(forKey: Self.didMigrateStoreKey) != true else { return }
        guard let destination = Self.appGroupStoreURL() else { return }

        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory

        let candidates = [
            Self.defaultStoreURL(),
            Self.legacyDefaultStoreURL(),
            appSupport.appendingPathComponent("MomentsLocalCache.store")
        ]

        for source in candidates where FileManager.default.fileExists(atPath: source.path) {
            do {
                if FileManager.default.fileExists(atPath: destination.path) {
                    try FileManager.default.removeItem(at: destination)
                }
                try FileManager.default.createDirectory(
                    at: destination.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                try FileManager.default.copyItem(at: source, to: destination)
                // SQLite nombra los sidecars con guion: <fichero>-shm / <fichero>-wal
                for suffix in ["-shm", "-wal"] {
                    let sidecar = URL(fileURLWithPath: source.path + suffix)
                    if FileManager.default.fileExists(atPath: sidecar.path) {
                        try? FileManager.default.copyItem(
                            at: sidecar,
                            to: URL(fileURLWithPath: destination.path + suffix)
                        )
                    }
                }
                sharedDefaults?.set(true, forKey: Self.didMigrateStoreKey)
                AppLog.debug("✅ LocalPersistence: SwiftData migrado al App Group")
                return
            } catch {
                AppLog.debug("⚠️ LocalPersistence: Fallo migrando store al App Group: \(error)")
            }
        }

        sharedDefaults?.set(true, forKey: Self.didMigrateStoreKey)
    }
    
    private func resetAndRetry(schema: Schema, config: ModelConfiguration) {
        do {
            // 1. Borrar archivo SQLite
            if let storeURL = config.url.absoluteString.hasPrefix("file") ? config.url : nil {
                try FileManager.default.removeItem(at: storeURL)
                // SQLite nombra los sidecars con guion: <fichero>-shm / <fichero>-wal.
                // Dejarlos huérfanos haría que SQLite intentara recuperar el WAL viejo
                // sobre la base recién creada.
                let shmURL = URL(fileURLWithPath: storeURL.path + "-shm")
                let walURL = URL(fileURLWithPath: storeURL.path + "-wal")
                try? FileManager.default.removeItem(at: shmURL)
                try? FileManager.default.removeItem(at: walURL)
                AppLog.debug("🧹 LocalPersistence: Archivos de cache borrados para recuperación")
            }
            
            // 2. Reintentar inicializar
            modelContainer = try ModelContainer(for: schema, configurations: [config])
            modelContext = modelContainer?.mainContext
            if let modelContainer {
                messagePersistenceStore = MessagePersistenceStore(modelContainer: modelContainer)
            }
            AppLog.debug("✅ LocalPersistence: SwiftData recuperado tras reset")
        } catch {
            AppLog.debug("❌ LocalPersistence: Error fatal recreando SwiftData: \(error)")
        }
    }
    
    /// Obtiene el ModelContainer para inyectar en el entorno de SwiftUI
    var container: ModelContainer? {
        return modelContainer
    }
    
    // MARK: - 📝 MOMENTS: Save & Load
    
    /// Guarda un array de Moments del feed en el caché local
    func saveFeedMoments(_ moments: [Moment], sync: Bool = false) {
        guard let context = modelContext else { return }
        
        let section = "feed"
        
        // ✅ SYNC: Si es sincronización completa, borrar lo anterior de esta sección
        if sync {
            let predicate = #Predicate<CachedMoment> { $0.feedSection == section }
            try? context.delete(model: CachedMoment.self, where: predicate)
        }
        
        let momentIds = moments.compactMap { $0.id }
        let predicate = #Predicate<CachedMoment> { momentIds.contains($0.momentId) && $0.feedSection == section }
        let descriptor = FetchDescriptor<CachedMoment>(predicate: predicate)
        let existingMoments = (try? context.fetch(descriptor)) ?? []
        let existingMap = Dictionary(uniqueKeysWithValues: existingMoments.map { ($0.momentId, $0) })
        
        for moment in moments {
            let cached = CachedMoment.from(moment, section: section)
            
            if let existing = existingMap[cached.momentId] {
                updateCachedMoment(existing, from: cached)
            } else {
                context.insert(cached)
            }
        }
        
        saveContext()
        trimFeedMoments()
    }
    
    /// Guarda moments del Explorar en el caché local
    func saveExploreMoments(_ moments: [Moment], sync: Bool = false) {
        guard let context = modelContext else { return }
        
        let section = "explore"
        
        // ✅ SYNC: Borrar lo anterior de esta sección
        if sync {
            let predicate = #Predicate<CachedMoment> { $0.feedSection == section }
            try? context.delete(model: CachedMoment.self, where: predicate)
        }
        
        let momentIds = moments.compactMap { $0.id }
        let predicate = #Predicate<CachedMoment> { momentIds.contains($0.momentId) && $0.feedSection == section }
        let descriptor = FetchDescriptor<CachedMoment>(predicate: predicate)
        let existingMoments = (try? context.fetch(descriptor)) ?? []
        let existingMap = Dictionary(uniqueKeysWithValues: existingMoments.map { ($0.momentId, $0) })
        
        for moment in moments {
            let cached = CachedMoment.from(moment, section: section)
            
            if let existing = existingMap[cached.momentId] {
                updateCachedMoment(existing, from: cached)
            } else {
                context.insert(cached)
            }
        }
        
        saveContext()
        trimExploreMoments()
    }
    
    private func profileMomentsSection(userId: String, viewerId: String?) -> String {
        if let viewerId, !viewerId.isEmpty {
            return "profile_\(viewerId)_\(userId)"
        }
        return "profile_\(userId)"
    }

    /// Guarda moments del perfil de un usuario
    func saveProfileMoments(_ moments: [Moment], userId: String, viewerId: String? = nil, sync: Bool = true) {
        guard let context = modelContext else { return }
        
        let section = profileMomentsSection(userId: userId, viewerId: viewerId)
        
        // ✅ SYNC: Borrar lo anterior de este perfil (por defecto true para perfiles)
        if sync {
            let predicate = #Predicate<CachedMoment> { $0.feedSection == section }
            try? context.delete(model: CachedMoment.self, where: predicate)
        }
        
        let momentIds = moments.compactMap { $0.id }
        let predicate = #Predicate<CachedMoment> { momentIds.contains($0.momentId) && $0.feedSection == section }
        let descriptor = FetchDescriptor<CachedMoment>(predicate: predicate)
        let existingMoments = (try? context.fetch(descriptor)) ?? []
        let existingMap = Dictionary(uniqueKeysWithValues: existingMoments.map { ($0.momentId, $0) })
        
        for moment in moments {
            let cached = CachedMoment.from(moment, section: section)
            
            if let existing = existingMap[cached.momentId] {
                updateCachedMoment(existing, from: cached)
            } else {
                context.insert(cached)
            }
        }
        
        saveContext()
    }
    
    /// Carga moments del feed desde el caché local
    func loadFeedMoments() -> [Moment] {
        guard let context = modelContext else { return [] }
        
        let section = "feed"
        let predicate = #Predicate<CachedMoment> { $0.feedSection == section }
        var descriptor = FetchDescriptor<CachedMoment>(
            predicate: predicate,
            sortBy: [SortDescriptor(\.timestamp, order: .reverse)]
        )
        descriptor.fetchLimit = maxFeedMoments
        
        do {
            let cached = try context.fetch(descriptor)
            return cached.compactMap { $0.toMoment() }
        } catch {
            AppLog.debug("❌ LocalPersistence: Error al cargar feed: \(error)")
            return []
        }
    }
    
    /// Carga moments del Explorar desde el caché local
    func loadExploreMoments() -> [Moment] {
        guard let context = modelContext else { return [] }
        
        let section = "explore"
        let predicate = #Predicate<CachedMoment> { $0.feedSection == section }
        var descriptor = FetchDescriptor<CachedMoment>(
            predicate: predicate,
            sortBy: [SortDescriptor(\.timestamp, order: .reverse)]
        )
        descriptor.fetchLimit = maxExploreMoments
        
        do {
            let cached = try context.fetch(descriptor)
            return cached.compactMap { $0.toMoment() }
        } catch {
            AppLog.debug("❌ LocalPersistence: Error al cargar explore: \(error)")
            return []
        }
    }
    
    /// Carga moments del perfil de un usuario
    func loadProfileMoments(userId: String, viewerId: String? = nil) -> [Moment] {
        guard let context = modelContext else { return [] }
        
        let section = profileMomentsSection(userId: userId, viewerId: viewerId)
        let predicate = #Predicate<CachedMoment> { $0.feedSection == section }
        var descriptor = FetchDescriptor<CachedMoment>(
            predicate: predicate,
            sortBy: [SortDescriptor(\.timestamp, order: .reverse)]
        )
        descriptor.fetchLimit = 50
        
        do {
            let cached = try context.fetch(descriptor)
            return sortProfileMoments(cached.compactMap { $0.toMoment() })
        } catch {
            AppLog.debug("❌ LocalPersistence: Error al cargar perfil: \(error)")
            return []
        }
    }

    private func sortProfileMoments(_ moments: [Moment]) -> [Moment] {
        moments.sorted { lhs, rhs in
            let lhsPinned = lhs.isPinned == true
            let rhsPinned = rhs.isPinned == true
            if lhsPinned != rhsPinned {
                return lhsPinned && !rhsPinned
            }
            if lhsPinned, rhsPinned {
                let lhsPinnedAt = lhs.pinnedAt ?? lhs.timestamp
                let rhsPinnedAt = rhs.pinnedAt ?? rhs.timestamp
                if lhsPinnedAt != rhsPinnedAt {
                    return lhsPinnedAt > rhsPinnedAt
                }
            }
            return lhs.timestamp > rhs.timestamp
        }
    }
    
    // MARK: - 👤 USERS: Save & Load
    
    /// Guarda un usuario en el caché local
    func saveUser(_ user: AppUser, section: String = "profile") {
        guard let context = modelContext else { return }
        
        let cached = CachedUser.from(user, section: section)
        
        let userId = cached.userId
        let predicate = #Predicate<CachedUser> { $0.userId == userId }
        let descriptor = FetchDescriptor<CachedUser>(predicate: predicate)
        
        if let existing = try? context.fetch(descriptor).first {
            updateCachedUser(existing, from: cached)
        } else {
            context.insert(cached)
        }
        
        saveContext()
    }
    
    /// Guarda el usuario actual (currentUser) con prioridad
    func saveCurrentUser(_ user: AppUser) {
        saveUser(user, section: "currentUser")
    }
    
    /// Carga un usuario del caché local
    func loadUser(userId: String) -> AppUser? {
        guard let context = modelContext else { return nil }
        
        let predicate = #Predicate<CachedUser> { $0.userId == userId }
        let descriptor = FetchDescriptor<CachedUser>(predicate: predicate)
        
        do {
            if let cached = try context.fetch(descriptor).first {
                return cached.toAppUser()
            }
        } catch {
            AppLog.debug("❌ LocalPersistence: Error al cargar usuario: \(error)")
        }
        
        return nil
    }
    
    /// Carga el usuario actual del caché
    func loadCurrentUser() -> AppUser? {
        guard let context = modelContext else { return nil }
        
        let section = "currentUser"
        let predicate = #Predicate<CachedUser> { $0.cacheSection == section }
        let descriptor = FetchDescriptor<CachedUser>(predicate: predicate)
        
        do {
            if let cached = try context.fetch(descriptor).first {
                return cached.toAppUser()
            }
        } catch {
            AppLog.debug("❌ LocalPersistence: Error al cargar usuario actual: \(error)")
        }
        
        return nil
    }
    
    // MARK: - STORIES
    
    func saveStories(_ stories: [Story], sync: Bool = false) {
        guard let context = modelContext else { return }
        
        // ✅ SYNC: Si es sincronización completa, borrar todo lo anterior
        if sync {
            try? context.delete(model: CachedStory.self)
        }
        
        // Batch fetch existing stories to avoid duplicates
        let storyIds = stories.compactMap { $0.id }
        let predicate = #Predicate<CachedStory> { storyIds.contains($0.id) }
        let descriptor = FetchDescriptor<CachedStory>(predicate: predicate)
        let existingStories = (try? context.fetch(descriptor)) ?? []
        let existingMap = Dictionary(uniqueKeysWithValues: existingStories.map { ($0.id, $0) })
        
        for story in stories {
            if let cached = CachedStory.fromStory(story) {
                if let existing = existingMap[story.id ?? ""] {
                    // Update existing story if needed (though stories are mostly static)
                    context.delete(existing)
                }
                context.insert(cached)
            }
        }
        saveContext()
    }
    
    /// Borra una historia específica de forma global por su ID
    func deleteStory(storyId: String) {
        guard let context = modelContext else { return }
        let predicate = #Predicate<CachedStory> { $0.id == storyId }
        try? context.delete(model: CachedStory.self, where: predicate)
        saveContext()
    }
    
    /// Borra todas las historias de un usuario específico del caché
    func deleteStories(for userId: String) {
        guard let context = modelContext else { return }
        let predicate = #Predicate<CachedStory> { $0.authorId == userId }
        try? context.delete(model: CachedStory.self, where: predicate)
        saveContext()
    }
    
    func loadStories(userId: String) -> [Story] {
        guard let context = modelContext else { return [] }
        
        let predicate = #Predicate<CachedStory> { $0.authorId == userId }
        let descriptor = FetchDescriptor<CachedStory>(predicate: predicate, sortBy: [SortDescriptor(\.timestamp, order: .forward)])
        
        do {
            let cachedStories = try context.fetch(descriptor)
            // Filtrar las que ya expiraron localmente por si acaso
            let now = Date()
            return cachedStories.filter { $0.expirationDate > now }.map { $0.toStory() }
        } catch {
            AppLog.debug("❌ LocalPersistence: Error al cargar historias: \(error)")
            return []
        }
    }
    
    func cleanupOldStories() {
        guard let context = modelContext else { return }
        
        let now = Date()
        let predicate = #Predicate<CachedStory> { $0.expirationDate < now }
        
        do {
            try context.delete(model: CachedStory.self, where: predicate)
            saveContext()
        } catch {
            AppLog.debug("❌ LocalPersistence: Error limpiando historias antiguas: \(error)")
        }
    }

    // MARK: - 💬 MESSAGING: Save & Load
    
    /// Guarda una lista de conversaciones en el caché local
    private func conversationStore() -> Task<ConversationPersistenceStore, Never>? {
        if let conversationStoreTask { return conversationStoreTask }
        guard let modelContainer else { return nil }
        // Create the ModelActor off the main thread so its ModelContext gets a
        // background executor rather than inheriting the UI's executor.
        let task = Task.detached(priority: .utility) {
            ConversationPersistenceStore(modelContainer: modelContainer)
        }
        conversationStoreTask = task
        return task
    }

    func saveConversations(_ conversations: [Conversation], sync: Bool = false) {
        guard let store = conversationStore(), let viewerId = Auth.auth().currentUser?.uid else { return }
        do {
            let data = try JSONEncoder().encode(conversations)
            let previous = conversationWriteTask
            conversationWriteTask = Task {
                // Preserve snapshot order and optimistic read/pin/archive writes.
                await previous?.value
                guard Auth.auth().currentUser?.uid == viewerId else { return }
                do { try await store.value.save(encodedConversations: data, sync: sync) }
                catch { AppLog.error("Conversation cache save failed: \(error.localizedDescription)") }
            }
        } catch {
            AppLog.error("Conversation cache encode failed: \(error.localizedDescription)")
        }
    }

    private func enqueueConversationCacheDeletion(conversationId: String? = nil) {
        guard let store = conversationStore() else { return }
        let previous = conversationWriteTask
        conversationWriteTask = Task {
            await previous?.value
            do { try await store.value.delete(conversationId: conversationId) }
            catch { AppLog.error("Conversation cache delete failed: \(error.localizedDescription)") }
        }
    }

    func loadConversationsInBackground() async -> [Conversation] {
        guard let store = conversationStore() else { return [] }
        await conversationWriteTask?.value
        do {
            let data = try await store.value.load()
            return try JSONDecoder().decode([Conversation].self, from: data)
        } catch {
            AppLog.error("Conversation cache load failed: \(error.localizedDescription)")
            return []
        }
    }

    /// Carga la lista de conversaciones desde el caché local
    func loadConversations() -> [Conversation] {
        guard let context = modelContext else { return [] }
        
        let descriptor = FetchDescriptor<CachedConversation>(
            sortBy: [SortDescriptor(\.timestamp, order: .reverse)]
        )
        
        do {
            let cached = try context.fetch(descriptor)
            // ✅ Sort by isPinned in memory since Foundation's SortDescriptor for Bool 
            // often requires NSObject inheritance which conflicts with SwiftData macros.
            return cached
                .sorted { ($0.isPinned ? 1 : 0) > ($1.isPinned ? 1 : 0) }
                .map { $0.toConversation() }
        } catch {
            AppLog.debug("❌ LocalPersistence: Error al cargar conversaciones: \(error)")
            return []
        }
    }
    
    func markMessageDeletedForEveryone(conversationId: String, messageId: String) {
        guard let context = modelContext else { return }

        let predicate = #Predicate<CachedMessage> {
            $0.conversationId == conversationId && $0.id == messageId
        }
        var descriptor = FetchDescriptor<CachedMessage>(predicate: predicate)
        descriptor.fetchLimit = 1

        guard let existing = (try? context.fetch(descriptor))?.first else { return }

        existing.isDeleted = true
        existing.deletedAt = Date()
        existing.content = nil
        existing.mediaUrl = nil
        existing.thumbnailUrl = nil
        existing.mediaObjectPath = nil
        existing.thumbnailObjectPath = nil
        existing.mediaEncryptionData = nil
        existing.thumbnailEncryptionData = nil
        existing.audioWaveformData = nil
        existing.lastSyncedAt = Date()

        saveContext()
        ChatCacheStore.deleteMessageFiles(conversationId: conversationId, messageId: messageId)
    }

    func removeCachedMessage(conversationId: String, messageId: String) {
        // La media descifrada se borra siempre, aunque el registro ya no exista
        // (p. ej. mensajes podados del cache cuyo fichero sigue en disco).
        ChatCacheStore.deleteMessageFiles(conversationId: conversationId, messageId: messageId)

        guard let context = modelContext else { return }

        let predicate = #Predicate<CachedMessage> {
            $0.conversationId == conversationId && $0.id == messageId
        }
        var descriptor = FetchDescriptor<CachedMessage>(predicate: predicate)
        descriptor.fetchLimit = 1

        guard let existing = (try? context.fetch(descriptor))?.first else { return }
        context.delete(existing)
        saveContext()
    }

    /// Guarda mensajes de una conversación en el caché local
    func saveMessages(_ messages: [EnhancedMessage], conversationId: String, sync: Bool = false) {
        guard let context = modelContext else { return }
        
        // ✅ SYNC: Si es sincronización completa, borrar lo anterior de esta conversación
        if sync {
            let predicate = #Predicate<CachedMessage> { $0.conversationId == conversationId }
            try? context.delete(model: CachedMessage.self, where: predicate)
        }
        
        let messageIds = messages.map { $0.id }
        let predicate = #Predicate<CachedMessage> { messageIds.contains($0.id) }
        let descriptor = FetchDescriptor<CachedMessage>(predicate: predicate)
        let existingMessages = (try? context.fetch(descriptor)) ?? []
        let existingMap = Dictionary(uniqueKeysWithValues: existingMessages.map { ($0.id, $0) })
        let messagesToSave = warmDiskMediaURLs(in: messages)
        
        for message in messagesToSave {
            let cached = CachedMessage.from(message)
            
            if let existing = existingMap[message.id] {
                updateCachedMessage(existing, from: cached)
            } else {
                context.insert(cached)
            }
        }
        
        saveContext()
        trimMessages(for: conversationId)
    }

    /// Añade mensajes antiguos (paginación) sin borrar el caché existente.
    func appendMessages(_ messages: [EnhancedMessage], conversationId: String) {
        guard !messages.isEmpty else { return }
        saveMessages(messages, conversationId: conversationId, sync: false)
    }

    /// Variante asíncrona para rutas calientes de chat. El `ModelContext` que escribe
    /// vive en `MessagePersistenceStore`, no en el actor principal.
    func saveMessagesInBackground(
        _ messages: [EnhancedMessage],
        conversationId: String,
        sync: Bool = false
    ) async {
        guard !messages.isEmpty || sync else { return }
        guard let messagePersistenceStore else {
            saveMessages(messages, conversationId: conversationId, sync: sync)
            return
        }

        do {
            let warmed = warmDiskMediaURLs(in: messages)
            let encoded = try JSONEncoder().encode(warmed)
            try await messagePersistenceStore.save(
                encodedMessages: encoded,
                conversationId: conversationId,
                sync: sync
            )
        } catch {
            AppLog.error("LocalPersistence background message save failed: \(error.localizedDescription)")
        }
    }

    func appendMessagesInBackground(
        _ messages: [EnhancedMessage],
        conversationId: String
    ) async {
        guard !messages.isEmpty else { return }
        await saveMessagesInBackground(messages, conversationId: conversationId, sync: false)
    }

    /// Reconciles a known remote window while preserving older cached history outside that window.
    func reconcileMessages(_ messages: [EnhancedMessage], conversationId: String) {
        guard let context = modelContext else { return }
        saveMessages(messages, conversationId: conversationId, sync: false)
        guard let oldestRemoteTimestamp = messages.map(\.timestamp).min() else { return }

        let remoteIds = Set(messages.map(\.id))
        let predicate = #Predicate<CachedMessage> {
            $0.conversationId == conversationId && $0.timestamp >= oldestRemoteTimestamp
        }
        let descriptor = FetchDescriptor<CachedMessage>(predicate: predicate)
        let cachedWindow = (try? context.fetch(descriptor)) ?? []

        for cached in cachedWindow where !remoteIds.contains(cached.id) {
            context.delete(cached)
        }

        saveContext()
        trimMessages(for: conversationId)
    }

    func reconcileMessagesInBackground(
        _ messages: [EnhancedMessage],
        conversationId: String
    ) async {
        guard !messages.isEmpty else { return }
        guard let messagePersistenceStore else {
            reconcileMessages(messages, conversationId: conversationId)
            return
        }

        do {
            let warmed = warmDiskMediaURLs(in: messages)
            let encoded = try JSONEncoder().encode(warmed)
            try await messagePersistenceStore.reconcile(
                encodedMessages: encoded,
                conversationId: conversationId
            )
        } catch {
            AppLog.error("LocalPersistence background reconcile failed: \(error.localizedDescription)")
        }
    }
    
    func messageExists(conversationId: String, messageId: String) -> Bool {
        guard let context = modelContext else { return false }

        let predicate = #Predicate<CachedMessage> {
            $0.conversationId == conversationId && $0.id == messageId
        }
        var descriptor = FetchDescriptor<CachedMessage>(predicate: predicate)
        descriptor.fetchLimit = 1

        return ((try? context.fetch(descriptor)) ?? []).isEmpty == false
    }

    func lastMessageTimestamp(for conversationId: String) -> Date? {
        lastMessageSyncCursor(for: conversationId)?.timestamp
    }

    func lastMessageSyncCursor(for conversationId: String) -> MessageSyncCursor? {
        guard let context = modelContext else { return nil }

        let predicate = #Predicate<CachedMessage> { $0.conversationId == conversationId }
        var descriptor = FetchDescriptor<CachedMessage>(
            predicate: predicate,
            sortBy: [
                SortDescriptor(\.timestamp, order: .reverse),
                SortDescriptor(\.id, order: .reverse)
            ]
        )
        descriptor.fetchLimit = 1

        guard let message = (try? context.fetch(descriptor))?.first else { return nil }
        return MessageSyncCursor(timestamp: message.timestamp, messageId: message.id)
    }

    func upsertConversationPreview(from message: EnhancedMessage) {
        guard let context = modelContext else { return }

        let conversationId = message.conversationId
        let predicate = #Predicate<CachedConversation> { $0.id == conversationId }
        let descriptor = FetchDescriptor<CachedConversation>(predicate: predicate)
        let existing = (try? context.fetch(descriptor))?.first

        if let existing {
            existing.lastMessage = message.preview
            existing.timestamp = message.timestamp
            existing.lastMessageSenderId = message.senderId
            if message.senderId == Auth.auth().currentUser?.uid {
                existing.lastMessageSeenAtData = nil
                existing.lastMessageReactionData = nil
            }
            existing.lastSyncedAt = Date()

            if let currentUserId = Auth.auth().currentUser?.uid,
               message.senderId != currentUserId {
                var readStatus = (try? JSONDecoder().decode([String: Bool].self, from: existing.readStatusData ?? Data()))
                    ?? [:]
                readStatus[currentUserId] = false
                existing.readStatusData = try? JSONEncoder().encode(readStatus)
            }
        } else {
            let currentUserId = Auth.auth().currentUser?.uid ?? ""
            var readStatus: [String: Bool] = [:]
            if !currentUserId.isEmpty {
                readStatus[currentUserId] = message.senderId == currentUserId
            }

            let cached = CachedConversation(
                id: conversationId,
                participants: [],
                lastMessage: message.preview,
                timestamp: message.timestamp,
                readStatusData: try? JSONEncoder().encode(readStatus),
                otherParticipantId: message.senderId == currentUserId ? "" : message.senderId,
                otherParticipantUsername: nil,
                otherParticipantProfileImagePath: nil,
                isPinned: false,
                isMuted: false,
                isArchived: false,
                lastMessageSenderId: message.senderId,
                lastSyncedAt: Date()
            )
            context.insert(cached)
        }

        saveContext()
        trimConversations()
    }

    /// Carga rápida sin I/O de disco por mensaje (local-first: warm/ingest/listeners).
    func loadMessagesFast(conversationId: String) -> [EnhancedMessage] {
        guard let context = modelContext else { return [] }

        let predicate = #Predicate<CachedMessage> { $0.conversationId == conversationId }
        let descriptor = FetchDescriptor<CachedMessage>(
            predicate: predicate,
            sortBy: [SortDescriptor(\.timestamp, order: .forward)]
        )

        do {
            let cached = try context.fetch(descriptor)
            return cached.map { $0.toEnhancedMessage() }
        } catch {
            AppLog.debug("❌ LocalPersistence: Error al cargar mensajes (fast): \(error)")
            return []
        }
    }

    func loadMessagesInBackground(conversationId: String) async -> [EnhancedMessage] {
        guard let messagePersistenceStore else {
            return loadMessagesFast(conversationId: conversationId)
        }
        do {
            let encoded = try await messagePersistenceStore.allMessages(conversationId: conversationId)
            guard !encoded.isEmpty else { return [] }
            return try JSONDecoder().decode([EnhancedMessage].self, from: encoded)
        } catch {
            AppLog.error("LocalPersistence background message fetch failed: \(error.localizedDescription)")
            return []
        }
    }

    /// Mensajes concretos por ID leídos en el contexto de fondo (no bloquea el hilo
    /// principal). Si no hay store de fondo, cae a la lectura en el contexto principal.
    func loadMessagesInBackground(conversationId: String, ids: [String]) async -> [EnhancedMessage] {
        guard !ids.isEmpty else { return [] }
        guard let messagePersistenceStore else {
            let wanted = Set(ids)
            return loadMessagesFast(conversationId: conversationId).filter { wanted.contains($0.id) }
        }
        do {
            let encoded = try await messagePersistenceStore.messages(conversationId: conversationId, ids: ids)
            guard !encoded.isEmpty else { return [] }
            return try JSONDecoder().decode([EnhancedMessage].self, from: encoded)
        } catch {
            AppLog.error("LocalPersistence background id fetch failed: \(error.localizedDescription)")
            return []
        }
    }

    /// Últimos N mensajes desde SwiftData (sin cargar todo el historial en RAM).
    func loadRecentMessagesFast(
        conversationId: String,
        limit: Int,
        cutoffDate: Date? = nil
    ) -> [EnhancedMessage] {
        guard limit > 0, let context = modelContext else { return [] }

        let predicate = #Predicate<CachedMessage> { $0.conversationId == conversationId }
        var descriptor = FetchDescriptor<CachedMessage>(
            predicate: predicate,
            sortBy: [
                SortDescriptor(\.timestamp, order: .reverse),
                SortDescriptor(\.id, order: .reverse)
            ]
        )
        descriptor.fetchLimit = limit

        guard var cached = try? context.fetch(descriptor) else { return [] }
        if let cutoffDate {
            cached = cached.filter { $0.timestamp > cutoffDate }
        }
        return cached.reversed().map { $0.toEnhancedMessage() }
    }

    func loadRecentMessagesInBackground(
        conversationId: String,
        limit: Int,
        cutoffDate: Date? = nil
    ) async -> [EnhancedMessage] {
        guard let messagePersistenceStore else {
            return loadRecentMessagesFast(
                conversationId: conversationId,
                limit: limit,
                cutoffDate: cutoffDate
            )
        }

        do {
            let encoded = try await messagePersistenceStore.recentMessages(
                conversationId: conversationId,
                limit: limit,
                cutoffDate: cutoffDate
            )
            guard !encoded.isEmpty else { return [] }
            return try JSONDecoder().decode([EnhancedMessage].self, from: encoded)
        } catch {
            AppLog.error("LocalPersistence background recent fetch failed: \(error.localizedDescription)")
            return []
        }
    }

    /// Página de mensajes estrictamente anteriores al cursor (paginación lazy desde disco).
    func loadMessagesBefore(
        conversationId: String,
        cursor: MessageSyncCursor,
        cutoffDate: Date? = nil,
        limit: Int
    ) -> [EnhancedMessage] {
        guard limit > 0, let context = modelContext else { return [] }

        let cutoff = cutoffDate
        let predicate = #Predicate<CachedMessage> {
            $0.conversationId == conversationId
                && (cutoff == nil || $0.timestamp > cutoff!)
                && (
                    $0.timestamp < cursor.timestamp
                        || ($0.timestamp == cursor.timestamp && $0.id < cursor.messageId)
                )
        }
        var descriptor = FetchDescriptor<CachedMessage>(
            predicate: predicate,
            sortBy: [
                SortDescriptor(\.timestamp, order: .reverse),
                SortDescriptor(\.id, order: .reverse)
            ]
        )
        descriptor.fetchLimit = limit

        guard let cached = try? context.fetch(descriptor) else { return [] }
        return cached.reversed().map { $0.toEnhancedMessage() }
    }

    func loadMessagesBeforeInBackground(
        conversationId: String,
        cursor: MessageSyncCursor,
        cutoffDate: Date? = nil,
        limit: Int
    ) async -> [EnhancedMessage] {
        guard let messagePersistenceStore else {
            return loadMessagesBefore(
                conversationId: conversationId,
                cursor: cursor,
                cutoffDate: cutoffDate,
                limit: limit
            )
        }

        do {
            let encoded = try await messagePersistenceStore.messagesBefore(
                conversationId: conversationId,
                cursor: cursor,
                cutoffDate: cutoffDate,
                limit: limit
            )
            guard !encoded.isEmpty else { return [] }
            return try JSONDecoder().decode([EnhancedMessage].self, from: encoded)
        } catch {
            AppLog.error("LocalPersistence background older fetch failed: \(error.localizedDescription)")
            return []
        }
    }

    /// Página de mensajes estrictamente posteriores al cursor (incluye el ancla si coincide).
    func loadMessagesAfter(
        conversationId: String,
        cursor: MessageSyncCursor,
        cutoffDate: Date? = nil,
        limit: Int
    ) -> [EnhancedMessage] {
        guard limit > 0, let context = modelContext else { return [] }

        let cutoff = cutoffDate
        let predicate = #Predicate<CachedMessage> {
            $0.conversationId == conversationId
                && (cutoff == nil || $0.timestamp > cutoff!)
                && (
                    $0.timestamp > cursor.timestamp
                        || ($0.timestamp == cursor.timestamp && $0.id >= cursor.messageId)
                )
        }
        var descriptor = FetchDescriptor<CachedMessage>(
            predicate: predicate,
            sortBy: [
                SortDescriptor(\.timestamp, order: .forward),
                SortDescriptor(\.id, order: .forward)
            ]
        )
        descriptor.fetchLimit = limit

        guard let cached = try? context.fetch(descriptor) else { return [] }
        return cached.map { $0.toEnhancedMessage() }
    }

    func loadMessagesAfterInBackground(
        conversationId: String,
        cursor: MessageSyncCursor,
        cutoffDate: Date? = nil,
        limit: Int
    ) async -> [EnhancedMessage] {
        guard let messagePersistenceStore else {
            return loadMessagesAfter(
                conversationId: conversationId,
                cursor: cursor,
                cutoffDate: cutoffDate,
                limit: limit
            )
        }

        do {
            let encoded = try await messagePersistenceStore.messagesAfter(
                conversationId: conversationId,
                cursor: cursor,
                cutoffDate: cutoffDate,
                limit: limit
            )
            guard !encoded.isEmpty else { return [] }
            return try JSONDecoder().decode([EnhancedMessage].self, from: encoded)
        } catch {
            AppLog.error("LocalPersistence background newer fetch failed: \(error.localizedDescription)")
            return []
        }
    }

    func messageExistsInBackground(conversationId: String, messageId: String) async -> Bool {
        guard let messagePersistenceStore else {
            return messageExists(conversationId: conversationId, messageId: messageId)
        }
        do {
            return try await messagePersistenceStore.containsMessage(
                conversationId: conversationId,
                messageId: messageId
            )
        } catch {
            AppLog.error("LocalPersistence background existence check failed: \(error.localizedDescription)")
            return false
        }
    }

    func lastMessageSyncCursorInBackground(for conversationId: String) async -> MessageSyncCursor? {
        guard let messagePersistenceStore else {
            return lastMessageSyncCursor(for: conversationId)
        }
        do {
            return try await messagePersistenceStore.lastCursor(conversationId: conversationId)
        } catch {
            AppLog.error("LocalPersistence background cursor fetch failed: \(error.localizedDescription)")
            return nil
        }
    }

    /// Búsqueda local en caché SwiftData (texto descifrado ya persistido).
    func searchMessageIds(conversationId: String, query: String, limit: Int = 100) -> [String] {
        guard limit > 0, let context = modelContext else { return [] }

        let normalizedQuery = query
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
        guard !normalizedQuery.isEmpty else { return [] }

        let predicate = #Predicate<CachedMessage> { $0.conversationId == conversationId }
        let descriptor = FetchDescriptor<CachedMessage>(
            predicate: predicate,
            sortBy: [SortDescriptor(\.timestamp, order: .forward)]
        )

        guard let cached = try? context.fetch(descriptor) else { return [] }

        var matches: [String] = []
        matches.reserveCapacity(min(limit, cached.count))

        for message in cached {
            guard message.typeString == MessageType.text.rawValue else { continue }
            let searchable = (message.content ?? "")
                .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
            guard searchable.contains(normalizedQuery) else { continue }
            matches.append(message.id)
            if matches.count >= limit { break }
        }

        return matches
    }

    /// Búsqueda global de texto en todas las conversaciones cacheadas (estilo inbox).
    /// Filtra en SQLite vía predicado (insensible a mayúsculas y tildes) y excluye
    /// borrados y mensajes en modo efímero.
    func searchMessagesGlobally(query: String, limit: Int = 50) -> [EnhancedMessage] {
        guard limit > 0, let context = modelContext else { return [] }

        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedQuery.isEmpty else { return [] }

        let textRaw = MessageType.text.rawValue
        let predicate = #Predicate<CachedMessage> { message in
            message.typeString == textRaw
                && !message.isDeleted
                && !message.isVanishModeMessage
                && message.content?.localizedStandardContains(trimmedQuery) == true
        }

        var descriptor = FetchDescriptor<CachedMessage>(
            predicate: predicate,
            sortBy: [SortDescriptor(\.timestamp, order: .reverse)]
        )
        descriptor.fetchLimit = limit

        guard let cached = try? context.fetch(descriptor) else { return [] }
        return cached.map { $0.toEnhancedMessage() }
    }

    func markVanishMessagesDismissed(conversationId: String, messageIds: [String], userId: String) {
        guard let context = modelContext, !messageIds.isEmpty else { return }
        let ids = messageIds
        let predicate = #Predicate<CachedMessage> {
            $0.conversationId == conversationId && ids.contains($0.id) && $0.isVanishModeMessage == true
        }
        if let cached = try? context.fetch(FetchDescriptor<CachedMessage>(predicate: predicate)) {
            for message in cached where !message.vanishedFor.contains(userId) {
                message.vanishedFor.append(userId)
            }
            saveContext()
        }
    }

    /// Re-enlaza URLs locales desde App Group (puede ejecutarse fuera del main).
    nonisolated static func applyDiskWarm(to message: EnhancedMessage) -> (mediaUrl: String?, thumbnailUrl: String?, changed: Bool) {
        let warmed = ChatCacheStore.localURLsIfPresent(for: message)
        var changed = false

        if let mediaUrl = warmed.mediaUrl,
           message.mediaUrl != mediaUrl || message.hasMissingLocalMedia {
            changed = true
        }
        if let thumbnailUrl = warmed.thumbnailUrl,
           message.thumbnailUrl != thumbnailUrl || message.hasMissingLocalThumbnail {
            changed = true
        }

        return (warmed.mediaUrl, warmed.thumbnailUrl, changed)
    }

    /// Warm de disco en background; persiste y notifica mensajes actualizados.
    func scheduleWarmDiskMediaURLs(
        conversationId: String,
        onUpdated: @escaping (_ updatedMessages: [EnhancedMessage]) -> Void
    ) {
        Task.detached(priority: .utility) {
            let loaded = await MainActor.run {
                LocalPersistenceService.shared.loadMessagesFast(conversationId: conversationId)
            }
            guard !loaded.isEmpty else { return }

            var relinked: [EnhancedMessage] = []
            var results = loaded

            for index in results.indices {
                let warm = Self.applyDiskWarm(to: results[index])
                guard warm.changed else { continue }

                if let mediaUrl = warm.mediaUrl {
                    results[index].mediaUrl = mediaUrl
                }
                if let thumbnailUrl = warm.thumbnailUrl {
                    results[index].thumbnailUrl = thumbnailUrl
                }
                relinked.append(results[index])
            }

            await MainActor.run {
                if !relinked.isEmpty {
                    LocalPersistenceService.shared.saveMessages(relinked, conversationId: conversationId, sync: false)
                }
                onUpdated(results)
            }
        }
    }

    /// Warm síncrono antes de persistir (ingest / save batch).
    func warmDiskMediaURLs(in messages: [EnhancedMessage]) -> [EnhancedMessage] {
        var results = messages
        for index in results.indices {
            let warm = Self.applyDiskWarm(to: results[index])
            guard warm.changed else { continue }
            if let mediaUrl = warm.mediaUrl {
                results[index].mediaUrl = mediaUrl
            }
            if let thumbnailUrl = warm.thumbnailUrl {
                results[index].thumbnailUrl = thumbnailUrl
            }
        }
        return results
    }

    /// Carga el historial de mensajes de una conversación desde el caché local
    func loadMessages(conversationId: String) -> [EnhancedMessage] {
        let results = loadMessagesFast(conversationId: conversationId)
        guard !results.isEmpty else { return [] }

        var relinked: [EnhancedMessage] = []
        var warmedResults = results

        for index in warmedResults.indices {
            let warm = Self.applyDiskWarm(to: warmedResults[index])
            guard warm.changed else { continue }

            if let mediaUrl = warm.mediaUrl {
                warmedResults[index].mediaUrl = mediaUrl
            }
            if let thumbnailUrl = warm.thumbnailUrl {
                warmedResults[index].thumbnailUrl = thumbnailUrl
            }
            relinked.append(warmedResults[index])
        }

        if !relinked.isEmpty {
            saveMessages(relinked, conversationId: conversationId, sync: false)
        }

        return warmedResults
    }

    /// Elimina del caché local una conversación y su historial de mensajes.
    func deleteConversationCache(conversationId: String) {
        guard let context = modelContext else { return }

        let messageIds = loadMessages(conversationId: conversationId).map(\.id)
        ChatCacheStore.deleteConversation(conversationId, messageIds: messageIds)

        enqueueConversationCacheDeletion(conversationId: conversationId)
        let messagePredicate = #Predicate<CachedMessage> { $0.conversationId == conversationId }

        try? context.delete(model: CachedMessage.self, where: messagePredicate)
        saveContext()
    }

    func cachedMessageCount() -> Int {
        guard let context = modelContext else { return 0 }
        return (try? context.fetchCount(FetchDescriptor<CachedMessage>())) ?? 0
    }

    func unreadMessageCount(for conversationId: String, currentUserId: String, since lastReadAt: Date? = nil) -> Int {
        guard let context = modelContext else { return 0 }
        let predicate: Predicate<CachedMessage>
        if let lastReadAt {
            // Mensajes anteriores al último "leído" del usuario cuentan como leídos aunque el
            // doc individual quedara sin marcar (datos antiguos con isRead desincronizado).
            predicate = #Predicate<CachedMessage> { message in
                message.conversationId == conversationId
                    && message.senderId != currentUserId
                    && !message.isRead
                    && message.timestamp > lastReadAt
            }
        } else {
            predicate = #Predicate<CachedMessage> { message in
                message.conversationId == conversationId && message.senderId != currentUserId && !message.isRead
            }
        }
        let descriptor = FetchDescriptor<CachedMessage>(predicate: predicate)
        return (try? context.fetchCount(descriptor)) ?? 0
    }

    func markMessagesAsRead(conversationId: String, messageIds: [String]) {
        guard let context = modelContext, !messageIds.isEmpty else { return }
        let ids = messageIds
        let predicate = #Predicate<CachedMessage> { message in
            message.conversationId == conversationId && ids.contains(message.id)
        }
        let descriptor = FetchDescriptor<CachedMessage>(predicate: predicate)
        if let cached = try? context.fetch(descriptor) {
            var didUpdate = false
            for message in cached {
                if !message.isRead {
                    message.isRead = true
                    didUpdate = true
                }
            }
            if didUpdate {
                saveContext()
            }
        }
    }

    func updateMessageVanishExpiresAt(conversationId: String, messageId: String, expiresAt: Date) {
        guard let context = modelContext else { return }
        let predicate = #Predicate<CachedMessage> {
            $0.conversationId == conversationId && $0.id == messageId
        }
        if let message = try? context.fetch(FetchDescriptor<CachedMessage>(predicate: predicate)).first {
            message.vanishExpiresAt = expiresAt
            saveContext()
        }
    }

    func updateMessageNoticeContent(conversationId: String, messageId: String, content: String) {
        guard let context = modelContext else { return }
        let predicate = #Predicate<CachedMessage> {
            $0.conversationId == conversationId && $0.id == messageId
        }
        if let message = try? context.fetch(FetchDescriptor<CachedMessage>(predicate: predicate)).first {
            message.content = content
            saveContext()
        }
    }

    func markConversationReadLocally(conversationId: String, currentUserId: String) {
        guard let context = modelContext else { return }
        var didUpdate = false

        let conversationPredicate = #Predicate<CachedConversation> { conversation in
            conversation.id == conversationId
        }
        let conversationDescriptor = FetchDescriptor<CachedConversation>(predicate: conversationPredicate)
        if let cached = try? context.fetch(conversationDescriptor).first {
            var readStatus: [String: Bool] = [:]
            if let existingData = cached.readStatusData {
                readStatus = (try? JSONDecoder().decode([String: Bool].self, from: existingData)) ?? [:]
            }
            if readStatus[currentUserId] != true {
                readStatus[currentUserId] = true
                cached.readStatusData = try? JSONEncoder().encode(readStatus)
                didUpdate = true
            }
        }

        let messagePredicate = #Predicate<CachedMessage> { message in
            message.conversationId == conversationId
                && message.senderId != currentUserId
                && !message.isRead
        }
        if let unreadMessages = try? context.fetch(FetchDescriptor<CachedMessage>(predicate: messagePredicate)) {
            for message in unreadMessages {
                message.isRead = true
                didUpdate = true
            }
        }

        if didUpdate {
            saveContext()
        }
    }

    func cachedMessageKeys(since date: Date) -> Set<String> {
        guard let context = modelContext else { return [] }

        let predicate = #Predicate<CachedMessage> { $0.timestamp >= date }
        let descriptor = FetchDescriptor<CachedMessage>(predicate: predicate)

        guard let messages = try? context.fetch(descriptor) else { return [] }
        return Set(messages.map { "\($0.conversationId):\($0.id)" })
    }

    /// Borra metadatos de chat en SwiftData y toda la media descifrada en disco.
    func clearAllChatCache() {
        guard let context = modelContext else { return }

        enqueueConversationCacheDeletion()
        try? context.delete(model: CachedMessage.self)
        saveContext()
        ChatCacheStore.clearAllMedia()
    }
    
    // MARK: - 🔔 NOTIFICATIONS: Save & Load
    
    /// Guarda una lista de notificaciones en el caché local
    func saveNotifications(_ notifications: [Notification], sync: Bool = false) {
        guard let context = modelContext else { return }
        
        // ✅ SYNC: Borrar notificaciones antiguas si es sync completo
        if sync {
            try? context.delete(model: CachedNotification.self)
        }
        
        let notificationIds = notifications.compactMap { $0.id }
        let predicate = #Predicate<CachedNotification> { notificationIds.contains($0.id) }
        let descriptor = FetchDescriptor<CachedNotification>(predicate: predicate)
        let existingNotifications = (try? context.fetch(descriptor)) ?? []
        let existingMap = Dictionary(uniqueKeysWithValues: existingNotifications.map { ($0.id, $0) })
        
        for notification in notifications {
            guard let notificationId = notification.id else { continue }
            
            let cached = CachedNotification.from(notification)
            
            if let existing = existingMap[notificationId] {
                updateCachedNotification(existing, from: cached)
            } else {
                context.insert(cached)
            }
        }
        
        saveContext()
        trimNotifications()
    }
    
    /// Vacía las notificaciones guardadas: la caché no distingue entre cuentas.
    func clearNotifications() {
        guard let context = modelContext else { return }
        try? context.delete(model: CachedNotification.self)
        saveContext()
    }

    /// Elimina notificaciones del caché local por ID.
    func deleteNotifications(ids: [String]) {
        guard let context = modelContext, !ids.isEmpty else { return }

        let idSet = Set(ids)
        let descriptor = FetchDescriptor<CachedNotification>()
        guard let cached = try? context.fetch(descriptor) else { return }

        for notification in cached where idSet.contains(notification.id) {
            context.delete(notification)
        }
        saveContext()
    }

    /// Carga notificaciones desde el caché local
    func loadNotifications() -> [Notification] {
        guard let context = modelContext else { return [] }
        
        let descriptor = FetchDescriptor<CachedNotification>(
            sortBy: [SortDescriptor(\.timestamp, order: .reverse)]
        )
        
        do {
            let cached = try context.fetch(descriptor)
            return cached.map { $0.toNotification() }
        } catch {
            AppLog.debug("❌ LocalPersistence: Error al cargar notificaciones: \(error)")
            return []
        }
    }
    
    private func trimNotifications() {
        guard let context = modelContext else { return }
        let maxNotifications = 100
        
        let descriptor = FetchDescriptor<CachedNotification>(
            sortBy: [SortDescriptor(\.timestamp, order: .reverse)]
        )
        
        do {
            let all = try context.fetch(descriptor)
            if all.count > maxNotifications {
                let toDelete = all.suffix(from: maxNotifications)
                for notification in toDelete {
                    context.delete(notification)
                }
                saveContext()
            }
        } catch {
            AppLog.error("LocalPersistence failed to trim notifications: \(error.localizedDescription)")
        }
    }
    
    // MARK: - 🤝 CONNECTIONS: Save & Load
    
    /// Guarda seguidores de un usuario
    func saveFollowers(userId: String, followers: [AppUser]) {
        saveConnectionList(userId: userId, users: followers, type: "follower")
    }
    
    /// Guarda seguidos de un usuario
    func saveFollowing(userId: String, following: [AppUser]) {
        saveConnectionList(userId: userId, users: following, type: "following")
    }

    /// Guarda mutuas de un usuario
    func saveMutuals(userId: String, mutuals: [AppUser]) {
        saveConnectionList(userId: userId, users: mutuals, type: "mutual")
    }
    
    private func saveConnectionList(userId: String, users: [AppUser], type: String) {
        guard let context = modelContext else { return }
        
        // 1. Eliminar conexiones antiguas de este tipo para el usuario
        let predicate = #Predicate<CachedConnection> { $0.userId == userId && $0.type == type }
        try? context.delete(model: CachedConnection.self, where: predicate)
        
        // 2. Guardar nuevas conexiones
        for user in users {
            let conn = CachedConnection(userId: userId, targetId: user.id, type: type)
            context.insert(conn)
            saveUser(user) // Asegurar que el usuario está en caché
        }
        
        saveContext()
    }
    
    /// Carga las conexiones de un usuario desde el caché local
    func loadConnections(userId: String) -> (followers: [AppUser], following: [AppUser], mutuals: [AppUser]) {
        guard let context = modelContext else { return ([], [], []) }
        
        let predicate = #Predicate<CachedConnection> { $0.userId == userId }
        let descriptor = FetchDescriptor<CachedConnection>(predicate: predicate)
        
        do {
            let connections = try context.fetch(descriptor)
            
            var followers: [AppUser] = []
            var following: [AppUser] = []
            var mutuals: [AppUser] = []
            
            for conn in connections {
                if let user = loadUser(userId: conn.targetId) {
                    switch conn.type {
                    case "follower":
                        followers.append(user)
                    case "mutual":
                        mutuals.append(user)
                    default:
                        following.append(user)
                    }
                }
            }
            
            return (followers, following, mutuals)
        } catch {
            AppLog.debug("❌ LocalPersistence: Error al cargar conexiones: \(error)")
            return ([], [], [])
        }
    }
    
    /// Comprueba si el usuario actual sigue a un usuario específico (Offline)
    func isFollowing(targetUserId: String) -> Bool {
        guard let context = modelContext, let currentUserId = Auth.auth().currentUser?.uid else { return false }
        
        let predicate = #Predicate<CachedConnection> {
            $0.userId == currentUserId && $0.targetId == targetUserId && $0.type == "following"
        }
        
        let descriptor = FetchDescriptor<CachedConnection>(predicate: predicate)
        
        do {
            let count = try context.fetchCount(descriptor)
            return count > 0 
        } catch {
            return false
        }
    }

    /// Snapshot positivo de la relación guardada para arranque/offline.
    /// La ausencia no significa "no sigue": puede que la lista aún no se haya cacheado.
    func cachedFollowRelationship(viewerId: String, targetUserId: String) -> (isFollowing: Bool, isMutual: Bool) {
        guard let context = modelContext else { return (false, false) }
        let predicate = #Predicate<CachedConnection> {
            $0.userId == viewerId && $0.targetId == targetUserId
        }
        let descriptor = FetchDescriptor<CachedConnection>(predicate: predicate)
        let connections = (try? context.fetch(descriptor)) ?? []
        return (
            connections.contains { $0.type == "following" },
            connections.contains { $0.type == "mutual" }
        )
    }

    /// Mantiene el snapshot de conexiones existente alineado con una resolución confirmada.
    func updateCachedFollowRelationship(
        viewerId: String,
        targetUserId: String,
        isFollowing: Bool,
        isMutual: Bool
    ) {
        guard let context = modelContext else { return }
        let predicate = #Predicate<CachedConnection> {
            $0.userId == viewerId && $0.targetId == targetUserId
        }
        let descriptor = FetchDescriptor<CachedConnection>(predicate: predicate)
        let existing = (try? context.fetch(descriptor)) ?? []
        existing
            .filter { $0.type == "following" || $0.type == "mutual" }
            .forEach { context.delete($0) }
        if isFollowing {
            context.insert(CachedConnection(userId: viewerId, targetId: targetUserId, type: "following"))
        }
        if isMutual {
            context.insert(CachedConnection(userId: viewerId, targetId: targetUserId, type: "mutual"))
        }
        saveContext()
    }
    
    // MARK: - 🔎 SEARCH HISTORY: Save & Load
    
    /// Guarda una búsqueda reciente
    func saveSearch(query: String, type: String, targetId: String? = nil) {
        guard let context = modelContext else { return }
        
        let search = CachedSearch(query: query, type: type, targetId: targetId)
        let searchId = search.id
        
        // Evitaremos duplicados borrando si ya existía (mismo id)
        let sameSearchPredicate = #Predicate<CachedSearch> { $0.id == searchId }
        try? context.delete(model: CachedSearch.self, where: sameSearchPredicate)
        
        context.insert(search)
        
        trimSearchHistory()
        saveContext()
    }
    
    /// Borra una búsqueda específica por su ID
    func deleteSearch(id: String) {
        guard let context = modelContext else { return }
        let predicate = #Predicate<CachedSearch> { $0.id == id }
        try? context.delete(model: CachedSearch.self, where: predicate)
        saveContext()
    }
    
    /// Carga las búsquedas recientes
    func loadRecentSearches() -> [CachedSearch] {
        guard let context = modelContext else { return [] }
        
        let descriptor = FetchDescriptor<CachedSearch>(
            sortBy: [SortDescriptor(\.timestamp, order: .reverse)]
        )
        
        do {
            return try context.fetch(descriptor)
        } catch {
            AppLog.debug("❌ LocalPersistence: Error al cargar búsquedas: \(error)")
            return []
        }
    }
    
    /// Limpia el historial de búsqueda
    func clearSearchHistory() {
        guard let context = modelContext else { return }
        try? context.delete(model: CachedSearch.self)
        saveContext()
    }
    
    private func trimSearchHistory() {
        guard let context = modelContext else { return }
        let maxSearches = 20
        
        let descriptor = FetchDescriptor<CachedSearch>(
            sortBy: [SortDescriptor(\.timestamp, order: .reverse)]
        )
        
        do {
            let all = try context.fetch(descriptor)
            if all.count > maxSearches {
                let toDelete = all.suffix(from: maxSearches)
                for item in toDelete {
                    context.delete(item)
                }
            }
        } catch {
            AppLog.error("LocalPersistence failed to trim search history: \(error.localizedDescription)")
        }
    }


    
    private func trimConversations() {
        guard let context = modelContext else { return }

        var descriptor = FetchDescriptor<CachedConversation>(
            sortBy: [SortDescriptor(\.timestamp, order: .reverse)]
        )
        descriptor.fetchOffset = maxConversations

        do {
            let overflow = try context.fetch(descriptor)
            for conversation in overflow {
                context.delete(conversation)
            }
            if !overflow.isEmpty {
                saveContext()
            }
        } catch {
            AppLog.error("LocalPersistence failed to trim conversations: \(error.localizedDescription)")
        }
    }
    
    private func trimMessages(for conversationId: String) {
        guard let context = modelContext else { return }
        
        let predicate = #Predicate<CachedMessage> { $0.conversationId == conversationId }
        var descriptor = FetchDescriptor<CachedMessage>(
            predicate: predicate,
            sortBy: [SortDescriptor(\.timestamp, order: .reverse)]
        )
        descriptor.fetchOffset = maxMessagesPerChat

        do {
            let overflow = try context.fetch(descriptor)
            let evictedMessageIds = overflow.map(\.id)
            for message in overflow {
                context.delete(message)
            }
            if !overflow.isEmpty {
                saveContext()
                Task.detached(priority: .utility) {
                    for messageId in evictedMessageIds {
                        ChatCacheStore.deleteMessageFiles(
                            conversationId: conversationId,
                            messageId: messageId
                        )
                    }
                }
            }
        } catch {
            AppLog.error("LocalPersistence failed to trim messages: \(error.localizedDescription)")
        }
    }

    // MARK: - 🚀 ACTIONS: Queue management

    enum ActionPersistenceError: LocalizedError {
        case storeUnavailable

        var errorDescription: String? {
            switch self {
            case .storeUnavailable:
                return "Local persistence store is unavailable."
            }
        }
    }

    /// Persiste una acción y propaga el error. Las colas críticas de upload deben usar esta API.
    func saveActionOrThrow(_ action: CachedAction) throws {
        guard let context = modelContext else {
            throw ActionPersistenceError.storeUnavailable
        }
        context.insert(action)
        try context.save()
    }
    
    /// Guarda una nueva acción en la cola persistente
    func saveAction(_ action: CachedAction) {
        do {
            try saveActionOrThrow(action)
        } catch {
            AppLog.error("LocalPersistence failed to save queued action: \(error.localizedDescription)")
            return
        }
        // ✅ TRIGGER: Si hay conexión, intentar procesar la cola inmediatamente.
        // Las subidas ya tienen su propio proceso en vivo; sincronizarlas al guardarlas
        // puede detectar un falso duplicado y perder la acción de recuperación.
        let isUploadAction = action.type == CachedAction.ActionType.momentUpload.rawValue ||
            action.type == CachedAction.ActionType.storyUpload.rawValue
        if NetworkMonitor.shared.isConnected && !isUploadAction {
            Task { @MainActor in
                await OfflineSyncService.shared.syncPendingActions()
            }
        }
    }
    
    /// Carga todas las acciones pendientes
    func loadPendingActions() -> [CachedAction] {
        guard let context = modelContext else { return [] }
        
        let pendingStatus = CachedAction.ActionStatus.pending.rawValue
        let executingStatus = CachedAction.ActionStatus.executing.rawValue
        
        // SwiftData Predicates are limited, so we might need to filter in memory if complex
        let descriptor = FetchDescriptor<CachedAction>(
            predicate: #Predicate<CachedAction> { 
                $0.status == pendingStatus || $0.status == executingStatus 
            },
            sortBy: [SortDescriptor(\.createdAt, order: .forward)]
        )
        
        return (try? context.fetch(descriptor)) ?? []
    }
    
    /// Elimina una acción (cuando se completa o se cancela)
    func deleteAction(id: String) {
        guard let context = modelContext else { return }
        let predicate = #Predicate<CachedAction> { $0.id == id }
        try? context.delete(model: CachedAction.self, where: predicate)
        saveContext()
    }
    
    /// ¿Hay una acción encolada esperando reenvío para este id?
    func hasPendingAction(id: String) -> Bool {
        guard let context = modelContext else { return false }
        let predicate = #Predicate<CachedAction> { $0.id == id }
        var descriptor = FetchDescriptor<CachedAction>(predicate: predicate)
        descriptor.fetchLimit = 1
        return ((try? context.fetchCount(descriptor)) ?? 0) > 0
    }

    /// Registra un intento de ejecución para el backoff exponencial
    func markActionAttempt(id: String) {
        guard let context = modelContext else { return }
        let predicate = #Predicate<CachedAction> { $0.id == id }
        var descriptor = FetchDescriptor<CachedAction>(predicate: predicate)
        descriptor.fetchLimit = 1
        guard let action = (try? context.fetch(descriptor))?.first else { return }
        action.retryCount += 1
        action.lastAttemptAt = Date()
        saveContext()
    }

    /// Actualiza el estado de un mensaje cacheado (p. ej. pending → failed al agotar reintentos)
    func updateCachedMessageStatus(conversationId: String, messageId: String, status: MessageStatus) {
        guard let context = modelContext else { return }
        let predicate = #Predicate<CachedMessage> {
            $0.conversationId == conversationId && $0.id == messageId
        }
        var descriptor = FetchDescriptor<CachedMessage>(predicate: predicate)
        descriptor.fetchLimit = 1
        guard let message = (try? context.fetch(descriptor))?.first else { return }
        message.statusString = status.rawValue
        saveContext()
    }

    /// Pasa a .sent un mensaje propio que seguía en pending/sending/failed, sin rebajar
    /// estados ya más avanzados (delivered/read) que haya traído un snapshot.
    func promoteUnconfirmedCachedMessageToSent(conversationId: String, messageId: String) {
        guard let context = modelContext else { return }
        let predicate = #Predicate<CachedMessage> {
            $0.conversationId == conversationId && $0.id == messageId
        }
        var descriptor = FetchDescriptor<CachedMessage>(predicate: predicate)
        descriptor.fetchLimit = 1
        guard let message = (try? context.fetch(descriptor))?.first else { return }
        let unconfirmed: Set<String> = [
            MessageStatus.pending.rawValue,
            MessageStatus.sending.rawValue,
            MessageStatus.failed.rawValue
        ]
        guard unconfirmed.contains(message.statusString) else { return }
        message.statusString = MessageStatus.sent.rawValue
        saveContext()
    }

    /// Actualiza el estado de una acción
    func updateActionStatus(id: String, status: CachedAction.ActionStatus, error: String? = nil) {
        guard let context = modelContext else { return }
        let predicate = #Predicate<CachedAction> { $0.id == id }
        let descriptor = FetchDescriptor<CachedAction>(predicate: predicate)
        
        if let action = (try? context.fetch(descriptor))?.first {
            action.status = status.rawValue
            action.lastError = error
            if status == .failed {
                action.retryCount += 1
            }
            saveContext()
        }
    }

    func updateActionPayload(id: String, payloadData: Data) {
        guard let context = modelContext else { return }
        let predicate = #Predicate<CachedAction> { $0.id == id }
        if let action = (try? context.fetch(FetchDescriptor<CachedAction>(predicate: predicate)))?.first {
            action.payloadData = payloadData
            saveContext()
        }
    }
    
    // MARK: - 🧹 AUTOMATIC CLEANUP
    
    // MARK: - 🧹 Cleanup
    
    /// Limpia datos antiguos del caché
    func cleanupOldData() {
        guard let context = modelContext else { return }
        
        let cutoffDate = Calendar.current.date(byAdding: .day, value: -maxDataAgeDays, to: Date()) ?? Date()
        
        // Limpiar historias expiradas
        cleanupOldStories()
        
        // Limpiar chats y mensajes antiguos
        cleanupOldChats()
        
        // Limpiar moments antiguos
        let momentPredicate = #Predicate<CachedMoment> { $0.lastSyncedAt < cutoffDate }
        let momentDescriptor = FetchDescriptor<CachedMoment>(predicate: momentPredicate)
        
        do {
            let oldMoments = try context.fetch(momentDescriptor)
            for moment in oldMoments {
                context.delete(moment)
            }
            
            if !oldMoments.isEmpty {
                AppLog.debug("🧹 LocalPersistence: Limpiados \(oldMoments.count) moments antiguos")
            }
        } catch {
            AppLog.debug("❌ LocalPersistence: Error en cleanup: \(error)")
        }
        
        // Limpiar usuarios antiguos (excepto currentUser)
        let section = "currentUser"
        let userPredicate = #Predicate<CachedUser> {
            $0.lastSyncedAt < cutoffDate && $0.cacheSection != section
        }
        let userDescriptor = FetchDescriptor<CachedUser>(predicate: userPredicate)
        
        do {
            let oldUsers = try context.fetch(userDescriptor)
            for user in oldUsers {
                context.delete(user)
            }
        } catch {
            AppLog.debug("❌ LocalPersistence: Error en cleanup usuarios: \(error)")
        }

        // Aplicar tope por conteo: conservar solo los usuarios más recientes.
        trimCachedUsersToLimit(context: context)
        
        saveContext()
    }

    /// Variante usada durante el arranque: los recorridos de mensajes se hacen
    /// en el actor SwiftData aislado y la UI solo conserva las operaciones
    /// pequeñas que pertenecen a su `mainContext`.
    func cleanupOldDataInBackground() async {
        guard let context = modelContext else { return }

        let cutoffDate = Calendar.current.date(byAdding: .day, value: -maxDataAgeDays, to: Date()) ?? Date()
        let staleThresholdDate = Calendar.current.date(
            byAdding: .day,
            value: -EnhancedChatViewModel.staleChatThresholdDays,
            to: Date()
        ) ?? Date()

        cleanupOldStories()

        if let messagePersistenceStore {
            do {
                try await messagePersistenceStore.cleanupOldMessages(
                    cutoffDate: cutoffDate,
                    staleThresholdDate: staleThresholdDate,
                    recentWindow: EnhancedChatViewModel.recentChatWindowSize,
                    staleWindow: EnhancedChatViewModel.staleChatWindowSize
                )
            } catch {
                AppLog.error("LocalPersistence background message cleanup failed: \(error.localizedDescription)")
            }
        } else {
            cleanupOldChats()
        }

        let chatPredicate = #Predicate<CachedConversation> {
            $0.timestamp < cutoffDate && !$0.isPinned
        }
        do {
            try context.delete(model: CachedConversation.self, where: chatPredicate)
            try context.delete(
                model: CachedMoment.self,
                where: #Predicate<CachedMoment> { $0.lastSyncedAt < cutoffDate }
            )
            let currentUserSection = "currentUser"
            try context.delete(
                model: CachedUser.self,
                where: #Predicate<CachedUser> {
                    $0.lastSyncedAt < cutoffDate && $0.cacheSection != currentUserSection
                }
            )
        } catch {
            AppLog.error("LocalPersistence background cleanup failed: \(error.localizedDescription)")
        }

        trimCachedUsersToLimit(context: context)
        saveContext()
    }

    /// Mantiene como máximo `maxCachedUsers` usuarios cacheados (excluyendo currentUser),
    /// expulsando los menos recientemente sincronizados.
    private func trimCachedUsersToLimit(context: ModelContext) {
        let currentUserSection = "currentUser"
        var descriptor = FetchDescriptor<CachedUser>(
            predicate: #Predicate<CachedUser> { $0.cacheSection != currentUserSection },
            sortBy: [SortDescriptor(\.lastSyncedAt, order: .reverse)]
        )
        descriptor.fetchLimit = nil
        do {
            let users = try context.fetch(descriptor)
            guard users.count > maxCachedUsers else { return }
            for user in users[maxCachedUsers...] {
                context.delete(user)
            }
        } catch {
            AppLog.debug("❌ LocalPersistence: Error aplicando tope de usuarios: \(error)")
        }
    }
    
    func cleanupOldChats() {
        guard let context = modelContext else { return }

        let cutoffDate = Calendar.current.date(byAdding: .day, value: -maxDataAgeDays, to: Date()) ?? Date()
        let staleThresholdDate = Calendar.current.date(byAdding: .day, value: -EnhancedChatViewModel.staleChatThresholdDays, to: Date()) ?? Date()

        let conversationIds = Set((try? context.fetch(FetchDescriptor<CachedMessage>()))?.map(\.conversationId) ?? [])

        for conversationId in conversationIds {
            var latestDescriptor = FetchDescriptor<CachedMessage>(
                predicate: #Predicate { $0.conversationId == conversationId },
                sortBy: [SortDescriptor(\.timestamp, order: .reverse)]
            )
            latestDescriptor.fetchLimit = 1
            let latestTimestamp = (try? context.fetch(latestDescriptor))?.first?.timestamp
            let isStale = latestTimestamp.map { $0 < staleThresholdDate } ?? true
            let keepCount = isStale ? EnhancedChatViewModel.staleChatWindowSize : EnhancedChatViewModel.recentChatWindowSize

            var recentDescriptor = FetchDescriptor<CachedMessage>(
                predicate: #Predicate { $0.conversationId == conversationId },
                sortBy: [SortDescriptor(\.timestamp, order: .reverse)]
            )
            recentDescriptor.fetchLimit = keepCount
            let protectedIds = Set((try? context.fetch(recentDescriptor))?.map(\.id) ?? [])

            let stalePredicate = #Predicate<CachedMessage> {
                $0.conversationId == conversationId && $0.timestamp < cutoffDate
            }
            guard let staleCandidates = try? context.fetch(FetchDescriptor<CachedMessage>(predicate: stalePredicate)) else { continue }
            for message in staleCandidates where !protectedIds.contains(message.id) {
                ChatCacheStore.deleteMessageFiles(
                    conversationId: message.conversationId,
                    messageId: message.id
                )
                context.delete(message)
            }
        }

        // 2. Limpiar conversaciones que no han tenido actividad en X días
        let chatPredicate = #Predicate<CachedConversation> { $0.timestamp < cutoffDate && !$0.isPinned }
        do {
            try context.delete(model: CachedConversation.self, where: chatPredicate)
        } catch {
            AppLog.debug("❌ LocalPersistence: Error limpiando chats antiguos: \(error)")
        }

        saveContext()
        ChatCacheStore.enforceRetention()
    }
    
    /// Limpia todo el caché local
    func clearAll() {
        guard let context = modelContext else { return }
        
        do {
            try context.delete(model: CachedMoment.self)
            try context.delete(model: CachedUser.self)
            saveContext()
            AppLog.debug("🧹 LocalPersistence: Todo el caché local borrado")
        } catch {
            AppLog.debug("❌ LocalPersistence: Error al borrar caché: \(error)")
        }
    }
    
    // MARK: - 📊 Stats
    
    /// Info de debug sobre el tamaño del caché
    func getCacheStats() -> String {
        guard let context = modelContext else { return "No context" }
        
        let momentCount = (try? context.fetchCount(FetchDescriptor<CachedMoment>())) ?? 0
        let userCount = (try? context.fetchCount(FetchDescriptor<CachedUser>())) ?? 0
        
        return "📊 Cache: \(momentCount) moments, \(userCount) usuarios"
    }
    
    // MARK: - Private Helpers
    
    private func saveContext() {
        do {
            try modelContext?.save()
        } catch {
            AppLog.debug("❌ LocalPersistence: Error al guardar: \(error)")
        }
    }
    
    private func trimFeedMoments() {
        guard let context = modelContext else { return }
        
        let section = "feed"
        let predicate = #Predicate<CachedMoment> { $0.feedSection == section }
        let descriptor = FetchDescriptor<CachedMoment>(
            predicate: predicate,
            sortBy: [SortDescriptor(\.timestamp, order: .reverse)]
        )
        
        do {
            let all = try context.fetch(descriptor)
            if all.count > maxFeedMoments {
                let toDelete = all.suffix(from: maxFeedMoments)
                for moment in toDelete {
                    context.delete(moment)
                }
                saveContext()
            }
        } catch {
            AppLog.error("LocalPersistence failed to trim feed moments: \(error.localizedDescription)")
        }
    }
    
    private func trimExploreMoments() {
        guard let context = modelContext else { return }
        
        let section = "explore"
        let predicate = #Predicate<CachedMoment> { $0.feedSection == section }
        let descriptor = FetchDescriptor<CachedMoment>(
            predicate: predicate,
            sortBy: [SortDescriptor(\.timestamp, order: .reverse)]
        )
        
        do {
            let all = try context.fetch(descriptor)
            if all.count > maxExploreMoments {
                let toDelete = all.suffix(from: maxExploreMoments)
                for moment in toDelete {
                    context.delete(moment)
                }
                saveContext()
            }
        } catch {
            AppLog.error("LocalPersistence failed to trim explore moments: \(error.localizedDescription)")
        }
    }
    
    private func updateCachedMoment(_ existing: CachedMoment, from new: CachedMoment) {
        existing.username = new.username
        existing.content = new.content
        existing.imagePath = new.imagePath
        existing.videoUrl = new.videoUrl
        existing.commentCount = new.commentCount
        existing.profileImagePath = new.profileImagePath
        existing.location = new.location
        existing.audience = new.audience
        existing.aspectRatio = new.aspectRatio
        existing.thumbnailUrl = new.thumbnailUrl
        existing.videoDuration = new.videoDuration
        existing.videoFileSize = new.videoFileSize
        existing.videoResolution = new.videoResolution
        existing.disableComments = new.disableComments
        existing.hideLikeCounts = new.hideLikeCounts
        existing.allowSharing = new.allowSharing
        existing.aiGenerated = new.aiGenerated
        existing.aiLabelSource = new.aiLabelSource
        existing.scheduledDate = new.scheduledDate
        existing.isPinned = new.isPinned
        existing.pinnedAt = new.pinnedAt
        existing.gridPreviewScale = new.gridPreviewScale
        existing.gridPreviewOffsetX = new.gridPreviewOffsetX
        existing.gridPreviewOffsetY = new.gridPreviewOffsetY
        existing.gridPreviewFitMode = new.gridPreviewFitMode
        existing.gridPreviewBackground = new.gridPreviewBackground
        existing.hasHiddenLayers = new.hasHiddenLayers
        existing.hiddenLayerCount = new.hiddenLayerCount
        existing.textMomentData = new.textMomentData
        existing.reactionsData = new.reactionsData
        existing.mediaItemsData = new.mediaItemsData
        existing.taggedUsersData = new.taggedUsersData
        existing.mentionedUsersData = new.mentionedUsersData
        existing.lastSyncedAt = Date()
    }
    
    private func updateCachedUser(_ existing: CachedUser, from new: CachedUser) {
        existing.username = new.username
        existing.email = new.email
        existing.bio = new.bio
        existing.profileImagePath = new.profileImagePath
        existing.websiteUrl = new.websiteUrl
        existing.profileNote = new.profileNote
        existing.isPlusSubscriber = new.isPlusSubscriber
        existing.isVerified = new.isVerified
        existing.isPrivate = new.isPrivate
        existing.isActive = new.isActive
        existing.showBadge = new.showBadge
        existing.showPlusBadge = new.showPlusBadge
        existing.primaryBadgeId = new.primaryBadgeId
        existing.selectedProfileTheme = new.selectedProfileTheme
        existing.interestsData = new.interestsData
        existing.blockedUsersData = new.blockedUsersData
        existing.bestFriendsData = new.bestFriendsData
        existing.ownedBadgesData = new.ownedBadgesData
        existing.lastSyncedAt = Date()
    }
    
    private func updateCachedConversation(_ existing: CachedConversation, from new: CachedConversation) {
        existing.participants = new.participants
        existing.readStatusData = new.readStatusData
        existing.otherParticipantId = new.otherParticipantId
        existing.otherParticipantUsername = new.otherParticipantUsername
        existing.otherParticipantProfileImagePath = new.otherParticipantProfileImagePath
        existing.isPinned = new.isPinned
        existing.isMuted = new.isMuted
        existing.isArchived = new.isArchived
        existing.readReceiptPreferencesData = new.readReceiptPreferencesData
        existing.forwardingPreferencesData = new.forwardingPreferencesData
        existing.lastDeletedAtData = new.lastDeletedAtData
        existing.lastReadAtData = new.lastReadAtData
        existing.vanishModeActive = new.vanishModeActive
        existing.lastMessageSenderId = new.lastMessageSenderId ?? existing.lastMessageSenderId
        existing.lastMessageSeenAtData = new.lastMessageSeenAtData
        existing.lastMessageReactionData = new.lastMessageReactionData
        existing.lastSyncedAt = Date()

        if new.timestamp > existing.timestamp {
            existing.timestamp = new.timestamp
            existing.lastMessage = new.lastMessage
        } else if new.timestamp == existing.timestamp {
            existing.lastMessage = new.lastMessage
        }
    }
    
    private func shouldPreserveLocalMediaURL(existing: String?, incoming: String?, isDeleted: Bool) -> Bool {
        guard !isDeleted else { return false }
        guard let existing, !existing.isEmpty else { return false }
        guard let url = URL(string: existing), url.isFileURL else { return false }
        return FileManager.default.fileExists(atPath: url.path)
    }

    private func updateCachedMessage(_ existing: CachedMessage, from new: CachedMessage) {
        existing.typeString = new.typeString
        existing.isDeleted = new.isDeleted
        existing.deletedAt = new.deletedAt

        if new.isDeleted {
            existing.content = nil
            existing.mediaUrl = nil
            existing.thumbnailUrl = nil
            existing.mediaObjectPath = nil
            existing.thumbnailObjectPath = nil
            existing.mediaEncryptionData = nil
            existing.thumbnailEncryptionData = nil
            existing.audioWaveformData = nil
        } else {
            existing.content = new.content
            if shouldPreserveLocalMediaURL(existing: existing.mediaUrl, incoming: new.mediaUrl, isDeleted: new.isDeleted) {
                // Firestore no incluye rutas descifradas locales.
            } else {
                existing.mediaUrl = new.mediaUrl
            }
            if shouldPreserveLocalMediaURL(existing: existing.thumbnailUrl, incoming: new.thumbnailUrl, isDeleted: new.isDeleted) {
                // Firestore no incluye rutas descifradas locales.
            } else {
                existing.thumbnailUrl = new.thumbnailUrl
            }
            existing.mediaObjectPath = new.mediaObjectPath
            existing.thumbnailObjectPath = new.thumbnailObjectPath
            existing.mediaEncryptionData = new.mediaEncryptionData
            existing.thumbnailEncryptionData = new.thumbnailEncryptionData
            existing.audioWaveformData = new.audioWaveformData
        }

        existing.mediaBatchId = new.mediaBatchId
        existing.duration = new.duration
        existing.fileName = new.fileName
        existing.fileSize = new.fileSize
        existing.mediaWidth = new.mediaWidth
        existing.mediaHeight = new.mediaHeight
        existing.latitude = new.latitude
        existing.longitude = new.longitude
        existing.locationName = new.locationName
        existing.locationAddress = new.locationAddress
        existing.isLiveLocation = new.isLiveLocation
        existing.liveLocationExpiresAt = new.liveLocationExpiresAt
        existing.liveLocationDuration = new.liveLocationDuration
        existing.liveLocationStoppedAt = new.liveLocationStoppedAt
        existing.liveLocationSessionId = new.liveLocationSessionId
        existing.locationUpdatedAt = new.locationUpdatedAt
        existing.statusString = new.statusString
        // Una vez leído, permanece leído: re-cachear un mensaje (re-sync del listener) no debe
        // des-marcarlo. Sin esto, los mensajes ya leídos reaparecían como no leídos al reentrar.
        existing.isRead = existing.isRead || new.isRead
        existing.editedAt = new.editedAt
        existing.reactionsData = new.reactionsData
        existing.replyTo = new.replyTo
        existing.expirationDate = new.expirationDate
        existing.isViewed = new.isViewed
        existing.storyReplyDataEncoded = new.storyReplyDataEncoded
        existing.sharedMomentDataEncoded = new.sharedMomentDataEncoded
        existing.sharedStoryDataEncoded = new.sharedStoryDataEncoded
        existing.sharedProfileDataEncoded = new.sharedProfileDataEncoded
        existing.viewedBy = new.viewedBy
        existing.readBy = new.readBy
        existing.readAtByData = new.readAtByData
        existing.isVanishModeMessage = new.isVanishModeMessage
        existing.vanishedFor = Array(Set(existing.vanishedFor + new.vanishedFor))
        existing.vanishExpiresAt = new.vanishExpiresAt ?? existing.vanishExpiresAt
        existing.lastSyncedAt = Date()
    }
    
    private func updateCachedNotification(_ existing: CachedNotification, from new: CachedNotification) {
        existing.type = new.type
        existing.senderId = new.senderId
        existing.senderUsername = new.senderUsername
        existing.timestamp = new.timestamp
        existing.isPending = new.isPending
        existing.title = new.title
        existing.message = new.message
        existing.downloadURL = new.downloadURL
        existing.momentId = new.momentId
        existing.visitCount = new.visitCount
        existing.storyId = new.storyId
        existing.storyAuthorId = new.storyAuthorId
        existing.storyPreviewUrl = new.storyPreviewUrl
        existing.reaction = new.reaction
        existing.reactionCount = new.reactionCount
        existing.commentId = new.commentId
        existing.echoId = new.echoId
        existing.moderationScope = new.moderationScope
        existing.totalParts = new.totalParts
        existing.chainRole = new.chainRole
        existing.lastSyncedAt = Date()
    }
    
    // MARK: - ❤️ MOMENT REACTIONS (Optimistic)
    
    func toggleMomentReactionLocally(momentId: String, reaction: String, userId: String) {
        guard let context = modelContext else { return }
        
        // 1. Buscar el momento en TODAS las secciones para consistencia global
        let predicate = #Predicate<CachedMoment> { $0.momentId == momentId }
        let descriptor = FetchDescriptor<CachedMoment>(predicate: predicate)
        
        guard let existingMoments = try? context.fetch(descriptor), !existingMoments.isEmpty else { return }
        
        for moment in existingMoments {
            var reactions: [String: [String]] = [:]
            if let data = moment.reactionsData {
                reactions = (try? JSONDecoder().decode([String: [String]].self, from: data)) ?? [:]
            }
            
            var userIds = reactions[reaction] ?? []
            if let index = userIds.firstIndex(of: userId) {
                userIds.remove(at: index)
            } else {
                userIds.append(userId)
            }
            
            if userIds.isEmpty {
                reactions.removeValue(forKey: reaction)
            } else {
                reactions[reaction] = userIds
            }
            
            moment.reactionsData = try? JSONEncoder().encode(reactions)
            moment.lastSyncedAt = Date()
        }
        
        saveContext()
    }
    
    // MARK: - 💬 MESSAGE REACTIONS (Optimistic)
    
    func toggleMessageReactionLocally(messageId: String, emoji: String, userId: String) {
        guard let context = modelContext else { return }
        
        let predicate = #Predicate<CachedMessage> { $0.id == messageId }
        let descriptor = FetchDescriptor<CachedMessage>(predicate: predicate)
        
        if let message = (try? context.fetch(descriptor))?.first {
            var reactions: [String: [String]] = [:]
            if let data = message.reactionsData {
                reactions = (try? JSONDecoder().decode([String: [String]].self, from: data)) ?? [:]
            }

            let updated = MessageReactionMutation.apply(to: reactions, emoji: emoji, userId: userId)
            message.reactionsData = updated.flatMap { try? JSONEncoder().encode($0) }
            message.lastSyncedAt = Date()
            saveContext()
        }
    }
    
    // MARK: - 📝 COMMENT COUNT (Optimistic)
    
    func updateCommentCountLocally(momentId: String, increment: Int) {
        guard let context = modelContext else { return }
        
        let predicate = #Predicate<CachedMoment> { $0.momentId == momentId }
        let descriptor = FetchDescriptor<CachedMoment>(predicate: predicate)
        
        if let moments = try? context.fetch(descriptor) {
            for moment in moments {
                let current = moment.commentCount ?? 0
                moment.commentCount = max(0, current + increment)
                moment.lastSyncedAt = Date()
            }
            saveContext()
        }
    }
    
    // MARK: - 🤝 FOLLOW ACTIONS (Optimistic)
    
    func toggleFollowLocally(currentUserId: String, targetUserId: String, isFollow: Bool) {
        guard let context = modelContext else { return }
        
        let id = "\(currentUserId)_\(targetUserId)_following"
        let predicate = #Predicate<CachedConnection> { $0.id == id }
        let descriptor = FetchDescriptor<CachedConnection>(predicate: predicate)
        
        let existing = (try? context.fetch(descriptor))?.first
        
        if isFollow {
            if existing == nil {
                let connection = CachedConnection(userId: currentUserId, targetId: targetUserId, type: "following")
                context.insert(connection)
            }
        } else {
            if let existing = existing {
                context.delete(existing)
            }

            let mutualId = "\(currentUserId)_\(targetUserId)_mutual"
            let mutualPredicate = #Predicate<CachedConnection> { $0.id == mutualId }
            let mutualDescriptor = FetchDescriptor<CachedConnection>(predicate: mutualPredicate)
            if let mutual = (try? context.fetch(mutualDescriptor))?.first {
                context.delete(mutual)
            }
        }
        
        saveContext()
    }
    
    // MARK: - 👤 PROFILE UPDATE (Optimistic)
    
    func updateProfile(userId: String, bio: String?, oldBio: String? = nil, website: String?, oldWebsite: String? = nil, interests: [String]?, profileImageLocalPath: String?) async {
        guard let context = modelContext else { return }
        
        var actualOldBio = oldBio
        var actualOldWebsite = oldWebsite
        
        // 1. Optimistic UI
        let userDescriptor = FetchDescriptor<CachedUser>(predicate: #Predicate { $0.userId == userId })
        if let currentUser = (try? context.fetch(userDescriptor))?.first {
            if actualOldBio == nil { actualOldBio = currentUser.bio }
            if actualOldWebsite == nil { actualOldWebsite = currentUser.websiteUrl }
            
            if let bio = bio { currentUser.bio = bio }
            if let website = website { currentUser.websiteUrl = website }
            if let interests = interests {
                currentUser.interestsData = try? JSONEncoder().encode(interests)
            }
            if let imagePath = profileImageLocalPath {
                currentUser.profileImagePath = imagePath
            }
            currentUser.lastSyncedAt = Date()
            saveContext()
        }
        
        // 2. Persistir acción
        let payload = ProfileUpdatePayload(
            userId: userId,
            bio: bio,
            oldBio: actualOldBio,
            websiteUrl: website,
            oldWebsiteUrl: actualOldWebsite,
            interests: interests,
            profileImageLocalPath: profileImageLocalPath,
            isImageUpdate: profileImageLocalPath != nil
        )
        
        if let data = try? JSONEncoder().encode(payload) {
            let action = CachedAction(
                id: UUID().uuidString,
                type: CachedAction.ActionType.updateProfile.rawValue,
                payloadData: data
            )
            saveAction(action)
        }
    }
    
    // MARK: - 🤝 FOLLOW REQUESTS (Optimistic)
    
    func acceptFollowRequest(notificationId: String, senderId: String, recipientId: String) async {
        guard let context = modelContext else { return }
        // 1. Optimistic UI: Marcar notificación como NO pendiente (leída/aceptada)
        let descriptor = FetchDescriptor<CachedNotification>(predicate: #Predicate { $0.id == notificationId })
        if let notification = (try? context.fetch(descriptor))?.first {
            notification.isPending = false
            notification.lastSyncedAt = Date()
            saveContext()
        }
        
        // 2. Persistir acción
        let payload = FollowRequestActionPayload(
            notificationId: notificationId,
            senderId: senderId,
            recipientId: recipientId,
            isAccept: true
        )
        
        if let data = try? JSONEncoder().encode(payload) {
            let action = CachedAction(
                id: UUID().uuidString,
                type: CachedAction.ActionType.acceptFollowRequest.rawValue,
                payloadData: data
            )
            saveAction(action)
        }
    }
    
    func rejectFollowRequest(notificationId: String, senderId: String, recipientId: String) async {
        guard let context = modelContext else { return }
        
        // 1. Optimistic UI: Eliminar la notificación
        let descriptor = FetchDescriptor<CachedNotification>(predicate: #Predicate { $0.id == notificationId })
        if let notification = (try? context.fetch(descriptor))?.first {
            context.delete(notification)
            saveContext()
        }
        
        // 2. Persistir acción
        let payload = FollowRequestActionPayload(
            notificationId: notificationId,
            senderId: senderId,
            recipientId: recipientId,
            isAccept: false
        )
        
        if let data = try? JSONEncoder().encode(payload) {
            let action = CachedAction(
                id: UUID().uuidString,
                type: CachedAction.ActionType.rejectFollowRequest.rawValue,
                payloadData: data
            )
            saveAction(action)
        }
    }
    
    // MARK: - 🚩 REPORT CONTENT (Offline)
    
    func reportContent(
        reporterId: String,
        reportedUserId: String,
        reportedContentType: String,
        reportedContentId: String,
        category: String,
        description: String,
        priority: String
    ) async {
        let payload = ReportActionPayload(
            reporterId: reporterId,
            reportedUserId: reportedUserId,
            reportedContentType: reportedContentType,
            reportedContentId: reportedContentId,
            category: category,
            description: description,
            priority: priority
        )
        
        if let data = try? JSONEncoder().encode(payload) {
            let action = CachedAction(
                id: UUID().uuidString,
                type: CachedAction.ActionType.reportContent.rawValue,
                payloadData: data
            )
            saveAction(action)
        }
    }
    
    // MARK: - 📬 NOTIFICATIONS (Offline)
    
    func markNotificationAsRead(notificationId: String, userId: String) async {
        guard let context = modelContext else { return }
        
        // 1. Optimistic UI
        let descriptor = FetchDescriptor<CachedNotification>(predicate: #Predicate { $0.id == notificationId })
        if let notification = (try? context.fetch(descriptor))?.first {
            notification.isPending = false
            notification.lastSyncedAt = Date()
            saveContext()
        }
        
        // 2. Persistir Acción
        let payload = MarkAsReadPayload(notificationId: notificationId, userId: userId)
        if let data = try? JSONEncoder().encode(payload) {
            let action = CachedAction(
                id: UUID().uuidString,
                type: CachedAction.ActionType.markAsRead.rawValue,
                payloadData: data
            )
            saveAction(action)
        }

    }
    
    /// Borra un momento del caché local de forma global (todas las secciones)
    func deleteMoment(momentId: String) {
        guard let context = modelContext else { return }
        
        // Borramos TODAS las secciones donde este momento pueda estar cacheado
        let predicate = #Predicate<CachedMoment> { $0.momentId == momentId }
        try? context.delete(model: CachedMoment.self, where: predicate)
        saveContext()
    }
    
    // MARK: - 🗑️ DELETE MOMENT (Offline & Online Sync)
    
    func deleteMoment(momentId: String, userId: String, imagePath: String?, videoUrl: String?) async {
        // 1. Optimistic UI: Eliminar del caché local de forma global
        deleteMoment(momentId: momentId)
        
        // 2. Persistir Acción para Sincronización
        let payload = DeleteMomentPayload(
            momentId: momentId,
            userId: userId,
            imagePath: imagePath,
            videoUrl: videoUrl
        )
        
        if let data = try? JSONEncoder().encode(payload) {
            let action = CachedAction(
                id: UUID().uuidString,
                type: CachedAction.ActionType.deleteMoment.rawValue,
                payloadData: data
            )
            
            saveAction(action)
        }
    }
}

// MARK: - 👁️ Story Seen State (Local)

/// Cache local de último timestamp de story vista por autor y viewer.
/// Reduce lecturas de `viewers` en historias antiguas ya vistas.
final class StorySeenStateService {
    static let shared = StorySeenStateService()

    private let queue = DispatchQueue(label: "story.seen.state.sync")
    private let defaults = UserDefaults.standard
    private let storageKey = "story_last_seen_by_author_v1"
    private let maxAge: TimeInterval = 60 * 60 * 6 // 6 horas
    private let remoteCacheTTL: TimeInterval = 60

    private var loaded = false
    private var lastSeenMap: [String: TimeInterval] = [:]
    private var remoteCache: [String: (date: Date?, expiresAt: Date)] = [:]
    private var inFlightRemoteFetches: [String: [(Date?) -> Void]] = [:]

    private init() {}

    private func compositeKey(viewerId: String, authorId: String) -> String {
        "\(viewerId)|\(authorId)"
    }

    private func ensureLoaded() {
        guard !loaded else { return }
        if let stored = defaults.dictionary(forKey: storageKey) as? [String: TimeInterval] {
            lastSeenMap = stored
        } else if let storedAny = defaults.dictionary(forKey: storageKey) {
            var normalized: [String: TimeInterval] = [:]
            for (key, value) in storedAny {
                if let number = value as? NSNumber {
                    normalized[key] = number.doubleValue
                }
            }
            lastSeenMap = normalized
        }
        loaded = true
    }

    private func localLastSeenDateLocked(viewerId: String, authorId: String) -> Date? {
        ensureLoaded()
        let key = compositeKey(viewerId: viewerId, authorId: authorId)
        guard let timestamp = lastSeenMap[key] else { return nil }
        if Date().timeIntervalSince1970 - timestamp > maxAge {
            lastSeenMap.removeValue(forKey: key)
            defaults.set(lastSeenMap, forKey: storageKey)
            return nil
        }
        return Date(timeIntervalSince1970: timestamp)
    }

    private func maxDate(_ lhs: Date?, _ rhs: Date?) -> Date? {
        switch (lhs, rhs) {
        case let (l?, r?):
            return max(l, r)
        case let (l?, nil):
            return l
        case let (nil, r?):
            return r
        default:
            return nil
        }
    }

    func lastSeenDate(viewerId: String, authorId: String) -> Date? {
        queue.sync {
            localLastSeenDateLocked(viewerId: viewerId, authorId: authorId)
        }
    }

    func fetchEffectiveLastSeen(viewerId: String, authorId: String, completion: @escaping (Date?) -> Void) {
        let key = compositeKey(viewerId: viewerId, authorId: authorId)

        queue.async {
            self.ensureLoaded()
            let localDate = self.localLastSeenDateLocked(viewerId: viewerId, authorId: authorId)

            if let cached = self.remoteCache[key], cached.expiresAt > Date() {
                let effective = self.maxDate(localDate, cached.date)
                DispatchQueue.main.async {
                    completion(effective)
                }
                return
            }

            if self.inFlightRemoteFetches[key] != nil {
                self.inFlightRemoteFetches[key]?.append(completion)
                return
            }

            self.inFlightRemoteFetches[key] = [completion]

            Firestore.firestore()
                .collection("users").document(viewerId)
                .collection("storySeen").document(authorId)
                .getDocument { snapshot, _ in
                    let remoteDate = (snapshot?.data()?["lastSeenAt"] as? Timestamp)?.dateValue()

                    self.queue.async {
                        if let remoteDate = remoteDate {
                            let currentValue = self.lastSeenMap[key] ?? 0
                            let remoteValue = remoteDate.timeIntervalSince1970
                            if remoteValue > currentValue {
                                self.lastSeenMap[key] = remoteValue
                                self.defaults.set(self.lastSeenMap, forKey: self.storageKey)
                            }
                        }

                        self.remoteCache[key] = (
                            date: remoteDate,
                            expiresAt: Date().addingTimeInterval(self.remoteCacheTTL)
                        )

                        let localAfterMerge = self.localLastSeenDateLocked(viewerId: viewerId, authorId: authorId)
                        let effective = self.maxDate(localAfterMerge, remoteDate)
                        let callbacks = self.inFlightRemoteFetches.removeValue(forKey: key) ?? []

                        DispatchQueue.main.async {
                            callbacks.forEach { $0(effective) }
                        }
                    }
                }
        }
    }

    func markSeen(viewerId: String, authorId: String, timestamp: Date, syncRemote: Bool = false) {
        let key = compositeKey(viewerId: viewerId, authorId: authorId)
        var shouldSyncRemote = false
        var timestampToSync = timestamp

        queue.sync {
            ensureLoaded()
            let newValue = timestamp.timeIntervalSince1970
            let currentValue = lastSeenMap[key] ?? 0
            let effectiveValue = max(newValue, currentValue)

            if effectiveValue > currentValue {
                lastSeenMap[key] = effectiveValue
                defaults.set(lastSeenMap, forKey: storageKey)
            }

            timestampToSync = Date(timeIntervalSince1970: effectiveValue)
            remoteCache[key] = (date: timestampToSync, expiresAt: Date().addingTimeInterval(remoteCacheTTL))
            shouldSyncRemote = syncRemote
        }

        guard shouldSyncRemote else { return }

        Firestore.firestore()
            .collection("users").document(viewerId)
            .collection("storySeen").document(authorId)
            .setData([
                "lastSeenAt": Timestamp(date: timestampToSync)
            ], merge: true) { error in
                #if DEBUG
                if let error = error {
                    AppLog.debug("⚠️ storySeen sync failed viewer:\(viewerId) author:\(authorId) -> \(error.localizedDescription)")
                }
                #endif
            }
    }

    func invalidate(viewerId: String, authorId: String) {
        queue.sync {
            ensureLoaded()
            let key = compositeKey(viewerId: viewerId, authorId: authorId)
            lastSeenMap.removeValue(forKey: key)
            remoteCache.removeValue(forKey: key)
            defaults.set(lastSeenMap, forKey: storageKey)
        }
    }

    func supportsShortcut(forAudience audience: String?) -> Bool {
        guard let normalized = audience?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !normalized.isEmpty else {
            return true // legacy sin audience -> everyone
        }

        switch normalized {
        case "everyone", "mutuals":
            return true
        default:
            return false
        }
    }
}
