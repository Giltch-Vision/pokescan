import Foundation
import UIKit

/// Une proposition d'identification, à confirmer par l'utilisateur.
struct Candidate: Identifiable, Hashable {
    var id: String
    var name: String
    var setName: String
    var number: String?
    var imageURL: String?
    var certain: Bool
    var match: PokeInvest.Match?
    var tcgdexId: String?

    func art(_ language: CardLanguage) -> CardArt { CardArt(url: imageURL, cardId: tcgdexId, language: language) }
}

struct ScanResult {
    var candidates: [Candidate]
    var language: CardLanguage
    var notice: String?
}

@MainActor
final class ScanService {
    static let shared = ScanService()
    private var setCache: [CardLanguage: [TCGdex.SetBrief]] = [:]
    private var rate: Double?

    func scan(_ photo: UIImage) async throws -> ScanResult {
        let image = photo.prepared()
        async let textTask = CardText.read(image)
        var matches: [PokeInvest.Match] = []
        var notice: String?
        do { matches = try await PokeInvest.identify(image) }
        catch { notice = error.localizedDescription }
        let text = await textTask

        var out = matches.map { m in
            Candidate(id: m.id, name: m.cleanName, setName: m.set ?? "Set inconnu", number: m.number, imageURL: m.image,
                      certain: m.confidence == "verified" || (m.similarity ?? 0) > 0.9, match: m, tcgdexId: nil)
        }
        let language = text.language ?? (matches.first?.isChinese == true ? .zh : .fr)
        // Secours : le numéro lu sur la carte suffit souvent à retrouver le set.
        if out.isEmpty { out = try await byNumber(text, language == .zh ? .fr : language) }
        // Le numéro imprimé départage deux cartes qui se ressemblent.
        if let n = text.number {
            let same = { (c: Candidate) in c.number.map { TCGdex.sameNumber($0, n) } ?? false }
            if out.first?.certain != true { out = out.filter(same) + out.filter { !same($0) } }
        }
        if out.isEmpty { throw AppError(notice ?? "Carte non reconnue. Reprends la photo bien à plat, sans reflet, ou cherche-la par son nom.") }
        return ScanResult(candidates: Array(out.prefix(6)), language: language, notice: notice)
    }

    private func byNumber(_ text: CardText, _ lang: CardLanguage) async throws -> [Candidate] {
        guard let number = text.number, let total = text.total else { return [] }
        let sets = try await sets(lang).filter { $0.cardCount?.official == total && !TCGdex.isPocket($0.id) }
        var out: [Candidate] = []
        for s in sets {
            guard let detail = try? await TCGdex.set(s.id, lang),
                  let c = detail.cards?.first(where: { TCGdex.sameNumber($0.localId, number) }) else { continue }
            let lines = text.lines.map(SetResolver.normalize)
            let name = SetResolver.normalize(c.name)
            let seen = lines.contains { $0.contains(name) }
            let item = Candidate(id: c.id, name: c.name, setName: detail.name, number: c.localId,
                                 imageURL: c.image.map { $0 + "/low.jpg" }, certain: seen, match: nil, tcgdexId: c.id)
            if seen { out.insert(item, at: 0) } else { out.append(item) }
        }
        return out
    }

    func search(_ name: String, _ lang: CardLanguage) async throws -> [Candidate] {
        let names = Dictionary((try await sets(lang)).map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        return try await TCGdex.search(name, lang).map { c in
            let setId = String(c.id.dropLast(c.localId.count + 1))
            return Candidate(id: c.id, name: c.name, setName: names[setId] ?? setId, number: c.localId,
                             imageURL: c.image.map { $0 + "/low.jpg" }, certain: true, match: nil, tcgdexId: c.id)
        }
    }

    /// Transforme une proposition confirmée en carte complète avec ses prix.
    func resolve(_ c: Candidate, _ lang: CardLanguage) async throws -> ScannedCard {
        let chinese = c.match?.isChinese == true
        var card = ScannedCard(name: c.name, setName: c.setName, number: c.number, language: chinese ? .zh : lang, imageURL: c.imageURL)
        card.pokeInvestId = c.match?.id
        card.rawUSD = c.match?.ungraded_usd
        card.psa10USD = c.match?.psa_10_usd
        card.psaPopulation = c.match?.psa_population

        if chinese {
            let code = SetResolver.chineseCode(c.setName)
            card.setId = code
            if let d = try? await HTTP.get("https://api.tcgdex.net/v2/zh-cn/sets/\(code)", as: TCGdex.SetDetail.self) {
                card.setName = "\(d.name) (\(code))"
                card.releaseDate = d.releaseDate
            } else if code == "CBB1C" {
                card.releaseDate = "2025-01-03"   // date approximative : mise en vente en Europe
            }
        } else if let id = c.tcgdexId {
            card.cardId = id
        } else if let m = c.match, let number = m.number {
            let base = try await sets(.en)
            if let s = SetResolver.match(name: m.set, pokemonTCG: m.pokemonTCGSet, in: base),
               let detail = try? await TCGdex.set(s.id, .en),
               let found = detail.cards?.first(where: { TCGdex.sameNumber($0.localId, number) }) {
                card.cardId = found.id
            }
        }
        await refresh(&card)
        return card
    }

    /// Met à jour les prix. Une source en panne n'efface jamais les anciennes valeurs.
    /// Renvoie faux, sans toucher à `updatedAt`, si aucune source n'a répondu.
    @discardableResult
    func refresh(_ card: inout ScannedCard, graded: Bool = true) async -> Bool {
        var answered = false
        if let id = card.cardId {
            var data = try? await TCGdex.card(id, card.language)
            if data == nil, card.language != .en { data = try? await TCGdex.card(id, .en) }
            if let data {
                answered = true
                card.name = data.name
                card.setName = data.set.name
                card.setId = data.set.id
                card.number = data.localId
                card.rarity = data.rarity
                card.illustrator = data.illustrator
                if let i = data.image { card.imageURL = i + "/high.jpg" }
                if let p = data.pricing?.cardmarket {
                    // Les cartes brillantes ont parfois leurs prix dans les champs "holo".
                    let holo = (p.trend ?? 0) <= 0
                    card.rawEUR = (holo ? p.trendHolo : p.trend) ?? card.rawEUR
                    card.rawLowEUR = (holo ? p.lowHolo : p.low) ?? card.rawLowEUR
                    card.avg7EUR = holo ? p.avg7Holo : p.avg7
                    card.avg30EUR = holo ? p.avg30Holo : p.avg30
                }
                card.productId = data.variants_detailed?.compactMap { $0.thirdParty?.tcgplayer }.first ?? card.productId
                if card.releaseDate == nil {
                    let local = try? await TCGdex.set(data.set.id, card.language)
                    card.releaseDate = local?.releaseDate
                }
                if card.releaseDate == nil {
                    let english = try? await TCGdex.set(data.set.id, .en)
                    card.releaseDate = english?.releaseDate
                }
            }
        }
        if graded, let key = card.pokeInvestKey, let p = try? await PokeInvest.prices(key) {
            answered = true
            card.gradedAt = Date()
            card.psa10USD = p.psa("10")?.median_usd ?? card.psa10USD
            card.psa9USD = p.psa("9")?.median_usd ?? card.psa9USD
            card.psa10Sales = p.psa("10")?.sales
            card.psa9Sales = p.psa("9")?.sales
            card.rawUSD = p.ungraded?.median_usd ?? card.rawUSD
            card.psaPopulation = p.population?.psa_total ?? card.psaPopulation
        }
        // Sans prix Cardmarket (cartes chinoises surtout), le prix suit les ventes en dollars.
        let noCardmarket = card.avg30EUR == nil && card.rawLowEUR == nil
        if (card.rawEUR ?? 0) == 0 || noCardmarket, let usd = card.rawUSD {
            let rate = await usdToEur()
            card.rawEUR = usd * rate
        }
        if answered { card.updatedAt = Date() }
        return answered
    }

    func usdToEur() async -> Double {
        if let rate { return rate }
        struct R: Decodable { var rates: [String: Double] }
        let r = try? await HTTP.get("https://api.frankfurter.dev/v1/latest?base=USD&symbols=EUR", as: R.self)
        if let v = r?.rates["EUR"] { rate = v; UserDefaults.standard.set(v, forKey: "usdToEur") }
        let saved = UserDefaults.standard.double(forKey: "usdToEur")
        return rate ?? (saved > 0 ? saved : 0.93)
    }

    private func sets(_ l: CardLanguage) async throws -> [TCGdex.SetBrief] {
        if let s = setCache[l] { return s }
        let s = try await TCGdex.sets(l)
        setCache[l] = s
        return s
    }
}
