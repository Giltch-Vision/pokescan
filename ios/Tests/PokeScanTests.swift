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
