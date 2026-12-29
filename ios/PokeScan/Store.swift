import Foundation
import SwiftUI

/// L'annuaire, enregistré uniquement sur le téléphone.
@MainActor
final class CardStore: ObservableObject {
    @Published private(set) var cards: [ScannedCard] = []
    @Published private(set) var refreshing = false
    @Published var usdToEur = UserDefaults.standard.double(forKey: "usdToEur") > 0 ? UserDefaults.standard.double(forKey: "usdToEur") : 0.93
    private let file: URL

    init(file: URL? = nil) {
        self.file = file ?? URL.documentsDirectory.appending(path: "annuaire.json")
        guard let data = try? Data(contentsOf: self.file) else { return }
        do { cards = try JSONDecoder().decode([ScannedCard].self, from: data) }
        catch {
            // Fichier illisible : on le garde de côté au lieu de l'écraser.
            try? FileManager.default.moveItem(at: self.file, to: self.file.appendingPathExtension("illisible-\(Int(Date().timeIntervalSince1970))"))
        }
    }

    func add(_ card: ScannedCard) { cards.append(card); save() }
    func remove(_ card: ScannedCard) {
        cards.removeAll { $0.id == card.id }
        try? FileManager.default.removeItem(at: photoFile(card))
        save()
    }
    func update(_ card: ScannedCard) {
        guard let i = cards.firstIndex(where: { $0.id == card.id }) else { return }
        cards[i] = card
        save()
    }

    // MARK: Prix du jour

    /// Cartes à actualiser. TCGdex est illimité ; les appels PokeInvest sont comptés, donc les cartes passent à tour de rôle.
    static func plan(_ cards: [ScannedCard], force: Bool, gradedPerDay: Int) -> [(id: UUID, graded: Bool)] {
        let today = Calendar.current.isDateInToday
        let left = max(0, gradedPerDay - cards.filter { $0.gradedAt.map(today) ?? false }.count)
        let graded = Set(cards.filter { $0.pokeInvestKey != nil && !($0.gradedAt.map(today) ?? false) }
            .sorted { ($0.gradedAt ?? .distantPast) < ($1.gradedAt ?? .distantPast) }.prefix(left).map(\.id))
        return cards.sorted { $0.updatedAt < $1.updatedAt }
            .filter { graded.contains($0.id) || ($0.cardId != nil && (force || !today($0.updatedAt))) }
            .map { ($0.id, graded.contains($0.id)) }
    }

    /// Lancé à chaque ouverture de l'app, et par iOS en arrière-plan quand il le permet.
    func refreshPrices(force: Bool = false) async {
        guard !refreshing else { return }
        refreshing = true
        defer { refreshing = false }
        var failures = 0
        // Sans clé : 10 appels par jour, scans compris. Avec clé : 500 par mois.
        for item in Self.plan(cards, force: force, gradedPerDay: AppConfig.pokeInvestKey.isEmpty ? 5 : 12) {
            guard !Task.isCancelled, failures < 5, var c = cards.first(where: { $0.id == item.id }) else { continue }
            if await ScanService.shared.refresh(&c, graded: item.graded) { failures = 0; applyPrices(c) } else { failures += 1 }
        }
    }

    /// La carte a pu être supprimée, ou son état changé, pendant le chargement.
    func applyPrices(_ fresh: ScannedCard) {
        guard let i = cards.firstIndex(where: { $0.id == fresh.id }) else { return }
        var c = fresh
        c.condition = cards[i].condition
        c.conditionNote = cards[i].conditionNote
        cards[i] = c
        save()
    }

    // Photo du scan : visuel de secours quand aucune base n'a d'image.
    private func photoFile(_ card: ScannedCard) -> URL { file.deletingLastPathComponent().appending(path: "photos/\(card.id.uuidString).jpg") }
    func savePhoto(_ image: UIImage, for card: ScannedCard) {
        let f = photoFile(card)
        try? FileManager.default.createDirectory(at: f.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? image.jpegData(compressionQuality: 0.8)?.write(to: f)
    }
    func art(_ card: ScannedCard) -> CardArt {
        let f = photoFile(card)
        return CardArt(url: card.imageURL, cardId: card.cardId, productId: card.productId, language: card.language,
                       photo: FileManager.default.fileExists(atPath: f.path) ? f : nil)
    }

    var totalEUR: Double { cards.compactMap(\.rawEUR).reduce(0, +) }

    private func save() {
        if let data = try? JSONEncoder().encode(cards) { try? data.write(to: file, options: .atomic) }
    }
}

enum Money {
    static func eur(_ v: Double?) -> String { format(v, "EUR") }
    static func format(_ v: Double?, _ currency: String) -> String {
        guard let v, v > 0 else { return "—" }
        return v.formatted(.currency(code: currency).locale(Locale(identifier: "fr_FR")).precision(.fractionLength(v >= 1000 ? 0 : 2)))
    }
    static func percent(_ v: Double?) -> String {
        guard let v else { return "—" }
        return (v >= 0 ? "+" : "") + (v * 100).formatted(.number.precision(.fractionLength(0)).locale(Locale(identifier: "fr_FR"))) + " %"
    }
}
