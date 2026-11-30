import Foundation

// MARK: - Respuesta de getYearRecap

/// Todo opcional: el backend puede omitir campos o mandarlos a null sin romper la pantalla.
struct YearRecapResponse: Decodable {
    let available: Bool
    let recap: YearRecap?

    private enum CodingKeys: String, CodingKey { case available, recap }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        available = c.lenientBool(.available) ?? false
        recap = try? c.decodeIfPresent(YearRecap.self, forKey: .recap)
    }
}

struct YearRecap: Decodable {
    struct MomentRef: Decodable {
        let id: String?
        let thumbnailURL: String?
        let date: Date?
        let reactions: Int
        let location: String?

        private enum CodingKeys: String, CodingKey { case id, thumbnailURL, date, reactions, location }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = c.lenientString(.id)
            thumbnailURL = c.lenientString(.thumbnailURL)
            date = c.lenientDate(.date)
            reactions = c.lenientInt(.reactions) ?? 0
            location = c.lenientString(.location)
        }
    }

    struct Moments: Decodable {
        var count = 0
        var photos = 0
        var videos = 0
        var reels = 0
        var carousels = 0
        var first: MomentRef?
        var top: MomentRef?
        var reactionsReceived = 0
        var reactionsGiven: Int?
        var signatureReaction: String?

        private enum CodingKeys: String, CodingKey {
            case count, photos, videos, reels, carousels, first, top, reactionsReceived, reactionsGiven, signatureReaction
        }

        init() {}

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            count = c.lenientInt(.count) ?? 0
            photos = c.lenientInt(.photos) ?? 0
            videos = c.lenientInt(.videos) ?? 0
            reels = c.lenientInt(.reels) ?? 0
            carousels = c.lenientInt(.carousels) ?? 0
            first = try? c.decodeIfPresent(MomentRef.self, forKey: .first)
            top = try? c.decodeIfPresent(MomentRef.self, forKey: .top)
            reactionsReceived = c.lenientInt(.reactionsReceived) ?? 0
            reactionsGiven = c.lenientInt(.reactionsGiven)
            signatureReaction = c.lenientString(.signatureReaction)
        }
    }

    struct Song: Decodable {
        let title: String
        let artist: String?
        let artworkURL: String?
        let count: Int

        private enum CodingKeys: String, CodingKey { case title, artist, artworkURL, count }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            title = c.lenientString(.title) ?? ""
            artist = c.lenientString(.artist)
            artworkURL = c.lenientString(.artworkURL)
            count = c.lenientInt(.count) ?? 0
        }
    }

    struct Stories: Decodable {
        var count = 0
        var chains = 0
        var topSong: Song?

        private enum CodingKeys: String, CodingKey { case count, chains, topSong }

        init() {}

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            count = c.lenientInt(.count) ?? 0
            chains = c.lenientInt(.chains) ?? 0
            let song = try? c.decodeIfPresent(Song.self, forKey: .topSong)
            topSong = (song?.title.isEmpty == false) ? song : nil
        }
    }

    struct Pin: Decodable {
        let lat: Double
        let lng: Double
    }

    struct Place: Decodable {
        let name: String
        let count: Int

        private enum CodingKeys: String, CodingKey { case name, count }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            name = c.lenientString(.name) ?? ""
            count = c.lenientInt(.count) ?? 0
        }
    }

    struct Places: Decodable {
        var distinct = 0
        var top: [Place] = []
        var pins: [Pin] = []

        private enum CodingKeys: String, CodingKey { case distinct, top, pins }

        init() {}

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            distinct = c.lenientInt(.distinct) ?? 0
            top = (try? c.decodeIfPresent([RecapLenient<Place>].self, forKey: .top))?
                .compactMap(\.value).filter { !$0.name.isEmpty } ?? []
            pins = (try? c.decodeIfPresent([RecapLenient<Pin>].self, forKey: .pins))?
                .compactMap(\.value)
                .filter { $0.lat.isFinite && $0.lng.isFinite && abs($0.lat) <= 90 && abs($0.lng) <= 180 } ?? []
        }
    }

    struct Person: Decodable, Identifiable {
        let userId: String
        let username: String
        let profileImageURL: String?
        var id: String { userId }

        private enum CodingKeys: String, CodingKey { case userId, username, profileImageURL }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            userId = c.lenientString(.userId) ?? UUID().uuidString
            username = c.lenientString(.username) ?? ""
            profileImageURL = c.lenientString(.profileImageURL)
        }
    }

    struct Echoes: Decodable {
        var count = 0
        var places: [String] = []

        private enum CodingKeys: String, CodingKey { case count, places }

        init() {}

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            count = c.lenientInt(.count) ?? 0
            places = (try? c.decodeIfPresent([RecapLenient<String>].self, forKey: .places))?
                .compactMap(\.value)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty } ?? []
        }
    }

    var year: Int
    var moments: Moments
    var stories: Stories
    var activeDays: Int
    var longestStreak: Int
    var byMonth: [Int]
    var topMonth: Int?
    var activeHour: Int?
    var activeWeekday: Int?
    var places: Places
    var topPeople: [Person]
    var reactionsGiven: Int
    var signatureReaction: String?
    var echoes: Echoes
    var newFollowers: Int?
    var profileVisits: Int?
    var personality: String?
    var isLight: Bool
    var username: String
    var profileImageURL: String?

    private enum CodingKeys: String, CodingKey {
        case year, moments, stories, activeDays, longestStreak, byMonth, topMonth, activeHour, activeWeekday
        case places, topPeople, reactionsGiven, signatureReaction, echoes, newFollowers, profileVisits
        case personality, isLight, username, profileImageURL
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        year = c.lenientInt(.year) ?? Calendar.current.component(.year, from: Date())
        let decodedMoments = (try? c.decodeIfPresent(Moments.self, forKey: .moments)) ?? Moments()
        moments = decodedMoments
        stories = (try? c.decodeIfPresent(Stories.self, forKey: .stories)) ?? Stories()
        activeDays = c.lenientInt(.activeDays) ?? 0
        longestStreak = c.lenientInt(.longestStreak) ?? 0
        let months = (try? c.decodeIfPresent([RecapLenient<Int>].self, forKey: .byMonth))?.map { max($0.value ?? 0, 0) } ?? []
        byMonth = Array((months + Array(repeating: 0, count: 12)).prefix(12))
        topMonth = c.lenientInt(.topMonth).flatMap { (0..<12).contains($0) ? $0 : nil }
        activeHour = c.lenientInt(.activeHour).flatMap { (0..<24).contains($0) ? $0 : nil }
        activeWeekday = c.lenientInt(.activeWeekday).flatMap { (0..<7).contains($0) ? $0 : nil }
        places = (try? c.decodeIfPresent(Places.self, forKey: .places)) ?? Places()
        let people = (try? c.decodeIfPresent([RecapLenient<Person>].self, forKey: .topPeople))?
            .compactMap(\.value).filter { !$0.username.isEmpty } ?? []
        topPeople = Array(people.prefix(5))
        // El contrato admite ambos sitios: raíz o dentro de `moments`.
        reactionsGiven = c.lenientInt(.reactionsGiven) ?? decodedMoments.reactionsGiven ?? 0
        signatureReaction = c.lenientString(.signatureReaction) ?? decodedMoments.signatureReaction
        echoes = (try? c.decodeIfPresent(Echoes.self, forKey: .echoes)) ?? Echoes()
        newFollowers = c.lenientInt(.newFollowers)
        profileVisits = c.lenientInt(.profileVisits)
        personality = c.lenientString(.personality)
        isLight = c.lenientBool(.isLight) ?? false
        username = c.lenientString(.username) ?? ""
        profileImageURL = c.lenientString(.profileImageURL)
    }

    /// Mes con más actividad; si el backend no lo manda se deduce de `byMonth`.
    var resolvedTopMonth: Int? {
        if let topMonth { return topMonth }
        guard let peak = byMonth.max(), peak > 0 else { return nil }
        return byMonth.firstIndex(of: peak)
    }

    var topPlaceName: String? { places.top.first?.name }
}

// MARK: - Pantallas

enum YearRecapSlide: Hashable {
    case intro, numbers, month, places, people, star, echoes, soundtrack, personality, justStarted, final

    /// Duraciones del prototipo aprobado (segundos).
    var duration: TimeInterval {
        switch self {
        case .intro: return 5.2
        case .numbers: return 5.8
        case .month: return 6.5
        case .places: return 6.2
        case .people: return 6.0
        case .star: return 6.2
        case .echoes: return 5.2
        case .soundtrack: return 6.0
        case .personality: return 7.0
        case .justStarted: return 6.0
        case .final: return 9.0
        }
    }

    /// Fondos claros: la cabecera y las barras pasan a tinta.
    var usesDarkChrome: Bool {
        switch self {
        case .numbers, .star, .justStarted: return true
        default: return false
        }
    }

    static func sequence(for recap: YearRecap) -> [YearRecapSlide] {
        if recap.isLight { return [.intro, .justStarted, .final] }
        var slides: [YearRecapSlide] = [.intro, .numbers]
        if recap.resolvedTopMonth != nil { slides.append(.month) }
        if recap.places.distinct > 0 { slides.append(.places) }
        if !recap.topPeople.isEmpty { slides.append(.people) }
        if recap.moments.top != nil { slides.append(.star) }
        if recap.echoes.count > 0 { slides.append(.echoes) }
        if recap.stories.topSong != nil { slides.append(.soundtrack) }
        slides.append(contentsOf: [.personality, .final])
        return slides
    }
}

// MARK: - Decodificación tolerante

/// Ignora elementos sueltos que no encajen en vez de tirar todo el array.
struct RecapLenient<T: Decodable>: Decodable {
    let value: T?
    init(from decoder: Decoder) throws {
        value = try? T(from: decoder)
    }
}

fileprivate extension KeyedDecodingContainer {
    func lenientInt(_ key: Key) -> Int? {
        if let v = try? decodeIfPresent(Int.self, forKey: key) { return v }
        if let v = try? decodeIfPresent(Double.self, forKey: key), v.isFinite { return Int(v) }
        if let s = try? decodeIfPresent(String.self, forKey: key) { return Int(s) }
        return nil
    }

    func lenientBool(_ key: Key) -> Bool? {
        if let v = try? decodeIfPresent(Bool.self, forKey: key) { return v }
        if let v = lenientInt(key) { return v != 0 }
        return nil
    }

    func lenientString(_ key: Key) -> String? {
        guard let s = try? decodeIfPresent(String.self, forKey: key) else { return nil }
        let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    func lenientDate(_ key: Key) -> Date? {
        if let s = lenientString(key) {
            let withFraction = ISO8601DateFormatter()
            withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let d = withFraction.date(from: s) { return d }
            return ISO8601DateFormatter().date(from: s)
        }
        if let ms = try? decodeIfPresent(Double.self, forKey: key), ms.isFinite, ms > 0 {
            return Date(timeIntervalSince1970: ms > 1e11 ? ms / 1000 : ms)
        }
        return nil
    }
}
