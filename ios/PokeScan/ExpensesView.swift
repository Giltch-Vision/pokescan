import SwiftUI

/// Une commande lue dans Gmail par apps-script/depenses.gs.
struct Order: Codable, Identifiable, Hashable {
    struct Item: Codable, Hashable { var name: String; var qty: Int; var price: Double? }
    var id: String
    var shop: String
    var number: String
    var date: String          // "2026-12-28"
    var total: Double
    var currency: String
    var refunded: Bool        // annulée ou remboursée : pas comptée
    var items: [Item]

    /// Une ligne par devise : les additionner n'aurait pas de sens.
    static func totals(_ orders: [Order]) -> [(currency: String, value: Double)] {
        Dictionary(grouping: orders.filter { !$0.refunded }, by: \.currency)
            .map { (currency: $0.key, value: $0.value.reduce(0) { $0 + $1.total }) }
            .sorted { $0.currency < $1.currency }
    }
    static func byMonth(_ orders: [Order]) -> [(month: String, orders: [Order])] {
        Dictionary(grouping: orders) { String($0.date.prefix(7)) }
            .map { (month: $0.key, orders: $0.value.sorted { $0.date > $1.date }) }
            .sorted { $0.month > $1.month }
    }
}

struct ExpenseFeed: Codable { var orders: [Order] }

@MainActor
final class ExpenseStore: ObservableObject {
    @Published private(set) var orders: [Order] = []
    @Published private(set) var loading = false
    @Published private(set) var error: String?
    private let demo = CommandLine.arguments.contains("-demo")
    private let file = URL.documentsDirectory.appending(path: "depenses.json")

    static var address: String { (UserDefaults.standard.string(forKey: "expensesURL") ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }

    init() {
        if demo { orders = Demo.orders }
        else if let d = try? Data(contentsOf: file), let f = try? JSONDecoder().decode(ExpenseFeed.self, from: d) { orders = f.orders }
    }

    func load() async {
        guard !demo, !loading, !Self.address.isEmpty else { return }
        guard let url = URL(string: Self.address), url.scheme == "https", url.host() == "script.google.com", url.path().hasSuffix("/exec") else {
            error = "L'adresse du script doit commencer par https://script.google.com et finir par /exec."
            return
        }
        loading = true
        defer { loading = false }
        do {
            var r = URLRequest(url: url)
            r.cachePolicy = .reloadIgnoringLocalCacheData
            let data = try await HTTP.data(r)
            guard let feed = try? JSONDecoder().decode(ExpenseFeed.self, from: data) else {
                throw AppError("Réponse illisible. Vérifie que le script est déployé avec l'accès « Tout le monde ».")
            }
            orders = feed.orders
            error = nil
            try? data.write(to: file, options: .atomic)
        } catch { self.error = "Dépenses non actualisées : \(error.localizedDescription)" }
    }
}

struct ExpensesView: View {
    @EnvironmentObject private var store: ExpenseStore
    @AppStorage("expensesURL") private var address = ""

    var body: some View {
        NavigationStack {
            List {
                if let e = store.error { Label(e, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
                if !store.orders.isEmpty {
                    Section {
                        ForEach(Order.totals(store.orders), id: \.currency) { t in
                            LabeledContent("Total dépensé", value: Money.format(t.value, t.currency)).font(.headline)
                        }
                    } footer: { Text("Frais de port compris, d'après tes mails de commande. Les achats en magasin n'y sont pas.") }
                }
                ForEach(Order.byMonth(store.orders), id: \.month) { m in
                    Section {
                        ForEach(m.orders) { row($0) }
                    } header: {
                        HStack {
                            Text(title(m.month)); Spacer()
                            Text(Order.totals(m.orders).map { Money.format($0.value, $0.currency) }.joined(separator: " + "))
                        }
                    }
                }
            }
            .overlay {
                if store.orders.isEmpty && store.error == nil {
                    if store.loading { ProgressView() }
                    else if address.isEmpty {
                        ContentUnavailableView("Dépenses non reliées", systemImage: "envelope.badge", description: Text("Dans Réglages > Dépenses, installe le script et colle son adresse."))
                    } else { ContentUnavailableView("Aucune commande trouvée", systemImage: "creditcard") }
                }
            }
            .navigationTitle("Dépenses")
            .refreshable { await store.load() }
            .task { await store.load() }
        }
    }

    private func row(_ o: Order) -> some View {
        DisclosureGroup {
            ForEach(Array(o.items.enumerated()), id: \.offset) { _, i in
                HStack(alignment: .top) {
                    Text(i.qty > 1 ? "\(i.qty) × \(i.name)" : i.name)
                    Spacer()
                    Text(Money.format(i.price, o.currency)).monospacedDigit()
                }.font(.callout)
            }
            if o.items.isEmpty { Text("Détail des articles non lu dans le mail.").font(.caption).foregroundStyle(.secondary) }
            Text("Commande \(o.number)").font(.caption).foregroundStyle(.secondary)
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(o.shop).font(.headline)
                    Text(o.refunded ? "Annulée ou remboursée, non comptée" : day(o.date)).font(.caption).foregroundStyle(o.refunded ? .orange : .secondary)
                }
                Spacer()
                Text(Money.format(o.total, o.currency)).monospacedDigit().strikethrough(o.refunded)
            }
        }
    }

    private static let french = Locale(identifier: "fr_FR")
    private func day(_ s: String) -> String {
        guard let d = try? Date(s, strategy: .iso8601.year().month().day()) else { return s }
        return d.formatted(Date.FormatStyle(locale: Self.french, timeZone: .gmt).day().month(.wide).year())
    }
    private func title(_ month: String) -> String {
        guard let d = try? Date(month + "-01", strategy: .iso8601.year().month().day()) else { return month }
        return d.formatted(Date.FormatStyle(locale: Self.french, timeZone: .gmt).month(.wide).year()).capitalized
    }
}

extension Demo {
    static let orders = [
        Order(id: "1", shop: "Boutique A", number: "1001", date: "2026-02-14", total: 96.8, currency: "CHF", refunded: false,
              items: [.init(name: "Elite Trainer Box", qty: 1, price: 59.9), .init(name: "Booster", qty: 5, price: 30)]),
        Order(id: "2", shop: "Boutique B", number: "1002", date: "2026-02-03", total: 25, currency: "CHF", refunded: true, items: []),
        Order(id: "3", shop: "Boutique C", number: "1003", date: "2026-01-20", total: 12.5, currency: "EUR", refunded: false, items: [.init(name: "Pikachu", qty: 1, price: 12.5)]),
    ]
}
