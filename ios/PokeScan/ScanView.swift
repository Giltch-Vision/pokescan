import PhotosUI
import SwiftUI

struct ScanView: View {
    @EnvironmentObject private var store: CardStore
    @State private var camera = false
    @State private var picked: PhotosPickerItem?
    @State private var photo: UIImage?
    @State private var scanned: UIImage?
    @State private var result: ScanResult?
    @State private var language: CardLanguage = .fr
    @State private var busy = false
    @State private var message: String?
    @State private var added: ScannedCard?
    @State private var query = ""

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if UIImagePickerController.isSourceTypeAvailable(.camera) {
                        Button { camera = true } label: { Label("Photographier une carte", systemImage: "camera.fill").font(.headline) }
                    }
                    PhotosPicker(selection: $picked, matching: .images) { Label("Choisir une photo", systemImage: "photo") }
                } footer: { Text("Carte à plat, bien éclairée, cadrée au plus près. La photo est envoyée à PokeInvest pour l'identification.") }

                Section("Ou chercher par nom") {
                    TextField("Dracaufeu, Pikachu…", text: $query).submitLabel(.search).autocorrectionDisabled().onSubmit { Task { await search() } }
                    Picker("Langue de la carte", selection: $language) { ForEach(CardLanguage.allCases) { Text("\($0.flag) \($0.label)").tag($0) } }
                }

                if busy { Section { HStack { ProgressView(); Text("Recherche…").padding(.leading, 8) } } }
                if let message { Section { Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) } }
                if let added = added.flatMap({ a in store.cards.first { $0.id == a.id } }) {
                    Section("Ajoutée à l'annuaire") {
                        NavigationLink { CardDetailView(card: added) } label: {
                            HStack { CardImage(art: store.art(added), name: added.name).frame(width: 56)
                                VStack(alignment: .leading) { Text(added.name).font(.headline); Text(added.setName).foregroundStyle(.secondary); Text(Money.eur(added.rawEUR)).bold(); Text("Touche pour noter son état").font(.caption).foregroundStyle(.secondary) } }
                        }
                    }
                }
                if let result {
                    Section("Quelle est ta carte ?") {
                        ForEach(result.candidates) { c in
                            Button { Task { await choose(c) } } label: {
                                HStack(spacing: 12) {
                                    CardImage(art: c.art(language), name: c.name).frame(width: 56)
                                    VStack(alignment: .leading) {
                                        Text(c.name).font(.headline)
                                        Text("\(c.setName)\(c.number.map { " · n° \($0)" } ?? "")").font(.caption).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Image(systemName: "plus.circle.fill").font(.title2).foregroundStyle(.tint)
                                }
                            }.buttonStyle(.plain).disabled(busy)
                        }
                    }
                }
            }
            .navigationTitle("Scanner")
            .fullScreenCover(isPresented: $camera) { CameraPicker { photo = $0 }.ignoresSafeArea() }
            .onChange(of: picked) { _, item in
                guard let item else { return }
                Task {
                    if let d = try? await item.loadTransferable(type: Data.self), let i = UIImage(data: d) { photo = i }
                    else { message = "Impossible de lire cette photo." }
                    picked = nil
                }
            }
            .onChange(of: photo) { _, p in if let p { Task { await scan(p) } } }
        }
    }

    private func scan(_ image: UIImage) async {
        begin()
        do {
            let r = try await ScanService.shared.scan(image)
            language = r.language
            message = r.notice
            result = r
            scanned = image
        } catch { message = error.localizedDescription }
        busy = false
        photo = nil
    }

    private func search() async {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return }
        begin()
        do {
            let c = try await ScanService.shared.search(q, language)
            if c.isEmpty { message = "Aucune carte trouvée pour « \(q) »." } else { result = ScanResult(candidates: c, language: language) }
        } catch { message = error.localizedDescription }
        busy = false
    }

    private func choose(_ c: Candidate) async {
        busy = true
        message = nil
        do {
            let card = try await ScanService.shared.resolve(c, language)
            if let scanned {
                let crop = await CardCrop.straighten(scanned)
                store.savePhoto(crop ?? scanned.prepared(maxSide: 900), for: card)
            }
            store.add(card)
            added = card
            result = nil
        } catch { message = error.localizedDescription }
        busy = false
    }

    private func begin() { busy = true; message = nil; result = nil; added = nil; scanned = nil }
}

struct CameraPicker: UIViewControllerRepresentable {
    var onImage: (UIImage) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let c = UIImagePickerController()
        c.sourceType = .camera
        c.delegate = context.coordinator
        return c
    }
    func updateUIViewController(_ c: UIImagePickerController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let parent: CameraPicker
        init(_ p: CameraPicker) { parent = p }
        func imagePickerController(_ p: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            if let i = info[.originalImage] as? UIImage { parent.onImage(i) }
            parent.dismiss()
        }
        func imagePickerControllerDidCancel(_ p: UIImagePickerController) { parent.dismiss() }
    }
}
