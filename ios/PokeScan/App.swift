import BackgroundTasks
import SwiftUI

@main
struct PokeScanApp: App {
    @StateObject private var store: CardStore
    @StateObject private var expenses = ExpenseStore()
    @Environment(\.scenePhase) private var phase
    private static let priceTask = "com.pokescan.prix"   // aussi dans project.yml

    init() {
        // Mode démo pour les captures d'écran automatiques : aucune donnée réelle touchée.
        let demo = CommandLine.arguments.contains("-demo")
        let s = demo ? CardStore(file: FileManager.default.temporaryDirectory.appending(path: "demo-\(UUID()).json")) : CardStore()
        if demo { Demo.cards.forEach(s.add) }
        _store = StateObject(wrappedValue: s)
    }

    var body: some Scene {
        let store = self.store
        return WindowGroup {
            Group {
                // "-demo -fiche 2" ouvre directement une fiche, pour les captures d'écran.
                if CommandLine.arguments.contains("-fiche"), let c = store.cards.dropFirst(UserDefaults.standard.integer(forKey: "fiche")).first {
                    NavigationStack { CardDetailView(card: c) }
                } else { RootView() }
            }
                .environmentObject(store)
                .environmentObject(expenses)
                .tint(.red)
                .task { store.usdToEur = await ScanService.shared.usdToEur() }
        }
        .onChange(of: phase, initial: true) { _, p in
            if p == .active {
                Task { await store.refreshPrices() }
                Task { await expenses.load() }
            } else if p == .background { Self.scheduleRefresh() }
        }
        .backgroundTask(.appRefresh(Self.priceTask)) {
            await Self.scheduleRefresh()
            await store.refreshPrices()
        }
    }

    /// iOS choisit l'heure réelle, et peut sauter des jours si l'app est peu utilisée.
    @MainActor private static func scheduleRefresh() {
        let r = BGAppRefreshTaskRequest(identifier: priceTask)
        r.earliestBeginDate = Date(timeIntervalSinceNow: 6 * 3600)
        try? BGTaskScheduler.shared.submit(r)
    }
}

struct RootView: View {
    @State private var tab = UserDefaults.standard.string(forKey: "tab") ?? "annuaire"
    var body: some View {
        TabView(selection: $tab) {
            DirectoryView().tabItem { Label("Annuaire", systemImage: "books.vertical.fill") }.tag("annuaire")
            ScanView().tabItem { Label("Scanner", systemImage: "camera.viewfinder") }.tag("scan")
            SignalsView().tabItem { Label("Alertes", systemImage: "bell.badge.fill") }.tag("alertes")
            ExpensesView().tabItem { Label("Dépenses", systemImage: "creditcard.fill") }.tag("depenses")
            SettingsView().tabItem { Label("Réglages", systemImage: "gearshape.fill") }.tag("reglages")
        }
    }
}

enum Demo {
    static let cards: [ScannedCard] = [
        ScannedCard(name: "Dracaufeu-ex", setName: "151", setId: "sv03.5", releaseDate: "2023-09-22", number: "199",
                    rarity: "Illustration spéciale rare", illustrator: "miki kudo", language: .fr,
                    imageURL: "https://assets.tcgdex.net/fr/sv/sv03.5/199/high.jpg", cardId: "sv03.5-199",
                    rawEUR: 327.72, rawLowEUR: 198, avg7EUR: 356.27, avg30EUR: 321.26, psa9USD: 310, psa10USD: 1099.99, psaPopulation: 108741),
        ScannedCard(name: "Scarhino", setName: "Règne Delta", setId: "me06", releaseDate: "2026-11-06", number: "001",
                    rarity: "Commune", language: .fr, imageURL: "https://assets.tcgdex.net/fr/me/me06/001/high.jpg",
                    cardId: "me06-001", rawEUR: 0.02, rawLowEUR: 0.02, avg7EUR: 0.03, avg30EUR: 0.03),
        ScannedCard(name: "Tropius", setName: "Nuit Noire", setId: "me05", releaseDate: "2026-07-17", number: "001",
                    language: .fr, imageURL: "https://assets.tcgdex.net/fr/me/me05/001/high.jpg", cardId: "me05-001", rawEUR: 0.05, condition: .nearMint),
        // Cartes sans image dans leur langue : vérifient les secours.
        ScannedCard(name: "凍原熊", setName: "星星誕生", setId: "S9", releaseDate: "2022-01-14", number: "033", language: .zh, cardId: "S9-033", rawEUR: 1, condition: .good),
        ScannedCard(name: "爆焰龜獸", setName: "劍&盾", setId: "SC1D", releaseDate: "2019-12-06", number: "023", language: .zh, cardId: "SC1D-023", rawEUR: 1),
        ScannedCard(name: "Promo", setName: "MEP Black Star Promos", setId: "mep", releaseDate: "2025-09-26", number: "053", language: .fr, cardId: "mep-053", rawEUR: 1),
    ]
}
