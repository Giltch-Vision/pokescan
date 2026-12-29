import XCTest
@testable import PokeScan

final class PokeScanTests: XCTestCase {
    func testReadsNumberAndLanguage() {
        let fr = CardText.parse(["Dracaufeu-ex 330 PV", "Vortex Explosif 330", "faiblesse x2 résistance retraite", "Illus. miki kudo", "G MEW FR 199/165"])
        XCTAssertEqual(fr.number, "199"); XCTAssertEqual(fr.total, 165); XCTAssertEqual(fr.language, .fr)
        XCTAssertEqual(CardText.parse(["Charizard ex HP 330", "weakness resistance retreat"]).language, .en)
        XCTAssertEqual(CardText.parse(["叶伊布 基础宝可梦", "弱点 抵抗力 撤退"]).language, .zh)
        XCTAssertNil(CardText.parse(["ピカチュウ たねポケモン", "弱点 抵抗力 にげる"]).language)
    }

    func testNumbers() {
        XCTAssertTrue(TCGdex.sameNumber("001", "1")); XCTAssertTrue(TCGdex.sameNumber("TG05", "TG5"))
        XCTAssertFalse(TCGdex.sameNumber("TG05", "5")); XCTAssertFalse(TCGdex.sameNumber("199", "99"))
    }

    func testPocketFilter() {
        for id in ["A1", "A2a", "B2a", "P-A", "B2a-012"] { XCTAssertTrue(TCGdex.isPocket(id), id) }
        for id in ["base1", "sv03.5", "me06", "30th", "bw1"] { XCTAssertFalse(TCGdex.isPocket(id), id) }
    }

    func testSetResolver() {
        for (a, b) in [("sv3pt5", "sv03.5"), ("me5", "me05"), ("rsv10pt5", "sv10.5w"), ("sv10", "sv10"), ("swsh1", "swsh1"), ("svp", "svp"), ("base1", "base1"), ("me2pt5", "me02.5")] {
            XCTAssertEqual(SetResolver.tcgdexId(fromPokemonTCG: a), b)
        }
        let sets = [("sv03.5", "151"), ("me05", "Pitch Black"), ("sv01", "Scarlet & Violet")].map { TCGdex.SetBrief(id: $0.0, name: $0.1) }
        XCTAssertEqual(SetResolver.match(name: "Scarlet & Violet 151", pokemonTCG: nil, in: sets)?.id, "sv03.5")
        XCTAssertEqual(SetResolver.match(name: "Pitch Black", pokemonTCG: nil, in: sets)?.id, "me05")
        XCTAssertNil(SetResolver.match(name: "Inconnu", pokemonTCG: nil, in: sets))
        XCTAssertEqual(SetResolver.chineseCode("Chinese Gem Pack 3"), "CBB3C")
        XCTAssertEqual(SetResolver.chineseCode("Chinese Gem Pack"), "CBB1C")
        XCTAssertEqual(SetResolver.chineseCode("Chinese CSV9.5C"), "CSV9.5C")
    }

    func testDefaultSortIsNewestSetFirst() {
        func c(_ n: String, _ s: String, _ d: String?, _ num: String) -> ScannedCard { ScannedCard(name: n, setName: s, releaseDate: d, number: num, language: .fr) }
        let cards = [c("a", "151", "2023-09-22", "199"), c("b", "?", nil, "1"), c("c", "Règne Delta", "2026-11-06", "10"), c("d", "Règne Delta", "2026-11-06", "2")]
        XCTAssertEqual(DirectorySort.setNewest.apply(cards).map(\.name), ["d", "c", "a", "b"])
        XCTAssertEqual(DirectorySort.setOldest.apply(cards).map(\.name), ["a", "d", "c", "b"])
    }

    func testGradedPrices() throws {
        let json = #"{"graded":[{"grader":"PSA","grade":"PSA 10","median_usd":1100.5,"sales":40},{"grader":"CGC","grade":"9","median_usd":1},{"grader":"PSA","grade":"9","median_usd":310,"sales":12}],"ungraded":{"median_usd":285},"population":{"psa_total":108741}}"#
        let p = try JSONDecoder().decode(PokeInvest.Prices.self, from: Data(json.utf8))
        XCTAssertEqual(p.psa("10")?.median_usd, 1100.5); XCTAssertEqual(p.psa("9")?.median_usd, 310)
    }

    @MainActor func testStoreSavesAndReloads() {
        let f = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).json")
        CardStore(file: f).add(ScannedCard(name: "Pikachu", setName: "Base", language: .fr))
        XCTAssertEqual(CardStore(file: f).cards.map(\.name), ["Pikachu"])
    }

    // MARK: Prix du jour et dépenses

    @MainActor func testDailyPlan() {
        let old = Date(timeIntervalSinceNow: -3 * 86400)
        func c(_ n: String, id: String?, pi: String?, updated: Date, graded: Date? = nil) -> ScannedCard {
            ScannedCard(name: n, setName: "s", language: .fr, cardId: id, pokeInvestId: pi, updatedAt: updated, gradedAt: graded)
        }
        let cards = [c("à jour", id: "a", pi: nil, updated: Date()), c("vieille", id: "b", pi: nil, updated: old),
                     c("chinoise", id: nil, pi: "p1", updated: old, graded: old), c("chinoise faite", id: nil, pi: "p2", updated: Date(), graded: Date())]
        func names(_ force: Bool, _ n: Int) -> Set<String> {
            Set(CardStore.plan(cards, force: force, gradedPerDay: n).compactMap { p in cards.first { $0.id == p.id }?.name })
        }
        XCTAssertEqual(names(false, 2), ["vieille", "chinoise"])
        XCTAssertEqual(names(false, 1), ["vieille"], "le quota du jour est déjà utilisé")
        XCTAssertEqual(names(true, 1), ["vieille", "à jour"])
    }

    @MainActor func testPriceRefreshKeepsCondition() {
        let s = CardStore(file: FileManager.default.temporaryDirectory.appending(path: "\(UUID()).json"))
        var c = ScannedCard(name: "Pikachu", setName: "Base", language: .fr, rawEUR: 1)
        s.add(c)
        var edited = c; edited.condition = .good; s.update(edited)
        c.rawEUR = 2; s.applyPrices(c)
        XCTAssertEqual(s.cards[0].rawEUR, 2); XCTAssertEqual(s.cards[0].condition, .good)
        s.remove(c); s.applyPrices(c)
        XCTAssertTrue(s.cards.isEmpty)
    }

    func testExpenses() throws {
        let json = #"{"orders":[{"id":"a#1","shop":"a","number":"1","date":"2026-01-04","total":21.4,"currency":"CHF","refunded":false,"items":[{"name":"Pikachu","qty":1,"price":null}]},{"id":"b#2","shop":"b","number":"2","date":"2025-12-04","total":10,"currency":"EUR","refunded":false,"items":[]},{"id":"b#3","shop":"b","number":"3","date":"2025-12-05","total":99,"currency":"CHF","refunded":true,"items":[]}]}"#
        let orders = try JSONDecoder().decode(ExpenseFeed.self, from: Data(json.utf8)).orders
        XCTAssertEqual(Order.totals(orders).map(\.currency), ["CHF", "EUR"])
        XCTAssertEqual(Order.totals(orders).map(\.value), [21.4, 10])
        XCTAssertEqual(Order.byMonth(orders).map(\.month), ["2026-01", "2025-12"])
    }

    // MARK: Images

    func testImageFallbacks() {
        let fr = ImageLoader.direct(CardArt(url: "https://assets.tcgdex.net/fr/me/me05/001/high.jpg", productId: 42), small: true).map(\.url)
        XCTAssertEqual(fr, ["https://assets.tcgdex.net/fr/me/me05/001/low.jpg", "https://assets.tcgdex.net/fr/me/me05/001/high.jpg",
                            "https://assets.tcgdex.net/en/me/me05/001/high.jpg", "https://tcgplayer-cdn.tcgplayer.com/product/42_in_1000x1000.jpg"])
        XCTAssertEqual(ImageLoader.direct(CardArt(url: "https://x/1600.jpg", language: .zh), small: true).map(\.url), ["https://x/240.jpg", "https://x/1600.jpg"])
        XCTAssertTrue(ImageLoader.direct(CardArt(), small: false).isEmpty)
    }

    func testChineseSpecies() {
        XCTAssertEqual(Species.number(in: "伽勒爾 小火馬"), 77); XCTAssertEqual(Species.number(in: "皮卡丘V"), 25)
        XCTAssertNil(Species.number(in: "等級球"))
    }

    func testLiveImagesWithoutOfficialPicture() async {
        // Japon (même numéro), anglais (même illustrateur), TCGplayer, pokemontcg.io
        for (id, lang, note) in [("S9-033", CardLanguage.zh, ImageLoader.japanese), ("SC1D-023", .zh, ImageLoader.english), ("mep-053", .fr, ImageLoader.english), ("sm7.5-23", .fr, ImageLoader.english)] {
            let l = await ImageLoader.shared.load(CardArt(cardId: id, language: lang), pixels: 300)
            XCTAssertNotNil(l, id); XCTAssertEqual(l?.note, note, id)
        }
    }

    func testMissingImageUsesPhotoNotCardBack() async throws {
        // Ce site répond 404 avec l'image d'un dos de carte : elle ne doit pas être affichée.
        let bad = "https://images.pokemontcg.io/me5/1_hires.png"
        let none = await ImageLoader.shared.load(CardArt(url: bad), pixels: 300)
        XCTAssertNil(none)
        let f = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).jpg")
        try XCTUnwrap(cardBack().jpegData(compressionQuality: 0.9)).write(to: f)
        let l = await ImageLoader.shared.load(CardArt(url: bad, photo: f), pixels: 300)
        XCTAssertEqual(l?.note, "Ta photo")
    }

    // MARK: État

    func testOldDirectoryStillOpens() throws {
        let old = #"[{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","name":"Pikachu","setName":"Base","language":"fr","scannedAt":0,"updatedAt":0}]"#
        XCTAssertNil(try JSONDecoder().decode([ScannedCard].self, from: Data(old.utf8))[0].condition)
    }

    /// Dos simplifié : bord bleu, centre plus clair, `chips` éclats blancs et `corners` coins usés.
    private func cardBack(chips: Int = 0, corners: Int = 0, border: UIColor = UIColor(red: 0.1, green: 0.14, blue: 0.33, alpha: 1), ball: Bool = true) -> UIImage {
        let format = UIGraphicsImageRendererFormat(); format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: 500, height: 700), format: format).image { c in
            border.setFill(); c.fill(CGRect(x: 0, y: 0, width: 500, height: 700))
            UIColor(red: 0.45, green: 0.55, blue: 0.75, alpha: 1).setFill(); c.fill(CGRect(x: 22, y: 22, width: 456, height: 656))
            if ball { UIColor(red: 0.85, green: 0.25, blue: 0.1, alpha: 1).setFill(); c.fill(CGRect(x: 150, y: 230, width: 210, height: 110)) }
            UIColor(white: 0.92, alpha: 1).setFill()
            for i in 0..<chips { c.fill(CGRect(x: i % 2 == 0 ? 0 : 490, y: 60 + CGFloat(i) * 25, width: 10, height: 14)) }
            for i in 0..<corners { c.cgContext.fillEllipse(in: CGRect(x: (i % 2 == 0 ? 0 : 500) - 24, y: (i < 2 ? 0 : 700) - 24, width: 48, height: 48)) }
        }
    }

    /// Pose la carte sur un fond, éventuellement inclinée.
    private func photo(_ card: UIImage, on background: UIColor, size: CGSize, card c: CGSize, angle: CGFloat = 0) -> UIImage {
        let format = UIGraphicsImageRendererFormat(); format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { x in
            background.setFill(); x.fill(CGRect(origin: .zero, size: size))
            x.cgContext.translateBy(x: size.width / 2, y: size.height / 2); x.cgContext.rotate(by: angle)
            card.draw(in: CGRect(x: -c.width / 2, y: -c.height / 2, width: c.width, height: c.height))
        }
    }

    func testWearGrowsWithDamage() throws {
        func grade(_ i: UIImage, _ bg: UIColor = .darkGray) throws -> WearAnalyzer.Report {
            try WearAnalyzer.measure(XCTUnwrap(photo(i, on: bg, size: CGSize(width: 500, height: 700), card: CGSize(width: 480, height: 680)).cgImage))
        }
        for bg in [UIColor.darkGray, .white, .brown] {
            XCTAssertEqual(try grade(cardBack(), bg), WearAnalyzer.Report(wornEdge: 0, wornCorners: 0))
            XCTAssertEqual(try grade(cardBack(chips: 4), bg).condition, .excellent)
            XCTAssertEqual(try grade(cardBack(corners: 4), bg).wornCorners, 4)
            XCTAssertEqual(try grade(cardBack(chips: 14, corners: 2), bg).condition, .good)
        }
        XCTAssertEqual(WearAnalyzer.Report(wornEdge: 0, wornCorners: 0).condition, .nearMint)
        XCTAssertThrowsError(try grade(cardBack(ball: false)), "un recto bleu n'est pas un dos")
        XCTAssertThrowsError(try grade(cardBack(border: .yellow, ball: false)))
        XCTAssertThrowsError(try grade(cardBack(), .blue))
    }

    func testWearOnTiltedPhoto() async throws {
        for bg in [UIColor(white: 0.45, alpha: 1), .white, .brown] {
            func analyse(_ i: UIImage) async throws -> WearAnalyzer.Report {
                try await WearAnalyzer.analyse(photo(i, on: bg, size: CGSize(width: 900, height: 1200), card: CGSize(width: 650, height: 910), angle: 0.07))
            }
            for (card, expected) in [(cardBack(), CardCondition.nearMint), (cardBack(chips: 14, corners: 2), .good)] {
                do { let r = try await analyse(card); XCTAssertEqual(r.condition, expected, "\(bg) \(r)") }
                catch { XCTFail("\(bg) \(expected) : \(error.localizedDescription)") }
            }
        }
    }

    @MainActor func testPhotoDeletedWithCard() {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let s = CardStore(file: dir.appending(path: "a.json")), c = ScannedCard(name: "Pikachu", setName: "Base", language: .zh)
        s.add(c); s.savePhoto(cardBack(), for: c)
        let photo = s.art(c).photo
        XCTAssertNotNil(photo)
        s.remove(c)
        XCTAssertFalse(FileManager.default.fileExists(atPath: photo?.path ?? ""))
    }

    // Tests en direct : vérifient que les services répondent encore au bon format.
    @MainActor func testLiveResolveFrenchCard() async throws {
        let m = PokeInvest.Match(id: "pi_45353", name: "Charizard ex #199", set: "Scarlet & Violet 151", image: "https://images.pokemontcg.io/sv3pt5/199_hires.png")
        let c = Candidate(id: m.id, name: m.cleanName, setName: m.set!, number: m.number, certain: true, match: m)
        let card = try await ScanService.shared.resolve(c, .fr)
        XCTAssertEqual(card.name, "Dracaufeu-ex"); XCTAssertEqual(card.setName, "151")
        XCTAssertEqual(card.releaseDate, "2023-09-22"); XCTAssertGreaterThan(card.rawEUR ?? 0, 10)
    }

    @MainActor func testLiveNewSet() async throws {
        let m = PokeInvest.Match(id: "pi_97868", name: "Mega Rayquaza ex #141", set: "Delta Reign")
        let c = Candidate(id: m.id, name: m.cleanName, setName: m.set!, number: m.number, certain: true, match: m)
        let card = try await ScanService.shared.resolve(c, .fr)
        XCTAssertEqual(card.setName, "Règne Delta"); XCTAssertEqual(card.releaseDate, "2026-11-06")
    }
}
