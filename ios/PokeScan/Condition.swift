import CoreImage
import CoreImage.CIFilterBuiltins
import UIKit
import Vision

/// Échelle utilisée par Cardmarket.
enum CardCondition: String, Codable, CaseIterable, Identifiable {
    case mint = "MT", nearMint = "NM", excellent = "EX", good = "GD", lightPlayed = "LP", played = "PL", poor = "PO"
    var id: String { rawValue }
    var label: String {
        switch self {
        case .mint: return "Parfait (Mint)"
        case .nearMint: return "Proche du neuf (Near Mint)"
        case .excellent: return "Excellent"
        case .good: return "Bon (Good)"
        case .lightPlayed: return "Légèrement joué"
        case .played: return "Joué"
        case .poor: return "Abîmé (Poor)"
        }
    }
    var help: String {
        switch self {
        case .mint: return "Aucun défaut, même de près."
        case .nearMint: return "Un ou deux points blancs minuscules, pas de rayure visible."
        case .excellent: return "Quelques petits points blancs sur les bords ou de fines rayures."
        case .good: return "Usure visible sur les bords et les coins, rayures nettes."
        case .lightPlayed: return "Usure marquée tout autour, carte encore solide."
        case .played: return "Forte usure, bords très blanchis."
        case .poor: return "Pli, déchirure, tache ou écriture."
        }
    }
    var isGradable: Bool { self == .mint || self == .nearMint }
}

/// Cherche la carte dans une photo et la redresse.
enum CardCrop {
    static func straighten(_ photo: UIImage, width: Int = 500, height: Int = 700) async -> UIImage? {
        guard let cg = photo.prepared().cgImage else { return nil }
        return await Task.detached(priority: .userInitiated) { () -> UIImage? in
            let request = VNDetectRectanglesRequest()
            request.minimumAspectRatio = 0.55
            request.maximumAspectRatio = 0.88
            request.minimumSize = 0.35
            request.minimumConfidence = 0.5
            request.quadratureTolerance = 20
            request.maximumObservations = 8
            try? VNImageRequestHandler(cgImage: cg, orientation: .up).perform([request])
            guard let r = (request.results ?? []).max(by: { $0.boundingBox.width * $0.boundingBox.height < $1.boundingBox.width * $1.boundingBox.height }) else { return nil }
            let w = CGFloat(cg.width), h = CGFloat(cg.height)
            let p = { (c: CGPoint) in CGPoint(x: c.x * w, y: c.y * h) }
            let f = CIFilter.perspectiveCorrection()
            f.inputImage = CIImage(cgImage: cg)
            f.topLeft = p(r.topLeft); f.topRight = p(r.topRight); f.bottomLeft = p(r.bottomLeft); f.bottomRight = p(r.bottomRight)
            guard var out = f.outputImage else { return nil }
            if out.extent.width > out.extent.height { out = out.oriented(.right) }
            guard let flat = CIContext().createCGImage(out, from: out.extent) else { return nil }
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            let size = CGSize(width: width, height: height)
            return UIGraphicsImageRenderer(size: size, format: format).image { _ in UIImage(cgImage: flat).draw(in: CGRect(origin: .zero, size: size)) }
        }.value
    }
}

/// Estime l'usure à partir du dos : le bord bleu laisse apparaître du blanc dès qu'il s'abîme.
enum WearAnalyzer {
    struct Report: Equatable {
        var wornEdge: Double      // part du bord blanchie, de 0 à 1
        var wornCorners: Int
        var condition: CardCondition {
            switch wornEdge * 100 + Double(wornCorners) * 1.2 {
            case ..<1.5: return .nearMint
            case ..<6: return .excellent
            case ..<15: return .good
            case ..<30: return .lightPlayed
            default: return .played
            }
        }
        var summary: String {
            let edge = wornEdge < 0.005 ? "Bords sans blanc visible" : "Environ \(max(1, Int((wornEdge * 100).rounded()))) % du bord blanchi"
            return edge + (wornCorners == 0 ? ", coins intacts." : ", \(wornCorners) coin\(wornCorners > 1 ? "s" : "") usé\(wornCorners > 1 ? "s" : "").")
        }
    }

    static func analyse(_ photo: UIImage) async throws -> Report {
        guard let card = await CardCrop.straighten(photo), let cg = card.cgImage else {
            throw AppError("Contour de la carte introuvable. Pose-la sur un fond sombre et uni, bien à plat.")
        }
        return try measure(cg)
    }

    /// `card` : dos de la carte, redressé et sans fond.
    static func measure(_ card: CGImage) throws -> Report {
        let w = 500, h = 700
        var px = [UInt8](repeating: 0, count: w * h * 4)
        let drawn = px.withUnsafeMutableBytes { b -> Bool in
            guard let c = CGContext(data: b.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                    space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            c.draw(card, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { throw AppError("Photo illisible.") }

        func rgb(_ x: Int, _ y: Int) -> (Double, Double, Double) {
            let i = (y * w + x) * 4
            return (Double(px[i]), Double(px[i + 1]), Double(px[i + 2]))
        }
        func light(_ c: (Double, Double, Double)) -> Double { 0.299 * c.0 + 0.587 * c.1 + 0.114 * c.2 }
        func isBlue(_ c: (Double, Double, Double)) -> Bool { c.2 > c.0 * 1.25 && c.2 > c.1 * 1.03 && c.2 > 45 }
        func isPale(_ c: (Double, Double, Double), _ ref: Double) -> Bool {
            let hi = max(c.0, c.1, c.2), lo = min(c.0, c.1, c.2)
            return light(c) > ref + 45 && hi - lo < 0.38 * hi
        }
        // Pixel à la profondeur d depuis un bord, à la position t le long de ce bord.
        func at(_ side: Int, _ d: Int, _ t: Int) -> (Double, Double, Double) {
            switch side {
            case 0: return rgb(t, d)
            case 1: return rgb(t, h - 1 - d)
            case 2: return rgb(d, t)
            default: return rgb(w - 1 - d, t)
            }
        }

        var refs: [Double] = [], blue = 0, seen = 0
        for side in 0..<4 {
            var lights: [Double] = []
            for t in 40..<((side < 2 ? w : h) - 40) {
                for d in 10..<16 {
                    let c = at(side, d, t)
                    lights.append(light(c)); seen += 1
                    if isBlue(c) { blue += 1 }
                }
            }
            lights.sort()
            refs.append(lights[lights.count / 2])
        }
        guard Double(blue) > 0.6 * Double(seen) else {
            throw AppError("Bord bleu du dos non reconnu. Photographie le dos de la carte, avec plus de lumière et sur un fond sombre.")
        }

        var worn = 0, total = 0
        for side in 0..<4 {
            let n = side < 2 ? w : h
            var here = 0
            for t in 8..<(n - 8) {
                let outer = (3..<9).filter { isPale(at(side, $0, t), refs[side]) }.count
                // Du blanc qui continue vers l'intérieur est un reflet, pas de l'usure.
                let deep = (15..<20).filter { isPale(at(side, $0, t), refs[side]) }.count
                if outer >= 2 && deep < 3 { here += 1 }
            }
            guard Double(here) < 0.6 * Double(n - 16) else {
                throw AppError("Impossible de séparer le bord du fond clair. Reprends la photo sur un fond sombre.")
            }
            worn += here
            total += n - 16
        }

        var corners = 0
        let ref = refs.sorted()[1]
        for (fx, fy) in [(false, false), (true, false), (false, true), (true, true)] {
            var pale = 0, all = 0
            for y in 0..<24 {
                for x in 0..<24 {
                    // Juste à l'intérieur de l'arrondi du coin.
                    let r = hypot(Double(24 - x), Double(24 - y))
                    guard r > 13, r < 20 else { continue }
                    all += 1
                    if isPale(rgb(fx ? w - 1 - x : x, fy ? h - 1 - y : y), ref) { pale += 1 }
                }
            }
            if Double(pale) > 0.2 * Double(all) { corners += 1 }
        }
        return Report(wornEdge: Double(worn) / Double(total), wornCorners: corners)
    }
}
