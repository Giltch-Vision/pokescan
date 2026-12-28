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
    /// `margin` garde un peu de fond autour de la carte (0,02 = 2 % de chaque côté).
    static func straighten(_ photo: UIImage, margin: CGFloat = 0, width: Int = 500, height: Int = 700) async -> UIImage? {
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
            let corners = [r.topLeft, r.topRight, r.bottomLeft, r.bottomRight]
            let middle = CGPoint(x: corners.map(\.x).reduce(0, +) / 4, y: corners.map(\.y).reduce(0, +) / 4)
            let zoom = 1 + 2 * margin
            let p = { (c: CGPoint) in CGPoint(x: (middle.x + (c.x - middle.x) * zoom) * w, y: (middle.y + (c.y - middle.y) * zoom) * h) }
            return flatten(cg, p(r.topLeft), p(r.topRight), p(r.bottomLeft), p(r.bottomRight), width, height)
        }.value
    }

    /// Redresse la zone délimitée par 4 coins (origine en bas à gauche).
    static func flatten(_ cg: CGImage, _ tl: CGPoint, _ tr: CGPoint, _ bl: CGPoint, _ br: CGPoint, _ width: Int, _ height: Int) -> UIImage? {
        let f = CIFilter.perspectiveCorrection()
        f.inputImage = CIImage(cgImage: cg)
        f.topLeft = tl; f.topRight = tr; f.bottomLeft = bl; f.bottomRight = br
        guard var out = f.outputImage else { return nil }
        if out.extent.width > out.extent.height { out = out.oriented(.right) }
        guard let flat = CIContext().createCGImage(out, from: out.extent) else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let size = CGSize(width: width, height: height)
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in UIImage(cgImage: flat).draw(in: CGRect(origin: .zero, size: size)) }
    }
}

/// Pixels bleus d'un dos de carte, et position de ses 4 bords.
private struct BlueMap {
    struct Edge {
        var slope: Double, start: Double
        var positions: [Int], first: [Int]
        func depth(_ t: Double) -> Double { slope * t + start }
    }
    let w: Int, h: Int
    private var blue: [Bool]
    private var red: [Bool]

    init?(_ image: CGImage) {
        w = image.width; h = image.height
        let w = self.w, h = self.h
        var px = [UInt8](repeating: 0, count: w * h * 4)
        let drawn = px.withUnsafeMutableBytes { b -> Bool in
            guard let c = CGContext(data: b.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                    space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            c.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { return nil }
        blue = (0..<(w * h)).map { i in
            let r = Double(px[i * 4]), g = Double(px[i * 4 + 1]), b = Double(px[i * 4 + 2])
            return b > r * 1.25 && b > g * 1.03 && b > 28
        }
        red = (0..<(w * h)).map { i in
            let r = Double(px[i * 4]), g = Double(px[i * 4 + 1]), b = Double(px[i * 4 + 2])
            return r > g * 1.5 && r > b * 1.4
        }
    }

    /// Un recto bleu n'est pas un dos : on cherche la moitié rouge de la Poké Ball, à l'endroit ou à l'envers.
    var hasPokeBall: Bool {
        func share(_ x: ClosedRange<Double>, _ y: ClosedRange<Double>) -> Double {
            var found = 0, all = 0
            for j in Int(y.lowerBound * Double(h))..<Int(y.upperBound * Double(h)) {
                for i in Int(x.lowerBound * Double(w))..<Int(x.upperBound * Double(w)) { all += 1; if red[j * w + i] { found += 1 } }
            }
            return Double(found) / Double(max(1, all))
        }
        return max(share(0.48...0.66, 0.36...0.44), share(0.34...0.52, 0.56...0.64)) > 0.5
    }

    func isBlue(_ x: Int, _ y: Int) -> Bool { x >= 0 && y >= 0 && x < w && y < h && blue[y * w + x] }

    /// Côtés : 0 haut, 1 bas, 2 gauche, 3 droite. d = profondeur, t = position le long du côté.
    private func at(_ side: Int, _ d: Int, _ t: Int) -> Bool {
        switch side {
        case 0: return isBlue(t, d)
        case 1: return isBlue(t, h - 1 - d)
        case 2: return isBlue(d, t)
        default: return isBlue(w - 1 - d, t)
        }
    }

    /// Le bord est une droite, calculée sur 9 tronçons sans se laisser tromper par l'usure.
    func edge(_ side: Int, maxDepth: Int, skip: Int) throws -> Edge {
        let ts = Array(skip..<((side < 2 ? w : h) - skip))
        // Profondeur où le bleu commence (deux pixels sur trois, pour ignorer le bruit).
        let first = ts.map { t in (0..<maxDepth).first { d in (0..<3).filter { at(side, d + $0, t) }.count >= 2 } ?? 999 }
        guard first.filter({ $0 >= 999 }).count * 2 < ts.count else {
            throw AppError("Bord bleu du dos non reconnu. Photographie le dos de la carte, avec plus de lumière.")
        }
        var xs: [Double] = [], ys: [Double] = []
        for k in 0..<9 {
            let a = ts.count * k / 9, b = ts.count * (k + 1) / 9
            xs.append(Double(ts[a] + ts[b - 1]) / 2)
            ys.append(Double(first[a..<b].sorted()[(b - a) / 4]))
        }
        var slopes: [Double] = []
        for i in 0..<9 { for j in (i + 1)..<9 { slopes.append((ys[j] - ys[i]) / (xs[j] - xs[i])) } }
        let slope = median(slopes)
        let e = Edge(slope: slope, start: median((0..<9).map { ys[$0] - slope * xs[$0] }), positions: ts, first: first)
        guard min(e.depth(Double(ts[0])), e.depth(Double(ts[ts.count - 1]))) >= 1 else {
            throw AppError("Bord de la carte mal détecté. Laisse un peu d'espace autour et évite un fond bleu ou violet.")
        }
        return e
    }

    private func median(_ v: [Double]) -> Double {
        let s = v.sorted()
        return s.count % 2 == 1 ? s[s.count / 2] : (s[s.count / 2 - 1] + s[s.count / 2]) / 2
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
        // On prend large, car le contour détecté peut être décalé (cadre intérieur, ombre).
        guard let wide = await CardCrop.straighten(photo, margin: 0.08, width: 1000, height: 1400)?.cgImage else {
            throw AppError("Contour de la carte introuvable. Pose-la bien à plat sur un fond uni, ni bleu ni violet.")
        }
        return try await Task.detached(priority: .userInitiated) { try measure(refine(wide)) }.value
    }

    /// Retrouve les 4 bords exacts de la carte, puis la redresse une seconde fois avec 2 % de fond autour.
    static func refine(_ image: CGImage) throws -> CGImage {
        guard let map = BlueMap(image) else { throw AppError("Photo illisible.") }
        let edges = try (0..<4).map { try map.edge($0, maxDepth: 150, skip: 150) }
        let w = Double(map.w), h = Double(map.h)
        func corner(_ bottom: Bool, _ right: Bool) -> CGPoint {
            var x = 0.0, y = 0.0
            for _ in 0..<6 {
                let d = edges[bottom ? 1 : 0].depth(x), a = edges[right ? 3 : 2].depth(y)
                y = bottom ? h - 1 - d : d
                x = right ? w - 1 - a : a
            }
            return CGPoint(x: x, y: h - y)
        }
        let c = [corner(false, false), corner(false, true), corner(true, false), corner(true, true)]
        let mx = c.map(\.x).reduce(0, +) / 4, my = c.map(\.y).reduce(0, +) / 4
        let q = c.map { CGPoint(x: mx + ($0.x - mx) * 1.04, y: my + ($0.y - my) * 1.04) }
        guard let out = CardCrop.flatten(image, q[0], q[1], q[2], q[3], 500, 700)?.cgImage else { throw AppError("Photo illisible.") }
        return out
    }

    /// `card` : dos de la carte redressé, avec un peu de fond autour.
    /// On cherche le vrai bord de la carte, puis les endroits où le bleu commence trop loin de ce bord.
    static func measure(_ card: CGImage) throws -> Report {
        guard let map = BlueMap(card) else { throw AppError("Photo illisible.") }
        guard map.hasPokeBall else { throw AppError("Dos de carte non reconnu. Photographie le dos, côté Poké Ball, à plat et sans reflet.") }
        let w = map.w, h = map.h
        let edges = try (0..<4).map { try map.edge($0, maxDepth: 40, skip: 40) }
        var worn = 0, total = 0
        for e in edges {
            guard max(e.depth(0), e.depth(Double(h))) <= 34 else { throw AppError("Bord de la carte mal détecté. Reprends la photo bien à plat, juste au-dessus.") }
            for (t, f) in zip(e.positions, e.first) {
                let late = Double(f) - e.depth(Double(t))
                // Au-delà de 16 pixels, c'est un reflet et non de l'usure.
                if late >= 3 && late < 16 { worn += 1 }
            }
            total += e.positions.count
        }

        var corners = 0
        let r = 24.0   // rayon de l'arrondi : 3 mm sur une carte de 63 mm
        for bottom in [false, true] {
            for right in [false, true] {
                let across = edges[right ? 3 : 2], down = edges[bottom ? 1 : 0]
                let cx = across.slope * (bottom ? Double(h - 1) - r : r) + across.start + r
                let cy = down.slope * (right ? Double(w - 1) - r : r) + down.start + r
                var bad = 0
                for degrees in stride(from: 15.0, to: 76, by: 5) {
                    let angle = degrees * .pi / 180
                    let first = (0..<30).first { i in
                        let rr = r + 4 - Double(i)
                        let x = Int((cx - rr * cos(angle)).rounded()), y = Int((cy - rr * sin(angle)).rounded())
                        return map.isBlue(right ? w - 1 - x : x, bottom ? h - 1 - y : y)
                    } ?? 99
                    if first >= 8 { bad += 1 }
                }
                if bad >= 4 { corners += 1 }
            }
        }
        return Report(wornEdge: Double(worn) / Double(total), wornCorners: corners)
    }
}
