import Foundation
import FirebaseAuth
import FirebaseFirestore
import Kingfisher
import UIKit

/// Interruptor remoto (`appConfig/yearRecap`) y descarga del resumen anual.
/// La comprobación se cachea para no leer Firestore en cada aparición del feed.
@MainActor
final class YearRecapService: ObservableObject {
    static let shared = YearRecapService()

    @Published private(set) var isAvailable = false
    @Published private(set) var year: Int = Calendar.current.component(.year, from: Date())

    private var checkedUserId: String?
    private var lastCheck: Date?
    private var isChecking = false
    private var availableUntil: Date?
    private var cached: (userId: String, timeZone: String, recap: YearRecap, at: Date)?
    private let recheckInterval: TimeInterval = 15 * 60
    private let recapCacheInterval: TimeInterval = 10 * 60

    private init() {}

    /// Lee el interruptor si toca (cambio de cuenta o caché caducada).
    func refreshAvailability(force: Bool = false) {
        guard let uid = Auth.auth().currentUser?.uid else {
            reset()
            return
        }
        if uid != checkedUserId {
            isAvailable = false
            cached = nil
        } else if !force, let lastCheck, Date().timeIntervalSince(lastCheck) < recheckInterval {
            // La ventana puede cerrarse sin otra lectura.
            if let availableUntil, Date() >= availableUntil { isAvailable = false }
            return
        }
        guard !isChecking else { return }
        isChecking = true

        Firestore.firestore().collection("appConfig").document("yearRecap").getDocument { [weak self] snapshot, error in
            let data = snapshot?.data()
            let failed = error != nil
            Task { @MainActor in
                guard let self else { return }
                self.isChecking = false
                guard Auth.auth().currentUser?.uid == uid else { return }
                // Sin red no se cambia el estado anterior; se reintenta en la próxima aparición.
                guard !failed else { return }
                self.checkedUserId = uid
                self.lastCheck = Date()
                self.apply(config: data, uid: uid)
            }
        }
    }

    private func apply(config: [String: Any]?, uid: String) {
        guard let config else {
            isAvailable = false
            availableUntil = nil
            return
        }
        if let configYear = (config["year"] as? NSNumber)?.intValue, configYear > 2000 {
            year = configYear
        }
        let from = (config["availableFrom"] as? Timestamp)?.dateValue()
        let until = (config["availableUntil"] as? Timestamp)?.dateValue()
        availableUntil = until
        let previewIds = config["previewUserIds"] as? [String] ?? []
        if previewIds.contains(uid) {
            isAvailable = true
            availableUntil = nil
            return
        }
        let enabled = config["enabled"] as? Bool ?? false
        let now = Date()
        let afterStart = from.map { now >= $0 } ?? true
        let beforeEnd = until.map { now < $0 } ?? true
        isAvailable = enabled && afterStart && beforeEnd
    }

    private func reset() {
        isAvailable = false
        checkedUserId = nil
        lastCheck = nil
        cached = nil
    }

    /// `nil` si el backend dice que no está disponible para esta cuenta.
    func fetchRecap(refresh: Bool = false) async throws -> YearRecap? {
        guard let uid = Auth.auth().currentUser?.uid else { throw StoryMusicCatalog.CatalogError.unauthorized }
        let timeZone = TimeZone.current.identifier
        if !refresh, let cached, cached.userId == uid, cached.timeZone == timeZone,
           Date().timeIntervalSince(cached.at) < recapCacheInterval {
            return cached.recap
        }
        var body: [String: Any] = ["timeZone": timeZone]
        if refresh { body["refresh"] = true }
        // El primer cálculo del año puede tardar más que una llamada normal.
        let response: YearRecapResponse = try await StoryMusicCatalog.request("getYearRecap", body: body, timeout: 60)
        guard response.available, let recap = response.recap else {
            if Auth.auth().currentUser?.uid == uid { isAvailable = false }
            return nil
        }
        cached = (uid, timeZone, recap, Date())
        year = recap.year
        return recap
    }

    /// Para pintar y para `ImageRenderer`, que no espera a imágenes remotas.
    static func loadImage(_ urlString: String?) async -> UIImage? {
        guard let urlString, let url = URL(string: urlString) else { return nil }
        return try? await KingfisherManager.shared.retrieveImage(with: url).image
    }
}
