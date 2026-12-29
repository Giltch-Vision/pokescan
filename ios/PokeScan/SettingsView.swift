import SwiftUI

struct SettingsView: View {
    @AppStorage("pokeInvestKey") private var key = ""
    @AppStorage("expensesURL") private var expensesURL = ""
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    SecureField("Clé PokeInvest", text: $key).textInputAutocapitalization(.never).autocorrectionDisabled()
                    Link("Obtenir une clé gratuite", destination: URL(string: "https://www.pokeinvest.io/data-api/free")!)
                } header: { Text("Prix PSA et scan") } footer: { Text("Sans clé : 10 scans et 10 prix par jour. Avec la clé gratuite : 500 appels par mois. La clé reste sur ce téléphone.") }
                Section {
                    SecureField("Adresse du script", text: $expensesURL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    Link("Installer le script (5 min)", destination: URL(string: "https://github.com/\(AppConfig.owner)/pokescan#suivre-ses-d%C3%A9penses")!)
                } header: { Text("Dépenses") } footer: { Text("Le script tourne dans ton compte Google et lit tes mails de commande. Son adresse est secrète et reste sur ce téléphone.") }
                Section {
                    Link("Installer ntfy (App Store)", destination: URL(string: "https://apps.apple.com/app/ntfy/id1625396347")!)
                } header: { Text("Notifications push") } footer: { Text("Les alertes arrivent par l'app gratuite ntfy : ouvre-la, touche +, et abonne-toi à ton canal secret. Apple réserve les push intégrés aux comptes développeur payants.") }
                Section("Sources") {
                    Text("TCGdex, Cardmarket, TCGCSV, PokeInvest, Elite Fourum, Frankfurter (BCE), PokeAPI. App personnelle, sans lien avec The Pokémon Company.").font(.caption)
                }
            }.navigationTitle("Réglages")
        }
    }
}
