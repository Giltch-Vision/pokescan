import SwiftUI

struct SignalsView: View {
    @State private var feed: SignalFeed?
    @State private var error: String?
    @State private var tab = min(2, max(0, UserDefaults.standard.integer(forKey: "liste")))

    var body: some View {
        NavigationStack {
            List {
                Picker("Type", selection: $tab) { Text("Cartes").tag(0); Text("Scellé").tag(1); Text("Chine").tag(2) }
                    .pickerStyle(.segmented).listRowBackground(Color.clear).listRowInsets(EdgeInsets())
                if let error { Label(error, systemImage: "wifi.exclamationmark").foregroundStyle(.orange) }
                if let feed {
                    let items = [feed.cards, feed.sealed, feed.chinese][tab]
                    Section {
                        ForEach(items) { s in NavigationLink(value: s) { row(s) } }
                        if items.isEmpty { Text("Rien d'intéressant aujourd'hui.").foregroundStyle(.secondary) }
                    } header: { Text("Mis à jour : \(feed.generatedAt)") } footer: { Text(feed.model.summary) }
                    if !feed.forums.isEmpty {
                        Section("On en parle sur Elite Fourum") {
                            ForEach(feed.forums) { t in
                                if let u = URL(string: t.url) {
                                    Link(destination: u) { VStack(alignment: .leading) { Text(t.title); Text("\(t.views) vues · \(t.replies) réponses").font(.caption).foregroundStyle(.secondary) } }
                                }
                            }
                        }
                    }
                } else if error == nil { ProgressView() }
            }
            .navigationTitle("À acheter")
            .navigationDestination(for: Signal.self) { SignalDetailView(signal: $0) }
            .refreshable { await load() }
            .task { await load() }
        }
    }

    private func row(_ s: Signal) -> some View {
        HStack(spacing: 12) {
            CardImage(art: CardArt(url: s.image), name: s.displayName, symbol: s.isCard ? "photo" : "shippingbox").frame(width: 46)
            VStack(alignment: .leading, spacing: 2) {
                Text(s.displayName).font(.headline).lineLimit(2)
                Text("\(s.kind) · \(s.displaySet)").font(.caption).foregroundStyle(.secondary)
                Text(s.reasons.first ?? "").font(.caption).lineLimit(2)
            }
            Spacer()
            VStack(alignment: .trailing) {
                Text(Money.eur(s.priceEUR)).monospacedDigit()
                Text("\(s.score)/100").font(.caption.bold()).foregroundStyle(s.score >= 75 ? .green : .orange)
            }
        }
    }

    private func load() async {
        do { feed = try await SignalsAPI.load(); error = nil }
        catch { self.error = "Alertes indisponibles : \(error.localizedDescription)" }
    }
}

struct SignalDetailView: View {
    let signal: Signal
    var body: some View {
        List {
            Section {
                CardImage(art: CardArt(url: signal.image), name: signal.displayName, symbol: signal.isCard ? "photo" : "shippingbox", large: true)
                    .frame(maxHeight: 280).frame(maxWidth: .infinity).listRowBackground(Color.clear)
            } footer: { if let n = signal.imageNote { Text(n).frame(maxWidth: .infinity) } }
            Section("Prix") {
                LabeledContent("Cote actuelle", value: Money.eur(signal.priceEUR))
                if let v = signal.lowEUR { LabeledContent("Offre la plus basse", value: Money.eur(v)) }
                LabeledContent("7 jours", value: Money.percent(signal.change7))
                LabeledContent("30 jours", value: Money.percent(signal.change30))
                LabeledContent("90 jours", value: Money.percent(signal.change90))
                LabeledContent("Score", value: "\(signal.score)/100")
            }
            Section("Pourquoi") { ForEach(signal.reasons, id: \.self) { Label($0, systemImage: "checkmark.circle") } }
            if !signal.risks.isEmpty { Section("Risques") { ForEach(signal.risks, id: \.self) { Label($0, systemImage: "exclamationmark.triangle") } } }
            Section("Où acheter") {
                ForEach(signal.shops, id: \.self) { s in
                    if let u = URL(string: s.url) {
                        Link(destination: u) {
                            VStack(alignment: .leading) {
                                HStack { Text(s.name); Spacer(); if let p = s.priceEUR { Text(Money.eur(p)) } }
                                if let n = s.note { Text(n).font(.caption).foregroundStyle(.secondary) }
                            }
                        }
                    }
                }
            }
            Text("Estimation statistique, pas une garantie. N'investis que ce que tu peux perdre.").font(.caption).foregroundStyle(.secondary)
        }
        .navigationTitle(signal.displayName).navigationBarTitleDisplayMode(.inline)
    }
}
