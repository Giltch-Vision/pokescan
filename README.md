# PokéScan

App iPhone personnelle : scanne une carte Pokémon (français, anglais, chinois), l'identifie, affiche ses prix et la range dans un annuaire. Un moteur gratuit sur GitHub Actions repère chaque jour les cartes et produits scellés intéressants et envoie une notification.

## Installer l'app
1. Télécharge `PokeScan.ipa` dans la dernière [release](../../releases/latest).
2. Sur PC, installe [Sideloadly](https://sideloadly.io) et la version **Apple** (pas Microsoft Store) d'iTunes.
3. Branche l'iPhone, glisse l'IPA dans Sideloadly, saisis ton identifiant Apple, clique sur Start.
4. Sur l'iPhone : Réglages > Général > VPN et gestion de l'appareil > faire confiance. Active aussi le mode développeur (Réglages > Confidentialité et sécurité).

Avec un compte Apple gratuit, l'app expire après 7 jours : refais l'étape 3 (ou active le renouvellement automatique de Sideloadly). L'annuaire est conservé tant que l'app n'est pas supprimée.

## Recevoir les notifications
Installe [ntfy](https://apps.apple.com/app/ntfy/id1625396347), touche **+** et abonne-toi au canal secret enregistré dans le secret GitHub `NTFY_TOPIC`. Quiconque connaît ce nom peut lire les alertes : ne le publie pas.

## Images et état des cartes
- Si une image manque dans la langue de la carte, l'app essaie la version anglaise ou japonaise (c'est indiqué sous l'image), puis la photo de ton scan. Les scellés chinois n'ont pas d'image : aucune source gratuite trouvée.
- Sur la fiche d'une carte, choisis son état (échelle Cardmarket, de MT à PO) ou photographie le dos : l'app mesure le blanc sur les bords et les coins. C'est une estimation : elle ne voit ni les rayures, ni les plis, ni le recto.

## Prix PSA
Crée une clé gratuite sur [PokeInvest](https://www.pokeinvest.io/data-api/free) et colle-la dans Réglages.

## Comment les alertes sont calculées
- `engine/features.py` : tendances de prix, repli depuis le plus haut, volatilité, âge du set, popularité du Pokémon, écart entre offre basse et cote.
- `engine/backtest.py` : entraîne le modèle et le teste sur des dates qu'il n'a jamais vues. Résultats dans `engine/model.json`.
- `engine/daily.py` : deux fois par jour, prix Cardmarket, discussions Elite Fourum, notes et notifications.
- Résultat du test (11 dates de mai à octobre 2026, à 84 jours, achat au prix affiché, avant frais) : 20 meilleures cartes +12,5 % en médiane contre +2,6 % pour le marché ; 20 meilleurs scellés -1,2 % contre -1,8 %. Une seule période, marché américain : à prendre avec prudence.
- Produits chinois : règle simple (ventes récentes, tendance, offre sous la cote), sans modèle.

Les prix sources changent une fois par jour : ce n'est pas du temps réel à la seconde. Ces notes sont des statistiques, pas un conseil financier.

## Sources
[TCGdex](https://tcgdex.dev), Cardmarket, [TCGCSV](https://tcgcsv.com), [PokeInvest](https://www.pokeinvest.io), [Elite Fourum](https://www.elitefourum.com), Frankfurter, [PokeAPI](https://pokeapi.co) (noms chinois). Projet sans lien avec The Pokémon Company.
