import Foundation

enum CardLanguage: String, Codable, CaseIterable, Identifiable {
    case fr, en, zh
    var id: String { rawValue }
    var label: String {
        switch self {
        case .fr: return "Français"
        case .en: return "Anglais"
        case .zh: return "Chinois"
        }
    }
    var flag: String {
        switch self {
        case .fr: return "🇫🇷"
        case .en: return "🇬🇧"
        case .zh: return "🇨🇳"
        }
    }
}

/// Une carte enregistrée dans l'annuaire.
struct ScannedCard: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    var setName: String
    var setId: String?
    var releaseDate: String?          // "2026-11-06"
    var number: String?
    var rarity: String?
    var illustrator: String?
    var language: CardLanguage
    var imageURL: String?
    var cardId: String?               // identifiant TCGdex
    var productId: Int?               // identifiant TCGplayer
    var pokeInvestId: String?
    var rawEUR: Double?
    var rawLowEUR: Double?
    var rawUSD: Double?
    var avg7EUR: Double?
    var avg30EUR: Double?
    var psa9USD: Double?
    var psa10USD: Double?
    var psa10Sales: Int?
    var psa9Sales: Int?
    var psaPopulation: Int?
    var condition: CardCondition?
    var conditionNote: String?        // renseigné seulement par l'analyse automatique
    var scannedAt = Date()
    var updatedAt = Date()            // dernière réponse d'une source de prix
    var gradedAt: Date?               // dernière réponse de PokeInvest (appels limités)

    var pokeInvestKey: String? { pokeInvestId ?? productId.map(String.init) }

    /// Évolution du prix moyen de la semaine par rapport au mois.
    var weeklyTrend: Double? {
        guard let a = avg7EUR, let b = avg30EUR, b > 0 else { return nil }
        return a / b - 1
    }
}

enum DirectorySort: String, CaseIterable, Identifiable {
    case setNewest = "Set le plus récent"
    case setOldest = "Set le plus ancien"
    case valueHigh = "Prix décroissant"
    case scannedRecent = "Derniers scans"
    case name = "Nom (A-Z)"
    var id: String { rawValue }

    func apply(_ cards: [ScannedCard]) -> [ScannedCard] {
        let number: (ScannedCard) -> Int = { Int(($0.number ?? "").prefix { $0.isNumber }) ?? 0 }
        return cards.sorted { a, b in
            switch self {
            case .setNewest, .setOldest:
                // Une date inconnue va toujours à la fin.
                let da = a.releaseDate ?? "", db = b.releaseDate ?? ""
                if da != db {
                    if da.isEmpty { return false }
                    if db.isEmpty { return true }
                    return self == .setNewest ? da > db : da < db
                }
                if a.setName != b.setName { return a.setName < b.setName }
                return number(a) < number(b)
            case .valueHigh: return (a.rawEUR ?? -1) > (b.rawEUR ?? -1)
            case .scannedRecent: return a.scannedAt > b.scannedAt
            case .name: return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
            }
        }
    }
}

// MARK: - Alertes publiées par le moteur

struct SignalFeed: Codable {
    var generatedAt: String
    var usdToEur: Double
    var model: ModelInfo
    var cards: [Signal]
    var sealed: [Signal]
    var chinese: [Signal]
    var forums: [ForumTopic]
}

struct ModelInfo: Codable {
    var horizonDays: Int
    var summary: String
}

struct ShopLink: Codable, Hashable {
    var name: String
    var url: String
    var priceEUR: Double?
    var note: String?
}

struct Signal: Codable, Identifiable, Hashable {
    var id: String
    var name: String
    var nameFr: String?
    var setName: String
    var setNameFr: String?
    var kind: String
    var image: String?
    var imageNote: String?
    var priceEUR: Double
    var lowEUR: Double?
    var score: Int
    var expected: Double?
    var change7: Double?
    var change30: Double?
    var change90: Double?
    var reasons: [String]
    var risks: [String]
    var shops: [ShopLink]

    var displayName: String { nameFr ?? name }
    var displaySet: String { setNameFr ?? setName }
    var isCard: Bool { !["ETB", "UPC", "Display", "Bundle", "Blister", "Tin", "Booster", "Coffret", "Scellé"].contains(kind) }
}

struct ForumTopic: Codable, Identifiable, Hashable {
    var title: String
    var url: String
    var views: Int
    var replies: Int
    var id: String { url }
}
