import PhotosUI
import SwiftUI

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
                    priceStatus.font(.caption).foregroundStyle(.secondary)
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
            .refreshable { await store.refreshPrices(force: true) }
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

    @ViewBuilder private var priceStatus: some View {
        let old = store.cards.filter { !Calendar.current.isDateInToday($0.updatedAt) }.count
        if store.refreshing { HStack { ProgressView(); Text("Mise à jour des prix…").padding(.leading, 8) } }
        else if old == 0 { Text("Prix vérifiés aujourd'hui") }
        else { Text("\(old) carte\(old > 1 ? "s" : "") sans prix du jour. Tire vers le bas pour réessayer.") }
    }

    private func rows(_ cards: [ScannedCard]) -> some View {
        ForEach(cards) { c in
            NavigationLink(value: c) {
                HStack(spacing: 12) {
                    CardImage(art: store.art(c), name: c.name).frame(width: 46)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(c.name).font(.headline)
                        Text("\(c.language.flag) \(c.number.map { "n° \($0)" } ?? "") \(c.rarity ?? "")").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(Money.eur(c.rawEUR)).monospacedDigit()
                        if let e = c.condition { Text(e.rawValue).font(.caption.bold()).foregroundStyle(e.isGradable ? .green : .orange) }
                    }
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
    @State private var camera = false
    @State private var picked: PhotosPickerItem?
    @State private var back: UIImage?
    @State private var analysing = false
    @State private var problem: String?

    private func usd(_ v: Double?) -> String { Money.eur(v.map { $0 * store.usdToEur }) }

    var body: some View {
        List {
            Section { CardImage(art: store.art(card), name: card.name, large: true).frame(maxHeight: 360).frame(maxWidth: .infinity).listRowBackground(Color.clear) }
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
            conditionSection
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
        .onChange(of: store.cards) { _, all in
            if !loading, let c = all.first(where: { $0.id == card.id }) { card = c }
        }
        .fullScreenCover(isPresented: $camera) { CameraPicker { back = $0 }.ignoresSafeArea() }
        .onChange(of: picked) { _, item in
            guard let item else { return }
            Task {
                if let d = try? await item.loadTransferable(type: Data.self), let i = UIImage(data: d) { back = i }
                else { problem = "Impossible de lire cette photo." }
                picked = nil
            }
        }
        .onChange(of: back) { _, photo in if let photo { Task { await analyse(photo) } } }
    }

    private var conditionSection: some View {
        Section {
            Picker("État", selection: Binding(get: { card.condition }, set: { setCondition($0, note: nil) })) {
                Text("Non renseigné").tag(CardCondition?.none)
                ForEach(CardCondition.allCases) { Text("\($0.rawValue) · \($0.label)").tag(CardCondition?.some($0)) }
            }
            if let c = card.condition {
                Text(card.conditionNote.map { "Analyse du dos : \($0)" } ?? c.help).font(.caption).foregroundStyle(.secondary)
                if !c.isGradable {
                    Label("Dans cet état, une note PSA 9 ou 10 est peu probable et la carte vaut en général moins que la cote.", systemImage: "info.circle")
                        .font(.caption).foregroundStyle(.orange)
                }
            }
            if UIImagePickerController.isSourceTypeAvailable(.camera) {
                Button { camera = true } label: { Label("Analyser : photographier le dos", systemImage: "camera") }.disabled(analysing)
            }
            PhotosPicker(selection: $picked, matching: .images) { Label("Analyser une photo du dos", systemImage: "photo") }.disabled(analysing)
            if analysing { HStack { ProgressView(); Text("Analyse…").padding(.leading, 8) } }
            if let problem { Label(problem, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.orange) }
        } header: { Text("État de la carte") } footer: {
            Text("L'analyse mesure le blanc sur les bords et les coins du dos, sur ton téléphone. Pose la carte sans pochette sur un fond uni, ni bleu ni violet. Elle ne voit ni les rayures, ni les plis, ni le recto : vérifie et corrige à la main.")
        }
    }

    private func setCondition(_ c: CardCondition?, note: String?) {
        card.condition = c
        card.conditionNote = note
        store.update(card)
    }

    private func analyse(_ photo: UIImage) async {
        analysing = true
        problem = nil
        do {
            let r = try await WearAnalyzer.analyse(photo)
            setCondition(r.condition, note: r.summary)
        } catch { problem = error.localizedDescription }
        analysing = false
        back = nil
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
        // L'état a pu être changé pendant le chargement des prix.
        c.condition = card.condition
        c.conditionNote = card.conditionNote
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
