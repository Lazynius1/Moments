import Foundation
import FirebaseFirestore
import FirebaseAuth

// Consultas de lista sobre momentos e historias de OTRO usuario.
//
// Las reglas no pueden comprobar la audiencia de cada documento en una consulta sin
// filtros (la evalúan con su valor por defecto), así que las listas de contenido ajeno
// piden solo lo que el usuario puede ver: `audience in [...]` con las audiencias
// permitidas y, aparte, `audience == customList` + `customListId in [...]` con las listas
// del autor en las que está. Las historias ajenas, además, solo activas
// (`expirationDate > ahora`). Así las reglas de la fase 2 pueden verificar cada consulta.
// Lo publicado para personas sueltas ('custom') no se lista: llega por el backend o por
// lectura suelta. Las consultas sobre el contenido propio no cambian.

/// Audiencias que el usuario con sesión puede ver de un autor.
struct ContentAudienceScope: Sendable, Equatable {
    let ownerId: String
    let viewerId: String
    /// Audiencias generales permitidas; siempre incluye "everyone".
    let audiences: [String]
    /// Listas personalizadas del autor de las que el usuario es miembro (máx. 30).
    let customListIds: [String]

    var isOwner: Bool { !viewerId.isEmpty && ownerId == viewerId }

    static func owner(_ uid: String) -> ContentAudienceScope {
        ContentAudienceScope(ownerId: uid, viewerId: uid, audiences: [], customListIds: [])
    }

    /// Solo lo público: se usa al reintentar si una audiencia ya no es válida.
    var publicOnly: ContentAudienceScope {
        ContentAudienceScope(ownerId: ownerId, viewerId: viewerId, audiences: ["everyone"], customListIds: customListIds)
    }
}

final class ContentAudienceScopeService: @unchecked Sendable {
    static let shared = ContentAudienceScopeService()

    private let db = Firestore.firestore()
    private let lock = NSLock()
    private var cache: [String: (scope: ContentAudienceScope, expiresAt: Date)] = [:]
    private var inFlight: [String: [(ContentAudienceScope) -> Void]] = [:]
    private let ttl: TimeInterval = 120

    private init() {}

    /// Olvida lo calculado para un autor (o para todos).
    func invalidate(ownerId: String? = nil) {
        lock.lock()
        if let ownerId {
            cache = cache.filter { !$0.key.hasSuffix("|\(ownerId)") }
        } else {
            cache.removeAll()
        }
        lock.unlock()
    }

    func scope(ownerId: String) async -> ContentAudienceScope {
        await withCheckedContinuation { continuation in
            scope(ownerId: ownerId) { continuation.resume(returning: $0) }
        }
    }

    func scope(ownerId: String, completion: @escaping (ContentAudienceScope) -> Void) {
        let viewerId = Auth.auth().currentUser?.uid ?? ""
        guard !viewerId.isEmpty, !ownerId.isEmpty else {
            completion(ContentAudienceScope(ownerId: ownerId, viewerId: viewerId, audiences: ["everyone"], customListIds: []))
            return
        }
        if viewerId == ownerId {
            completion(.owner(viewerId))
            return
        }

        let key = "\(viewerId)|\(ownerId)"
        lock.lock()
        if let cached = cache[key], cached.expiresAt > Date() {
            lock.unlock()
            completion(cached.scope)
            return
        }
        if inFlight[key] != nil {
            inFlight[key]?.append(completion)
            lock.unlock()
            return
        }
        inFlight[key] = [completion]
        lock.unlock()

        resolve(viewerId: viewerId, ownerId: ownerId) { [weak self] scope in
            guard let self else { return }
            self.lock.lock()
            self.cache[key] = (scope, Date().addingTimeInterval(self.ttl))
            let waiters = self.inFlight.removeValue(forKey: key) ?? []
            self.lock.unlock()
            waiters.forEach { $0(scope) }
        }
    }

    /// Ámbitos de varios autores a la vez (cada uno usa la caché).
    func scopes(ownerIds: [String], completion: @escaping ([String: ContentAudienceScope]) -> Void) {
        let unique = Array(Set(ownerIds.filter { !$0.isEmpty }))
        guard !unique.isEmpty else {
            completion([:])
            return
        }
        let group = DispatchGroup()
        let sync = DispatchQueue(label: "content.audience.scopes")
        var result: [String: ContentAudienceScope] = [:]
        for ownerId in unique {
            group.enter()
            scope(ownerId: ownerId) { scope in
                sync.sync { result[ownerId] = scope }
                group.leave()
            }
        }
        group.notify(queue: .global(qos: .userInitiated)) {
            completion(sync.sync { result })
        }
    }

    private func resolve(viewerId: String, ownerId: String, completion: @escaping (ContentAudienceScope) -> Void) {
        let group = DispatchGroup()
        let sync = DispatchQueue(label: "content.audience.scope")
        var isMutual = false
        var isBestFriend = false
        var listIds: [String] = []

        group.enter()
        FirestoreService.shared.isMutualConnection(userId: viewerId, otherUserId: ownerId) { result in
            sync.sync { isMutual = result }
            group.leave()
        }

        group.enter()
        PrivacyService.shared.checkIfBestFriend(userId: ownerId, friendId: viewerId) { result in
            sync.sync { isBestFriend = result }
            group.leave()
        }

        // Las reglas dejan a un miembro listar las listas en las que está.
        group.enter()
        db.collection("users").document(ownerId).collection("customAudienceLists")
            .whereField("members", arrayContains: viewerId)
            .limit(to: 30)
            .getDocuments { snapshot, _ in
                let ids = snapshot?.documents.map(\.documentID) ?? []
                sync.sync { listIds = ids }
                group.leave()
            }

        group.notify(queue: .global(qos: .userInitiated)) {
            let (mutual, bestFriend, lists) = sync.sync { (isMutual, isBestFriend, listIds) }
            var audiences = ["everyone"]
            if mutual { audiences.append("mutuals") }
            if bestFriend { audiences.append("bestFriends") }
            completion(ContentAudienceScope(
                ownerId: ownerId,
                viewerId: viewerId,
                audiences: audiences,
                customListIds: Array(lists.sorted().prefix(30))
            ))
        }
    }
}

enum VisibleContentQueries {
    enum Kind: String {
        case moments
        case stories
    }

    /// Consultas a lanzar para listar `users/{owner}/{kind}` como el usuario con sesión.
    /// `build` aplica a cada una los filtros, orden, cursor y límite de la llamada.
    /// Para el dueño devuelve la consulta de siempre, sin filtro de audiencia.
    /// Historias: siempre solo las activas (`expirationDate > now`), también para el dueño;
    /// `build` no debe añadir otro filtro de caducidad.
    static func queries(
        kind: Kind,
        scope: ContentAudienceScope,
        now: Date = Date(),
        build: (Query) -> Query
    ) -> [Query] {
        let base = Firestore.firestore().collection("users").document(scope.ownerId).collection(kind.rawValue)
        guard !scope.isOwner else {
            if kind == .stories {
                return [build(base.whereField("expirationDate", isGreaterThan: Timestamp(date: now)))]
            }
            return [build(base)]
        }

        var result: [Query] = []
        var general: Query = base.whereField("audience", in: scope.audiences.isEmpty ? ["everyone"] : scope.audiences)
        if kind == .stories {
            general = general.whereField("expirationDate", isGreaterThan: Timestamp(date: now))
        }
        result.append(build(general))

        if !scope.customListIds.isEmpty {
            var lists: Query = base
                .whereField("audience", isEqualTo: "customList")
                .whereField("customListId", in: scope.customListIds)
            if kind == .stories {
                lists = lists.whereField("expirationDate", isGreaterThan: Timestamp(date: now))
            }
            result.append(build(lists))
        }
        return result
    }

    /// Lista `users/{owner}/{kind}` con las consultas filtradas y fusiona el resultado
    /// (sin duplicados). Si la consulta general falla por permisos (p. ej. ya no es mejor
    /// amigo o mutuo), se repite solo con "everyone". `sort` + `limit` recortan la fusión.
    /// Para el dueño es exactamente la consulta de `build`.
    static func getDocuments(
        kind: Kind,
        ownerId: String,
        source: FirestoreSource = .default,
        sort: ((QueryDocumentSnapshot, QueryDocumentSnapshot) -> Bool)? = nil,
        limit: Int? = nil,
        build: @escaping (Query) -> Query = { $0 },
        completion: @escaping ([QueryDocumentSnapshot], Error?) -> Void
    ) {
        ContentAudienceScopeService.shared.scope(ownerId: ownerId) { scope in
            run(kind: kind, scope: scope, source: source, sort: sort, limit: limit, build: build, allowRetry: true, completion: completion)
        }
    }

    static func getDocuments(
        kind: Kind,
        ownerId: String,
        source: FirestoreSource = .default,
        sort: ((QueryDocumentSnapshot, QueryDocumentSnapshot) -> Bool)? = nil,
        limit: Int? = nil,
        build: @escaping (Query) -> Query = { $0 }
    ) async throws -> [QueryDocumentSnapshot] {
        try await withCheckedThrowingContinuation { continuation in
            getDocuments(kind: kind, ownerId: ownerId, source: source, sort: sort, limit: limit, build: build) { docs, error in
                if let error, docs.isEmpty {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume(returning: docs)
                }
            }
        }
    }

    /// Orden habitual: más reciente primero por `timestamp`.
    static func newestFirst(_ lhs: QueryDocumentSnapshot, _ rhs: QueryDocumentSnapshot) -> Bool {
        timestamp(lhs) > timestamp(rhs)
    }

    /// Orden de reproducción de historias: más antigua primero.
    static func oldestFirst(_ lhs: QueryDocumentSnapshot, _ rhs: QueryDocumentSnapshot) -> Bool {
        timestamp(lhs) < timestamp(rhs)
    }

    static func timestamp(_ doc: DocumentSnapshot) -> Date {
        (doc.get("timestamp") as? Timestamp)?.dateValue() ?? .distantPast
    }

    static func isPermissionDenied(_ error: Error) -> Bool {
        let nsError = error as NSError
        return nsError.domain == FirestoreErrorDomain && nsError.code == FirestoreErrorCode.permissionDenied.rawValue
    }

    private static func run(
        kind: Kind,
        scope: ContentAudienceScope,
        source: FirestoreSource,
        sort: ((QueryDocumentSnapshot, QueryDocumentSnapshot) -> Bool)?,
        limit: Int?,
        build: @escaping (Query) -> Query,
        allowRetry: Bool,
        completion: @escaping ([QueryDocumentSnapshot], Error?) -> Void
    ) {
        let queries = queries(kind: kind, scope: scope, build: build)
        let group = DispatchGroup()
        let sync = DispatchQueue(label: "visible.content.queries")
        var results: [[QueryDocumentSnapshot]] = Array(repeating: [], count: queries.count)
        var errors: [Error?] = Array(repeating: nil, count: queries.count)

        for (index, query) in queries.enumerated() {
            group.enter()
            query.getDocuments(source: source) { snapshot, error in
                sync.sync {
                    results[index] = snapshot?.documents ?? []
                    errors[index] = error
                }
                group.leave()
            }
        }

        group.notify(queue: .main) {
            let (docsByQuery, errs) = sync.sync { (results, errors) }

            // La general puede fallar si la relación cambió desde que se calculó el ámbito.
            if allowRetry, !scope.isOwner, scope.audiences.count > 1,
               let generalError = errs.first ?? nil, isPermissionDenied(generalError) {
                ContentAudienceScopeService.shared.invalidate(ownerId: scope.ownerId)
                run(kind: kind, scope: scope.publicOnly, source: source, sort: sort, limit: limit, build: build, allowRetry: false, completion: completion)
                return
            }

            var seen = Set<String>()
            var merged: [QueryDocumentSnapshot] = []
            for doc in docsByQuery.flatMap({ $0 }) where seen.insert(doc.reference.path).inserted {
                merged.append(doc)
            }
            if let sort { merged.sort(by: sort) }
            if let limit, merged.count > limit { merged = Array(merged.prefix(limit)) }

            // Solo es error si no ha llegado nada y alguna consulta falló.
            let firstError = errs.compactMap { $0 }.first
            completion(merged, merged.isEmpty ? firstError : nil)
        }
    }
}
