import SwiftUI

struct CardImage: View {
    let url: String?
    var body: some View {
        AsyncImage(url: url.flatMap(URL.init)) { phase in
            switch phase {
            case .success(let image): image.resizable().scaledToFit()
            case .failure: placeholder.overlay(Image(systemName: "photo").foregroundStyle(.secondary))
            default: placeholder
            }
        }
        .aspectRatio(0.716, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }
    private var placeholder: some View { RoundedRectangle(cornerRadius: 6).fill(.quaternary) }
}

struct DirectoryView: View {
    @EnvironmentObject private var store: CardStore
    @AppStorage("sort") private var sort: DirectorySort = .setNewest
    @State private var query = ""

    private var shown: [ScannedCard] {
        let q = SetResolver.normalize(query)
        return sort.apply(store.cards.filter {
            q.isEmpty || SetResolver.normalize($0.name).contains(q) || SetResolver.normalize($0.setName).contains(q)
        })
    }
    private var grouped: Bool { sort == .setNewest || sort == .setOldest }
    private var sections: [(name: String, date: String?, cards: [ScannedCard])] {
        var out: [(name: String, date: String?, cards: [ScannedCard])] = []
        for c in shown {
            if out.last?.name == c.setName { out[out.count - 1].cards.append(c) }
            else { out.append((c.setName, c.releaseDate, [c])) }
        }
        return out
    }

    var body: some View {
        NavigationStack {
            List {
                if !store.cards.isEmpty {
                    LabeledContent("\(store.cards.count) carte\(store.cards.count > 1 ? "s" : "")", value: Money.eur(store.totalEUR)).font(.headline)
                }
                if grouped {
                    ForEach(Array(sections.enumerated()), id: \.offset) { _, s in
                        Section { rows(s.cards) } header: {
                            HStack { Text(s.name); Spacer(); Text(s.date.map { String($0.prefix(4)) } ?? "") }
                        }
                    }
                } else { rows(shown) }
            }
            .overlay {
                if store.cards.isEmpty {
                    ContentUnavailableView("Aucune carte", systemImage: "camera.viewfinder", description: Text("Scanne ta première carte pour remplir l'annuaire."))
                }
            }
            .searchable(text: $query, prompt: "Nom ou set")
            .navigationTitle("Annuaire")
            .navigationDestination(for: ScannedCard.self) { CardDetailView(card: $0) }
            .toolbar {
                Menu {
                    Picker("Trier", selection: $sort) { ForEach(DirectorySort.allCases) { Text($0.rawValue).tag($0) } }
                } label: { Label("Trier", systemImage: "arrow.up.arrow.down") }
            }
        }
    }

    private func rows(_ cards: [ScannedCard]) -> some View {
        ForEach(cards) { c in
            NavigationLink(value: c) {
                HStack(spacing: 12) {
                    CardImage(url: c.imageURL).frame(width: 46)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(c.name).font(.headline)
                        Text("\(c.language.flag) \(c.number.map { "n° \($0)" } ?? "") \(c.rarity ?? "")").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(Money.eur(c.rawEUR)).monospacedDigit()
                }
            }
            .swipeActions { Button("Supprimer", role: .destructive) { store.remove(c) } }
        }
    }
}

struct CardDetailView: View {
    @EnvironmentObject private var store: CardStore
    @State var card: ScannedCard
    @State private var loading = false

    private func usd(_ v: Double?) -> String { Money.eur(v.map { $0 * store.usdToEur }) }

    var body: some View {
        List {
            Section { CardImage(url: card.imageURL).frame(maxHeight: 340).frame(maxWidth: .infinity).listRowBackground(Color.clear) }
            Section("Prix") {
                price("Sans PSA", Money.eur(card.rawEUR), card.rawLowEUR.map { "dès \(Money.eur($0)) sur Cardmarket" })
                price("PSA 9", usd(card.psa9USD), card.psa9Sales.map { "\($0) ventes" })
                price("PSA 10", usd(card.psa10USD), card.psa10Sales.map { "\($0) ventes" })
                if let t = card.weeklyTrend { price("Tendance 7 j / 30 j", Money.percent(t), nil) }
                if card.psa9USD == nil {
                    Text("Pas de prix PSA 9 reçu. Avec une clé PokeInvest gratuite (Réglages), l'app peut interroger bien plus de cartes.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Section("Identification") {
                LabeledContent("Nom", value: card.name)
                LabeledContent("Set", value: card.setName)
                if let v = card.number { LabeledContent("Numéro", value: v) }
                if let v = card.rarity { LabeledContent("Rareté", value: v) }
                LabeledContent("Langue", value: "\(card.language.flag) \(card.language.label)")
                if let v = card.releaseDate { LabeledContent("Sortie du set", value: v) }
                if let v = card.illustrator { LabeledContent("Illustration", value: v) }
                if let v = card.psaPopulation { LabeledContent("Exemplaires gradés PSA", value: v.formatted()) }
            }
            Section("Acheter") {
                ForEach(Shops.links(for: card), id: \.self) { s in
                    if let u = URL(string: s.url) { Link(destination: u) { Label(s.name, systemImage: "cart") } }
                }
            }
            Section {
                Text("Prix sans PSA : tendance Cardmarket, toutes langues confondues. Prix gradés : ventes réelles, surtout de cartes anglaises, converties en euros. Prices by PokeInvest. Mis à jour le \(card.updatedAt.formatted(date: .numeric, time: .shortened)).")
                    .font(.caption).foregroundStyle(.secondary)
                Link("PokeInvest", destination: URL(string: "https://www.pokeinvest.io")!).font(.caption)
            }
        }
        .navigationTitle(card.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            Button { Task { await refresh() } } label: {
                if loading { ProgressView() } else { Label("Actualiser", systemImage: "arrow.clockwise") }
            }.disabled(loading)
        }
        .refreshable { await refresh() }
    }

    private func price(_ label: String, _ value: String, _ detail: String?) -> some View {
        HStack {
            VStack(alignment: .leading) {
                Text(label)
                if let detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
            }
            Spacer()
            Text(value).font(.title3.bold()).monospacedDigit()
        }
    }

    private func refresh() async {
        loading = true
        var c = card
        await ScanService.shared.refresh(&c)
        card = c
        store.update(c)
        loading = false
    }
}

enum Shops {
    static func links(for card: ScannedCard) -> [ShopLink] {
        let q = "\(card.name) \(card.number ?? "") \(card.setName)"
        let e = q.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
        let n = card.name.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
        return [
            ShopLink(name: "Cardmarket", url: "https://www.cardmarket.com/fr/Pokemon/Products/Search?searchString=\(n)"),
            ShopLink(name: "eBay (annonces)", url: "https://www.ebay.fr/sch/i.html?_nkw=\(e)"),
            ShopLink(name: "eBay (ventes réussies)", url: "https://www.ebay.fr/sch/i.html?_nkw=\(e)&LH_Sold=1&LH_Complete=1"),
        ]
    }
}
