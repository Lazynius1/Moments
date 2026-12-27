import Foundation

/// Paquete que deja la extensión de compartir en el App Group para que la app lo abra
/// en el creador elegido. Vive en `SharedInbox/<id>/` junto a sus archivos.
struct SharedInboxManifest: Codable, Equatable {
    enum Target: String, Codable {
        case moment
        case story
        case message
    }

    struct Item: Codable, Equatable {
        enum Kind: String, Codable {
            case image
            case video
        }

        /// Nombre del archivo dentro de la carpeta del paquete.
        let file: String
        let kind: Kind
        /// Duración en segundos (solo vídeos).
        let duration: Double?
        let pixelWidth: Int?
        let pixelHeight: Int?
    }

    let id: String
    let createdAt: Date
    var target: Target?
    let items: [Item]
}

enum SharedInbox {
    static let appGroupId = "group.com.glowsyapp"
    // `moments://` también lo reclama otra app del sistema: se usa el esquema propio.
    static let urlScheme = "glowsy"
    static let urlHost = "share"
    static let manifestFileName = "manifest.json"

    // Claves en los UserDefaults del App Group: la app recoge el paquete aunque el
    // enlace no llegue a abrirla (lo abre la próxima vez que entres).
    static let pendingIdKey = "sharedInbox.pendingId"
    static let pendingDateKey = "sharedInbox.pendingDate"
    static let lastTargetKey = "sharedInbox.lastTarget"

    /// Un paquete sin abrir caduca a la hora: no tiene sentido abrir el creador días después.
    static let pendingLifetime: TimeInterval = 60 * 60

    static let maxItems = 10
    static let maxMomentVideoDuration: Double = 5 * 60
    /// Más de 60 s se trocea en partes (hasta 5) o se recorta en la app.
    static let maxStoryVideoDuration: Double = 5 * 60

    static var defaults: UserDefaults? { UserDefaults(suiteName: appGroupId) }

    static var rootURL: URL? {
        FileManager.default
            .containerURL(forSecurityApplicationGroupIdentifier: appGroupId)?
            .appendingPathComponent("SharedInbox", isDirectory: true)
    }

    static func folderURL(for id: String) -> URL? {
        rootURL?.appendingPathComponent(id, isDirectory: true)
    }

    static func openURL(id: String, target: SharedInboxManifest.Target) -> URL? {
        var components = URLComponents()
        components.scheme = urlScheme
        components.host = urlHost
        components.queryItems = [
            URLQueryItem(name: "id", value: id),
            URLQueryItem(name: "target", value: target.rawValue),
        ]
        return components.url
    }

    static func readManifest(id: String) -> SharedInboxManifest? {
        guard let url = folderURL(for: id)?.appendingPathComponent(manifestFileName),
              let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(SharedInboxManifest.self, from: data)
    }

    static func writeManifest(_ manifest: SharedInboxManifest) throws {
        guard let folder = folderURL(for: manifest.id) else {
            throw CocoaError(.fileNoSuchFile)
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(manifest)
        try data.write(to: folder.appendingPathComponent(manifestFileName), options: .atomic)
    }

    static func markPending(id: String, target: SharedInboxManifest.Target) {
        defaults?.set(id, forKey: pendingIdKey)
        defaults?.set(Date().timeIntervalSince1970, forKey: pendingDateKey)
        defaults?.set(target.rawValue, forKey: lastTargetKey)
    }

    /// Devuelve el paquete pendiente (si sigue vigente) y lo marca como recogido.
    static func takePendingId() -> String? {
        guard let defaults, let id = defaults.string(forKey: pendingIdKey) else { return nil }
        let date = defaults.double(forKey: pendingDateKey)
        defaults.removeObject(forKey: pendingIdKey)
        defaults.removeObject(forKey: pendingDateKey)
        guard Date().timeIntervalSince1970 - date < pendingLifetime else { return nil }
        return id
    }

    static func clearPending(id: String) {
        guard defaults?.string(forKey: pendingIdKey) == id else { return }
        defaults?.removeObject(forKey: pendingIdKey)
        defaults?.removeObject(forKey: pendingDateKey)
    }

    static var lastTarget: SharedInboxManifest.Target? {
        defaults?.string(forKey: lastTargetKey).flatMap(SharedInboxManifest.Target.init(rawValue:))
    }

    /// Borra los paquetes viejos (y, si se indica, todos menos `keeping`).
    static func purge(olderThan age: TimeInterval = pendingLifetime, keeping: String? = nil) {
        guard let root = rootURL,
              let folders = try? FileManager.default.contentsOfDirectory(
                at: root,
                includingPropertiesForKeys: [.creationDateKey],
                options: [.skipsHiddenFiles]
              ) else { return }
        let now = Date()
        for folder in folders where folder.lastPathComponent != keeping {
            let created = (try? folder.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? .distantPast
            if now.timeIntervalSince(created) > age {
                try? FileManager.default.removeItem(at: folder)
            }
        }
    }

    static func remove(id: String) {
        guard let folder = folderURL(for: id) else { return }
        try? FileManager.default.removeItem(at: folder)
    }
}
