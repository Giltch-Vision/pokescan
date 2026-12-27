import Foundation
import UIKit
import Vision

/// Ce que l'on arrive à lire sur la carte, sur le téléphone, sans réseau.
struct CardText: Equatable {
    var number: String?          // "199"
    var total: Int?              // 165
    var language: CardLanguage?
    var lines: [String] = []

    static func parse(_ lines: [String]) -> CardText {
        var out = CardText(lines: lines)
        let regex = try! NSRegularExpression(pattern: #"(?<![0-9])([A-Z]{0,2}[0-9]{1,3})\s*/\s*([0-9]{2,3})(?![0-9])"#)
        // Le numéro est en bas de la carte : on part de la dernière ligne.
        for line in lines.reversed() {
            let range = NSRange(line.startIndex..., in: line)
            if let m = regex.firstMatch(in: line, range: range),
               let n = Range(m.range(at: 1), in: line), let t = Range(m.range(at: 2), in: line) {
                out.number = String(line[n])
                out.total = Int(line[t])
                break
            }
        }
        let text = " " + lines.joined(separator: " ").lowercased() + " "
        let han = text.unicodeScalars.filter { (0x4E00...0x9FFF).contains($0.value) }.count
        let kana = text.unicodeScalars.filter { (0x3040...0x30FF).contains($0.value) }.count
        let fr = ["faiblesse", "résistance", "retraite", "dresseur", "niveau", " pv", "talent", " de ", " votre ", "illus. "]
        let en = ["weakness", "resistance", "retreat", "trainer", "stage", " hp", "ability", " your ", " this ", " damage"]
        let f = fr.filter(text.contains).count, e = en.filter(text.contains).count
        if han >= 4 && kana * 4 < han { out.language = .zh }
        else if f > e { out.language = .fr }
        else if e > f { out.language = .en }
        return out
    }

    static func read(_ image: UIImage) async -> CardText {
        guard let cg = image.cgImage else { return CardText() }
        return await Task.detached(priority: .userInitiated) {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = false
            request.recognitionLanguages = ["fr-FR", "en-US", "zh-Hans", "zh-Hant"]
            try? VNImageRequestHandler(cgImage: cg, orientation: .up).perform([request])
            let found = (request.results ?? []).sorted { $0.boundingBox.midY > $1.boundingBox.midY }
            return parse(found.compactMap { $0.topCandidates(1).first?.string })
        }.value
    }
}

extension UIImage {
    /// Redresse l'orientation et réduit la taille avant l'envoi.
    func prepared(maxSide: CGFloat = 1600) -> UIImage {
        let ratio = min(1, maxSide / max(size.width, size.height))
        let target = CGSize(width: size.width * ratio, height: size.height * ratio)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: target, format: format).image { _ in
            draw(in: CGRect(origin: .zero, size: target))
        }
    }
}
