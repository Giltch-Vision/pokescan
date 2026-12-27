import Foundation

/// Fait le lien entre les noms de sets des différentes bases.
enum SetResolver {
    static func normalize(_ s: String) -> String {
        s.lowercased().folding(options: .diacriticInsensitive, locale: nil)
            .replacingOccurrences(of: "&", with: "and")
            .filter { $0.isLetter || $0.isNumber }
    }

    /// "sv3pt5" -> "sv03.5", "me5" -> "me05", "rsv10pt5" -> "sv10.5w"
    static func tcgdexId(fromPokemonTCG id: String) -> String {
        if id == "rsv10pt5" { return "sv10.5w" }
        if id == "zsv10pt5" { return "sv10.5b" }
        let s = id.replacingOccurrences(of: "pt", with: ".")
        for prefix in ["sv", "me"] where s.hasPrefix(prefix) {
            let rest = s.dropFirst(prefix.count)
            if let first = rest.first, first.isNumber {
                let whole = rest.prefix { $0.isNumber }
                return prefix + (whole.count == 1 ? "0" : "") + rest
            }
        }
        return s
    }

    static func match(name: String?, pokemonTCG: String?, in sets: [TCGdex.SetBrief]) -> TCGdex.SetBrief? {
        let real = sets.filter { !TCGdex.isPocket($0.id) }
        if let pokemonTCG {
            let id = tcgdexId(fromPokemonTCG: pokemonTCG)
            if let s = real.first(where: { $0.id == id }) { return s }
        }
        guard let name else { return nil }
        let n = normalize(name)
        if let s = real.first(where: { normalize($0.name) == n }) { return s }
        // "Scarlet & Violet 151" -> "151"
        for prefix in ["scarletandviolet", "swordandshield", "sunandmoon", "megaevolution", "me", "sv"]
        where n.hasPrefix(prefix) && n.count > prefix.count {
            let short = String(n.dropFirst(prefix.count))
            if let s = real.first(where: { normalize($0.name) == short }) { return s }
        }
        return nil
    }

    /// "Chinese CSV9.5C" -> "CSV9.5C", "Chinese Gem Pack 3" -> "CBB3C"
    static func chineseCode(_ name: String) -> String {
        let s = name.replacingOccurrences(of: "Chinese ", with: "")
        if s.hasPrefix("Gem Pack") {
            let n = s.filter { $0.isNumber }
            return "CBB\(n.isEmpty ? "1" : n)C"
        }
        return s
    }
}
