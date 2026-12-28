import CryptoKit
import ImageIO
import SwiftUI

/// Tout ce qui permet de retrouver le visuel d'une carte.
struct CardArt: Hashable {
    var url: String?
    var cardId: String?
    var productId: Int?
    var language: CardLanguage = .fr
    var photo: URL?
}

/// Charge les images avec plusieurs sources de secours et les garde sur le téléphone.
actor ImageLoader {
    static let shared = ImageLoader()

    struct Source: Equatable { var url: String; var note: String? }
    struct Loaded { var image: UIImage; var note: String? }

    static let english = "Image de la version anglaise"
    static let japanese = "Image de la version japonaise"

    private let memory = NSCache<NSString, UIImage>()
    private var running: [String: Task<Loaded?, Never>] = [:]
    private let folder = URL.cachesDirectory.appending(path: "cartes")
    private var japaneseSets: [String: String]?

    /// Le chargement continue même si la ligne sort de l'écran : c'est ce qui laissait des images vides.
    func load(_ art: CardArt, pixels: Int) async -> Loaded? {
        let key = "\(art.hashValue)|\(pixels)"
        if let t = running[key] { return await t.value }
        let t = Task { await self.find(art, pixels) }
        running[key] = t
        let out = await t.value
        running[key] = nil
        return out
    }

    private func find(_ art: CardArt, _ pixels: Int) async -> Loaded? {
        for s in Self.direct(art, small: pixels <= 400) {
            if let i = await image(s.url, pixels) { return Loaded(image: i, note: s.note) }
        }
        if let id = art.cardId {
            for s in await lookup(id, art.language) {
                if let i = await image(s.url, pixels) { return Loaded(image: i, note: s.note) }
            }
        }
        if let p = art.photo, let d = try? Data(contentsOf: p), let i = Self.thumbnail(d, pixels) {
            return Loaded(image: i, note: "Ta photo")
        }
        return nil
    }

    /// Adresses connues sans rien demander à personne.
    static func direct(_ art: CardArt, small: Bool) -> [Source] {
        var out: [Source] = []
        if let u = art.url, !u.isEmpty {
            if small {
                let s = u.replacingOccurrences(of: "/high.jpg", with: "/low.jpg").replacingOccurrences(of: "/1600.jpg", with: "/240.jpg")
                if s != u { out.append(Source(url: s)) }
            }
            out.append(Source(url: u))
            if u.contains("assets.tcgdex.net/fr/") {
                out.append(Source(url: u.replacingOccurrences(of: "/fr/", with: "/en/"), note: english))
            }
        }
        if let p = art.productId { out.append(tcgplayer(p)) }
        return out
    }

    private static func tcgplayer(_ id: Int) -> Source {
        Source(url: "https://tcgplayer-cdn.tcgplayer.com/product/\(id)_in_1000x1000.jpg", note: english)
    }

    /// Cherche la même carte dans une autre langue. Le résultat est retenu pour les prochaines fois.
    func lookup(_ id: String, _ language: CardLanguage) async -> [Source] {
        let key = "visuel-\(language.rawValue)-\(id)"
        if let s = UserDefaults.standard.stringArray(forKey: key), s.count == 2 { return [Source(url: s[0], note: s[1])] }
        let found: Source?
        if language == .zh { found = await chinese(id) } else { found = await western(id) }
        guard let found else { return [] }
        UserDefaults.standard.set([found.url, found.note ?? ""], forKey: key)
        return [found]
    }

    private func western(_ id: String) async -> Source? {
        guard let c = try? await TCGdex.card(id, .en) else { return nil }
        if let i = c.image { return Source(url: i + "/high.jpg", note: Self.english) }
        if let p = c.variants_detailed?.compactMap({ $0.thirdParty?.tcgplayer }).first { return Self.tcgplayer(p) }
        // "sm7.5" s'appelle "sm75" chez pokemontcg.io
        return Source(url: "https://images.pokemontcg.io/\(c.set.id.replacingOccurrences(of: ".", with: ""))/\(c.localId).png", note: Self.english)
    }

    private struct Details: Decodable { var name: String; var localId: String; var image: String?; var hp: Int?; var illustrator: String?; var set: TCGdex.SetBrief? }

    private func chinese(_ id: String) async -> Source? {
        let api = "https://api.tcgdex.net/v2"
        guard let card: Details = try? await HTTP.get("\(api)/zh-tw/cards/\(id)") else { return nil }
        // Même set et même numéro au Japon.
        if japaneseSets == nil, let all: [TCGdex.SetBrief] = try? await HTTP.get("\(api)/ja/sets") {
            japaneseSets = Dictionary(all.map { ($0.id.lowercased(), $0.id) }, uniquingKeysWith: { a, _ in a })
        }
        if let set = card.set?.id.lowercased(), let same = japaneseSets?[set],
           let j: Details = try? await HTTP.get("\(api)/ja/cards/\(same)-\(card.localId)"), let i = j.image {
            return Source(url: i + "/high.jpg", note: Self.japanese)
        }
        // Sinon même Pokémon, mêmes PV et même illustrateur dans les sets anglais.
        guard let species = Species.number(in: card.name), let hp = card.hp,
              let artist = card.illustrator?.addingPercentEncoding(withAllowedCharacters: .alphanumerics),
              let found: [TCGdex.CardBrief] = try? await HTTP.get("\(api)/en/cards?dexId=eq:\(species)&hp=eq:\(hp)&illustrator=\(artist)") else { return nil }
        let real = found.filter { $0.image != nil }
        let best = real.first { !TCGdex.isPocket($0.id) } ?? real.first
        return best?.image.map { Source(url: $0 + "/high.jpg", note: Self.english) }
    }

    private func image(_ url: String, _ pixels: Int) async -> UIImage? {
        let key = "\(url)|\(pixels)" as NSString
        if let i = memory.object(forKey: key) { return i }
        guard let u = URL(string: url) else { return nil }
        let name = SHA256.hash(data: Data(url.utf8)).map { String(format: "%02x", $0) }.joined()
        let file = folder.appending(path: name)
        var data = try? Data(contentsOf: file)
        if data == nil {
            guard let d = await download(u) else { return nil }
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try? d.write(to: file)
            data = d
        }
        guard let data, let i = Self.thumbnail(data, pixels) else { return nil }
        memory.setObject(i, forKey: key)
        return i
    }

    /// Réessaie en cas de panne passagère, mais pas si l'image n'existe pas.
    private func download(_ url: URL) async -> Data? {
        for attempt in 0..<3 {
            if attempt > 0 { try? await Task.sleep(for: .seconds(attempt)) }
            guard let (data, response) = try? await URLSession.shared.data(for: URLRequest(url: url, timeoutInterval: 12)) else { continue }
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            // Certains sites joignent un dos de carte à leur erreur 404 : on ne garde que les vrais succès.
            if code == 200 { return Self.thumbnail(data, 16) == nil ? nil : data }
            if code < 500 && code != 429 { return nil }
        }
        return nil
    }

    /// Réduit l'image à la taille utile : les originaux de 1600 px saturaient la mémoire.
    static func thumbnail(_ data: Data, _ pixels: Int) -> UIImage? {
        guard let s = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceShouldCacheImmediately: true, kCGImageSourceThumbnailMaxPixelSize: pixels]
        return CGImageSourceCreateThumbnailAtIndex(s, 0, options as CFDictionary).map { UIImage(cgImage: $0) }
    }
}

/// Numéro de Pokédex à partir du nom chinois (noms : PokeAPI).
enum Species {
    private static let names: [String: Int] = {
        guard let u = Bundle.main.url(forResource: "especes-zh", withExtension: "json"), let d = try? Data(contentsOf: u) else { return [:] }
        return (try? JSONDecoder().decode([String: Int].self, from: d)) ?? [:]
    }()
    static func number(in name: String) -> Int? {
        names.filter { name.contains($0.key) }.max { $0.key.count < $1.key.count }?.value
    }
}

struct CardImage: View {
    let art: CardArt
    var name = ""
    var symbol = "photo"
    var large = false
    @State private var loaded: ImageLoader.Loaded?
    @State private var finished = false

    var body: some View {
        VStack(spacing: 6) {
            Group {
                if let loaded { Image(uiImage: loaded.image).resizable().scaledToFit() } else { placeholder }
            }
            .clipShape(RoundedRectangle(cornerRadius: large ? 12 : 4))
            if large, let note = loaded?.note, !note.isEmpty { Text(note).font(.caption).foregroundStyle(.secondary) }
        }
        .task(id: art) {
            let l = await ImageLoader.shared.load(art, pixels: large ? 1100 : 300)
            guard !Task.isCancelled else { return }
            loaded = l
            finished = true
        }
        .accessibilityLabel(name)
    }

    private var placeholder: some View {
        RoundedRectangle(cornerRadius: 4).fill(.quaternary)
            .aspectRatio(0.716, contentMode: .fit)
            .overlay {
                if finished {
                    VStack(spacing: 8) {
                        Image(systemName: symbol).font(large ? .largeTitle : .body)
                        if large { Text(name).font(.headline).multilineTextAlignment(.center); Text("Pas d'image disponible").font(.caption) }
                    }.foregroundStyle(.secondary).padding(4)
                } else { ProgressView() }
            }
    }
}
