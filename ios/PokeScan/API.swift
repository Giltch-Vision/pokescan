import Foundation
import UIKit

enum AppConfig {
    static let owner = "Giltch-Vision"
    static let signalsURL = "https://raw.githubusercontent.com/\(owner)/pokescan/data/signals.json"
    static var pokeInvestKey: String {
        (UserDefaults.standard.string(forKey: "pokeInvestKey") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

struct AppError: LocalizedError {
    var errorDescription: String?
    init(_ text: String) { errorDescription = text }
}

enum HTTP {
    static func data(_ request: URLRequest) async throws -> Data {
        var request = request
        request.timeoutInterval = 30
        let (data, response) = try await URLSession.shared.data(for: request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        if code == 429 { throw AppError("Limite gratuite atteinte pour aujourd'hui. Ajoute ta clé PokeInvest dans Réglages.") }
        guard (200..<300).contains(code) else { throw AppError("Le service a répondu par l'erreur \(code).") }
        return data
    }

    static func get<T: Decodable>(_ url: String, as type: T.Type = T.self) async throws -> T {
        guard let u = URL(string: url) else { throw AppError("Adresse invalide.") }
        return try JSONDecoder().decode(T.self, from: try await data(URLRequest(url: u)))
    }
}

// MARK: - TCGdex : noms, sets et prix Cardmarket (gratuit, sans clé)

enum TCGdex {
    struct SetBrief: Decodable {
        struct Count: Decodable { var total: Int?; var official: Int? }
        var id: String
        var name: String
        var cardCount: Count?
        var releaseDate: String?
    }
    struct CardBrief: Decodable { var id: String; var localId: String; var name: String; var image: String? }
    struct SetDetail: Decodable { var id: String; var name: String; var releaseDate: String?; var cards: [CardBrief]? }

    struct Cardmarket: Decodable {
        var low: Double?, trend: Double?, avg: Double?, avg7: Double?, avg30: Double?
        var trendHolo: Double?, lowHolo: Double?, avg7Holo: Double?, avg30Holo: Double?
        enum CodingKeys: String, CodingKey {
            case low, trend, avg, avg7, avg30
            case trendHolo = "trend-holo", lowHolo = "low-holo", avg7Holo = "avg7-holo", avg30Holo = "avg30-holo"
        }
    }
    struct Pricing: Decodable { var cardmarket: Cardmarket? }
    struct Variant: Decodable {
        struct Third: Decodable { var tcgplayer: Int? }
        var type: String?
        var thirdParty: Third?
    }
    struct Card: Decodable {
        var id: String
        var localId: String
        var name: String
        var image: String?
        var rarity: String?
        var illustrator: String?
        var set: SetBrief
        var pricing: Pricing?
        var variants_detailed: [Variant]?
    }

    static func languageCode(_ l: CardLanguage) -> String { l == .zh ? "zh-tw" : l.rawValue }

    static func sets(_ l: CardLanguage) async throws -> [SetBrief] {
        try await HTTP.get("https://api.tcgdex.net/v2/\(languageCode(l))/sets")
    }
    static func set(_ id: String, _ l: CardLanguage) async throws -> SetDetail {
        try await HTTP.get("https://api.tcgdex.net/v2/\(languageCode(l))/sets/\(id)")
    }
    static func card(_ id: String, _ l: CardLanguage) async throws -> Card {
        try await HTTP.get("https://api.tcgdex.net/v2/\(languageCode(l))/cards/\(id)")
    }
    static func search(_ name: String, _ l: CardLanguage) async throws -> [CardBrief] {
        let q = name.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? name
        let all: [CardBrief] = try await HTTP.get("https://api.tcgdex.net/v2/\(languageCode(l))/cards?name=\(q)")
        // Les cartes du jeu mobile Pocket n'existent pas en papier.
        return Array(all.filter { !isPocket($0.id) }.reversed().prefix(60))
    }

    /// Sets du jeu mobile Pocket : A1, A2a, B1, B2a, P-A...
    static func isPocket(_ id: String) -> Bool {
        id.range(of: #"^(P-)?[AB][0-9]?[a-z]?(-|$)"#, options: .regularExpression) != nil
    }

    /// "199" et "001" doivent correspondre à "199" et "1".
    static func sameNumber(_ a: String, _ b: String) -> Bool {
        func norm(_ s: String) -> String {
            let letters = s.prefix { !$0.isNumber }.uppercased()
            return letters + (Int(s.dropFirst(letters.count)).map(String.init) ?? String(s.dropFirst(letters.count)))
        }
        return norm(a) == norm(b)
    }
}

// MARK: - PokeInvest : identification par photo et prix gradés

enum PokeInvest {
    struct Match: Decodable, Identifiable, Hashable {
        var id: String
        var name: String
        var set: String?
        var image: String?
        var confidence: String?
        var similarity: Double?
        var ungraded_usd: Double?
        var psa_10_usd: Double?
        var psa_population: Int?

        var number: String? {
            name.components(separatedBy: "#").dropFirst().last.map { $0.trimmingCharacters(in: .whitespaces) }
        }
        var cleanName: String {
            (name.components(separatedBy: "#").first ?? name).trimmingCharacters(in: .whitespaces)
        }
        /// "https://images.pokemontcg.io/sv3pt5/199_hires.png" -> "sv3pt5"
        var pokemonTCGSet: String? {
            guard let image, image.contains("images.pokemontcg.io/"), let u = URL(string: image) else { return nil }
            return u.pathComponents.count > 1 ? u.pathComponents[1] : nil
        }
        var isChinese: Bool { (set ?? "").hasPrefix("Chinese") }
    }
    struct Identification: Decodable { var best: Match?; var candidates: [Match]? }

    static func identify(_ image: UIImage) async throws -> [Match] {
        guard let jpeg = image.jpegData(compressionQuality: 0.85) else { throw AppError("Photo illisible.") }
        let boundary = "pokescan-\(UUID().uuidString)"
        var r = request("https://www.pokeinvest.io/api/identify")
        r.httpMethod = "POST"
        r.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        var body = Data()
        body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"image\"; filename=\"card.jpg\"\r\nContent-Type: image/jpeg\r\n\r\n".utf8))
        body.append(jpeg)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        r.httpBody = body
        let res = try JSONDecoder().decode(Identification.self, from: try await HTTP.data(r))
        var out = res.candidates ?? []
        if let b = res.best, !out.contains(where: { $0.id == b.id }) { out.insert(b, at: 0) }
        return out
    }

    struct Prices: Decodable {
        struct Entry: Decodable { var grader: String; var grade: String; var median_usd: Double?; var sales: Int? }
        struct Raw: Decodable { var median_usd: Double? }
        struct Population: Decodable { var psa_total: Int? }
        var graded: [Entry]?
        var ungraded: Raw?
        var population: Population?

        func psa(_ grade: String) -> Entry? {
            graded?.first { $0.grader.uppercased() == "PSA" && $0.grade.uppercased().replacingOccurrences(of: "PSA", with: "").trimmingCharacters(in: .whitespaces) == grade }
        }
    }

    /// key : identifiant PokeInvest (pi_...) ou numéro de produit TCGplayer.
    static func prices(_ key: String) async throws -> Prices {
        try JSONDecoder().decode(Prices.self, from: try await HTTP.data(request("https://www.pokeinvest.io/api/prices/\(key)")))
    }

    private static func request(_ url: String) -> URLRequest {
        var r = URLRequest(url: URL(string: url)!)
        if !AppConfig.pokeInvestKey.isEmpty { r.setValue(AppConfig.pokeInvestKey, forHTTPHeaderField: "X-API-Key") }
        return r
    }
}

enum SignalsAPI {
    static func load() async throws -> SignalFeed {
        var r = URLRequest(url: URL(string: AppConfig.signalsURL)!)
        r.cachePolicy = .reloadIgnoringLocalCacheData
        return try JSONDecoder().decode(SignalFeed.self, from: try await HTTP.data(r))
    }
}
