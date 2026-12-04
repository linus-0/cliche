import Foundation

// Encodeur GIF89a écrit à la main, pensé pour les vidéos d'écran : de grands aplats, du texte,
// et peu de changements d'une image à l'autre.
//
// - Une seule palette pour tout le GIF (255 couleurs + 1 index transparent), calculée sur un
//   échantillon d'images réparties dans la vidéo (`GIFPaletteBuilder`).
// - Chaque image ne contient que le rectangle qui a changé par rapport à ce qui est déjà affiché ;
//   à l'intérieur, les pixels inchangés sont transparents (l'image précédente reste visible).
// - Une image identique à la précédente n'est pas écrite : la précédente reste affichée plus longtemps.
// - Compression LZW « avec perte » facultative : une suite déjà connue est acceptée si ses couleurs
//   restent très proches de celles voulues.
// - Pas de tramage par diffusion d'erreur (il change tout d'une image à l'autre et casse la
//   compression) : un tramage ordonné, le même à chaque image, et seulement là où la palette n'a pas
//   la couleur (ombres, dégradés), pour adoucir les bandes sans salir les aplats.

// MARK: - Couleurs

/// Distance entre deux couleurs, pondérée à peu près comme l'œil : le vert compte plus que le rouge,
/// le rouge plus que le bleu. Un écart de `e` niveaux sur chaque composante donne 9 e².
@inline(__always)
func gifDistance(_ r1: Int, _ g1: Int, _ b1: Int, _ r2: Int, _ g2: Int, _ b2: Int) -> Int {
    let dr = r1 - r2, dg = g1 - g2, db = b1 - b2
    return 3 * dr * dr + 4 * dg * dg + 2 * db * db
}

/// Convertit un écart en niveaux (0…255, sur chaque composante) en racine de `gifDistance`.
private let distanceScale = 3.0

/// Palette commune à toutes les images d'un GIF : 255 couleurs au plus (index 0…254).
/// L'index 255 est réservé à la transparence.
struct GIFPalette {
    static let transparent: UInt8 = 255
    static let maxColors = 255
    /// Composantes r, g, b de chaque couleur, à la suite.
    let rgb: [UInt8]
    var count: Int { rgb.count / 3 }

    init(rgb: [UInt8]) {
        precondition(rgb.count % 3 == 0 && rgb.count / 3 <= Self.maxColors && !rgb.isEmpty)
        self.rgb = rgb
    }
}

/// Calcule une palette à partir d'images d'échantillon, ajoutées une à une (rien n'est gardé
/// des images elles-mêmes : seulement un histogramme de leurs couleurs).
struct GIFPaletteBuilder {
    /// Histogramme à 6 bits par composante : 262 144 cases, avec la somme exacte des couleurs
    /// de chaque case pour en retrouver la moyenne.
    private var counts = [UInt32](repeating: 0, count: 1 << 18)
    private var sums = [UInt64](repeating: 0, count: 3 << 18)
    private(set) var isEmpty = true

    /// Ajoute une image RGBA (8 bits par composante, alpha ignoré).
    mutating func add(rgba: UnsafePointer<UInt8>, width: Int, height: Int, bytesPerRow: Int) {
        guard width > 0, height > 0 else { return }
        isEmpty = false
        counts.withUnsafeMutableBufferPointer { counts in
            sums.withUnsafeMutableBufferPointer { sums in
                for y in 0..<height {
                    let row = rgba + y * bytesPerRow
                    for x in 0..<width {
                        let p = row + 4 * x
                        let r = Int(p[0]), g = Int(p[1]), b = Int(p[2])
                        let bin = (r >> 2) << 12 | (g >> 2) << 6 | (b >> 2)
                        counts[bin] &+= 1
                        sums[3 * bin] &+= UInt64(r)
                        sums[3 * bin + 1] &+= UInt64(g)
                        sums[3 * bin + 2] &+= UInt64(b)
                    }
                }
            }
        }
    }

    mutating func add(rgba: [UInt8], width: Int, height: Int) {
        rgba.withUnsafeBufferPointer { add(rgba: $0.baseAddress!, width: width, height: height, bytesPerRow: 4 * width) }
    }

    /// Une couleur de l'histogramme : moyenne de sa case et nombre de pixels.
    private struct Entry {
        var c: (Double, Double, Double)
        var count: Double
        /// Poids pour découper les boîtes : la racine du nombre de pixels, pour que les couleurs rares
        /// (texte, icônes) ne soient pas écrasées par le fond qui occupe la moitié de l'image.
        var weight: Double
        subscript(axis: Int) -> Double { axis == 0 ? c.0 : axis == 1 ? c.1 : c.2 }
    }

    /// Exposant du nombre de pixels dans le poids d'une couleur (0,5 : racine carrée).
    private static let rareWeight = 0.5
    private static let axisWeights = [3.0, 4.0, 2.0]

    /// Palette de `maxColors` couleurs au plus : découpe médiane (chaque fois la boîte la plus
    /// dispersée, coupée là où l'erreur totale est la plus faible), puis quelques passes de k-moyennes.
    func build(maxColors: Int = GIFPalette.maxColors) -> GIFPalette {
        var entries: [Entry] = []
        for bin in 0..<counts.count where counts[bin] > 0 {
            let n = Double(counts[bin])
            entries.append(Entry(c: (Double(sums[3 * bin]) / n, Double(sums[3 * bin + 1]) / n, Double(sums[3 * bin + 2]) / n),
                                 count: n, weight: pow(n, Self.rareWeight)))
        }
        guard !entries.isEmpty else { return GIFPalette(rgb: [0, 0, 0]) }
        if entries.count <= maxColors {
            return GIFPalette(rgb: entries.flatMap { [Self.byte($0.c.0), Self.byte($0.c.1), Self.byte($0.c.2)] })
        }

        // Découpe médiane.
        struct Box { var range: Range<Int>; var error: Double; var axis: Int }
        func makeBox(_ range: Range<Int>) -> Box {
            var w = 0.0, s = [0.0, 0.0, 0.0], s2 = [0.0, 0.0, 0.0]
            for i in range {
                let e = entries[i]
                w += e.weight
                for a in 0..<3 { s[a] += e.weight * e[a]; s2[a] += e.weight * e[a] * e[a] }
            }
            var error = 0.0, best = 0, bestError = -1.0
            for a in 0..<3 {
                let axisError = max(0, s2[a] - s[a] * s[a] / w) * Self.axisWeights[a]
                error += axisError
                if axisError > bestError { bestError = axisError; best = a }
            }
            return Box(range: range, error: range.count > 1 ? error : 0, axis: best)
        }
        var boxes = [makeBox(0..<entries.count)]
        while boxes.count < maxColors {
            guard let index = boxes.indices.max(by: { boxes[$0].error < boxes[$1].error }),
                  boxes[index].error > 0 else { break }
            let box = boxes[index]
            let axis = box.axis
            entries[box.range].sort { $0[axis] < $1[axis] }
            // Coupe qui minimise la somme des erreurs des deux moitiés, sur cet axe.
            var totalW = 0.0, totalS = 0.0, totalS2 = 0.0
            for i in box.range {
                let e = entries[i]
                totalW += e.weight; totalS += e.weight * e[axis]; totalS2 += e.weight * e[axis] * e[axis]
            }
            var w = 0.0, s = 0.0, s2 = 0.0
            var cut = box.range.lowerBound + 1, cutError = Double.infinity
            for i in box.range.dropLast() {
                let e = entries[i]
                w += e.weight; s += e.weight * e[axis]; s2 += e.weight * e[axis] * e[axis]
                // On ne coupe pas entre deux couleurs égales sur cet axe.
                guard entries[i + 1][axis] > e[axis] else { continue }
                let rw = totalW - w, rs = totalS - s, rs2 = totalS2 - s2
                let error = (s2 - s * s / w) + (rs2 - rs * rs / rw)
                if error < cutError { cutError = error; cut = i + 1 }
            }
            boxes[index] = makeBox(box.range.lowerBound..<cut)
            boxes.append(makeBox(cut..<box.range.upperBound))
        }

        // Centre de chaque boîte : moyenne au vrai nombre de pixels (une couleur très présente,
        // comme le fond d'une fenêtre, tombe ainsi pile sur une couleur de la palette).
        var centers: [(Double, Double, Double)] = boxes.map { box in
            var n = 0.0, r = 0.0, g = 0.0, b = 0.0
            for i in box.range {
                let e = entries[i]
                n += e.count; r += e.count * e.c.0; g += e.count * e.c.1; b += e.count * e.c.2
            }
            return (r / n, g / n, b / n)
        }

        // K-moyennes : chaque couleur rejoint le centre le plus proche, chaque centre va au milieu des siennes.
        for _ in 0..<3 {
            var acc = [(Double, Double, Double, Double)](repeating: (0, 0, 0, 0), count: centers.count)
            for e in entries {
                var best = 0, bestDistance = Double.infinity
                for (k, center) in centers.enumerated() {
                    let dr = e.c.0 - center.0, dg = e.c.1 - center.1, db = e.c.2 - center.2
                    let d = 3 * dr * dr + 4 * dg * dg + 2 * db * db
                    if d < bestDistance { bestDistance = d; best = k }
                }
                acc[best].0 += e.count * e.c.0
                acc[best].1 += e.count * e.c.1
                acc[best].2 += e.count * e.c.2
                acc[best].3 += e.count
            }
            for k in centers.indices where acc[k].3 > 0 {
                centers[k] = (acc[k].0 / acc[k].3, acc[k].1 / acc[k].3, acc[k].2 / acc[k].3)
            }
        }
        return GIFPalette(rgb: centers.flatMap { [Self.byte($0.0), Self.byte($0.1), Self.byte($0.2)] })
    }

    private static func byte(_ value: Double) -> UInt8 {
        UInt8(max(0, min(255, value.rounded())))
    }
}

// MARK: - Encodeur

/// Écrit un GIF animé image par image : rien n'est gardé des images déjà écrites, à part l'image
/// affichée (un index de palette par pixel) et l'image précédente encodée, en attente de sa durée.
final class GIFEncoder {
    struct Options {
        /// Écart (en niveaux, 0…255) en dessous duquel un pixel est considéré comme inchangé : le bruit
        /// de rendu (lissage, compression de la vidéo) n'est pas réécrit. Il se mesure par rapport à ce
        /// qui est réellement affiché : l'image ne s'éloigne jamais de la source de plus que cela.
        var tolerance = 3.0
        /// Compression avec perte : écart supplémentaire (en niveaux) accepté pour prolonger une suite
        /// déjà connue du dictionnaire LZW. 0 : sans perte.
        var lossy = 5.0
        /// Amplitude (en niveaux) d'un tramage ordonné (matrice de Bayer 4 × 4), appliqué seulement aux
        /// pixels que la palette rend mal (dégradés, ombres). 0 : pas de tramage.
        var dither = 6.0

        static let standard = Options()
    }

    enum EncoderError: Error { case noFrame }

    let width: Int
    let height: Int
    let palette: GIFPalette
    let options: Options
    /// Nombre d'images écrites ou en attente (les images identiques fusionnées ne comptent pas).
    private(set) var frameCount = 0

    private let output: ((Data) throws -> Void)?
    private var bytes: [UInt8] = []
    /// Image affichée : index de palette par pixel (255 : rien encore).
    private var canvas: [UInt8]
    /// Index voulu par pixel pour l'image en cours (255 : inchangé).
    private var wanted: [UInt8]
    /// Pour un pixel qui change : plus grande distance acceptée par la compression avec perte.
    private var budget: [Int32]
    /// Image source précédente (RGBA, rangées serrées) : une rangée identique n'a pas à être réexaminée.
    private var previous: [UInt8] = []
    /// Couleur la plus proche de chaque couleur 24 bits, calculée à la première rencontre (255 : pas encore).
    private var nearestCache: [UInt8]
    private let red: [Int], green: [Int], blue: [Int]
    /// Couleurs de la palette rangées par vert croissant : r, g, b, index.
    private let byGreen: UnsafeMutablePointer<Int>
    private let ditherOffsets: [Int]

    private var pending: [UInt8]?
    private var clock = 0.0
    private var writtenCentiseconds = 0

    /// - Parameter output: reçoit le fichier par morceaux, au fur et à mesure. Sans lui, tout est
    ///   gardé et rendu par `finish()`.
    init(width: Int, height: Int, palette: GIFPalette, options: Options = .standard,
         output: ((Data) throws -> Void)? = nil) {
        precondition(width > 0 && height > 0 && width <= 0xFFFF && height <= 0xFFFF)
        self.width = width
        self.height = height
        self.palette = palette
        self.options = options
        self.output = output
        canvas = [UInt8](repeating: GIFPalette.transparent, count: width * height)
        wanted = [UInt8](repeating: 0, count: width * height)
        budget = [Int32](repeating: 0, count: width * height)
        nearestCache = [UInt8](repeating: GIFPalette.transparent, count: 1 << 24)
        var r = [Int](repeating: 0, count: 256), g = r, b = r
        for k in 0..<palette.count {
            r[k] = Int(palette.rgb[3 * k]); g[k] = Int(palette.rgb[3 * k + 1]); b[k] = Int(palette.rgb[3 * k + 2])
        }
        red = r; green = g; blue = b
        byGreen = .allocate(capacity: 4 * palette.count)
        for (rank, k) in (0..<palette.count).sorted(by: { g[$0] < g[$1] }).enumerated() {
            byGreen[4 * rank] = r[k]; byGreen[4 * rank + 1] = g[k]; byGreen[4 * rank + 2] = b[k]; byGreen[4 * rank + 3] = k
        }
        let bayer = [0, 8, 2, 10, 12, 4, 14, 6, 3, 11, 1, 9, 15, 7, 13, 5]
        ditherOffsets = bayer.map { Int(((Double($0) + 0.5) / 16 - 0.5) * options.dither * 2) }
        writeHeader()
    }

    /// Écart (en niveaux) entre un pixel et la couleur la plus proche au-delà duquel on le trame.
    private static let ditherThreshold = 3.0

    deinit { byGreen.deallocate() }

    // MARK: Entrée

    /// Ajoute une image RGBA (8 bits par composante, opaque) affichée pendant `duration` secondes.
    func add(rgba: UnsafePointer<UInt8>, bytesPerRow: Int, duration: Double) throws {
        let start = clock
        clock += max(0, duration)
        guard let rect = compare(rgba, bytesPerRow: bytesPerRow) else { return } // rien n'a changé
        let encoded = encode(rect, rgba, bytesPerRow: bytesPerRow)
        writePending(until: start)
        pending = encoded
        frameCount += 1
        try flush(force: false)
    }

    func add(rgba: [UInt8], duration: Double) throws {
        precondition(rgba.count >= 4 * width * height)
        try rgba.withUnsafeBufferPointer { try add(rgba: $0.baseAddress!, bytesPerRow: 4 * width, duration: duration) }
    }

    /// Une image manque (perdue au décodage) : la précédente reste affichée `duration` secondes de plus.
    func extend(by duration: Double) {
        clock += max(0, duration)
    }

    /// Termine le fichier. Rend ce qui n'a pas été passé à `output` (tout le fichier s'il n'y en a pas).
    @discardableResult
    func finish() throws -> Data {
        guard pending != nil else { throw EncoderError.noFrame }
        writePending(until: clock)
        bytes.append(0x3B)
        if output != nil {
            try flush(force: true)
            return Data()
        }
        return Data(bytes)
    }

    // MARK: Fichier

    private func writeHeader() {
        bytes.append(contentsOf: Array("GIF89a".utf8))
        appendWord(width)
        appendWord(height)
        // Table de couleurs globale de 256 entrées, 8 bits par composante.
        bytes.append(contentsOf: [0xF7, 0, 0])
        var table = palette.rgb
        table.append(contentsOf: [UInt8](repeating: 0, count: 768 - table.count))
        bytes.append(contentsOf: table)
        // Boucle infinie.
        bytes.append(contentsOf: [0x21, 0xFF, 0x0B])
        bytes.append(contentsOf: Array("NETSCAPE2.0".utf8))
        bytes.append(contentsOf: [0x03, 0x01, 0x00, 0x00, 0x00])
    }

    /// Écrit l'image en attente, qui reste affichée jusqu'à `end` (en secondes depuis le début).
    /// Les durées sont arrondies au centième sur le temps écoulé depuis le début, pas image par image :
    /// les arrondis ne s'additionnent pas. 2 centièmes au moins : les navigateurs ralentissent en dessous.
    private func writePending(until end: Double) {
        guard let frame = pending else { return }
        let delay = max(2, min(0xFFFF, Int((end * 100).rounded()) - writtenCentiseconds))
        writtenCentiseconds += delay
        // Extension de contrôle : ne pas effacer l'image (la suivante se pose dessus), index 255 transparent.
        bytes.append(contentsOf: [0x21, 0xF9, 0x04, 0x05])
        appendWord(delay)
        bytes.append(contentsOf: [GIFPalette.transparent, 0x00])
        bytes.append(contentsOf: frame)
        pending = nil
    }

    private func flush(force: Bool) throws {
        guard let output, !bytes.isEmpty, force || bytes.count >= 1 << 18 else { return }
        try output(Data(bytes))
        bytes.removeAll(keepingCapacity: true)
    }

    private func appendWord(_ value: Int) {
        bytes.append(UInt8(value & 0xFF))
        bytes.append(UInt8((value >> 8) & 0xFF))
    }

    // MARK: Différence avec l'image affichée

    private struct Rect { var minX: Int, minY: Int, maxX: Int, maxY: Int }

    /// Choisit la couleur de chaque pixel, note ceux qui changent par rapport à ce qui est affiché
    /// et rend le rectangle qui les englobe (nil : rien ne change).
    private func compare(_ rgba: UnsafePointer<UInt8>, bytesPerRow: Int) -> Rect? {
        let width = self.width, height = self.height
        let tolerance = max(options.tolerance, options.lossy) * distanceScale
        let lossy = options.lossy * distanceScale
        let dithering = options.dither > 0
        // Écart (en niveaux) au-delà duquel un pixel est tramé.
        let ditherThreshold = Int(Self.ditherThreshold * Self.ditherThreshold * distanceScale * distanceScale)
        var minX = width, minY = height, maxX = -1, maxY = -1
        let rowBytes = 4 * width
        let hasPrevious = !previous.isEmpty
        if !hasPrevious { previous = [UInt8](repeating: 0, count: rowBytes * height) }
        previous.withUnsafeMutableBufferPointer { previousBuffer in
        let previousRows: UnsafeMutablePointer<UInt8>? = hasPrevious ? previousBuffer.baseAddress! : nil
        canvas.withUnsafeMutableBufferPointer { canvas in
        wanted.withUnsafeMutableBufferPointer { wanted in
        budget.withUnsafeMutableBufferPointer { budget in
        nearestCache.withUnsafeMutableBufferPointer { cache in
        red.withUnsafeBufferPointer { red in
        green.withUnsafeBufferPointer { green in
        blue.withUnsafeBufferPointer { blue in
        ditherOffsets.withUnsafeBufferPointer { offsets in
            for y in 0..<height {
                let row = rgba + y * bytesPerRow
                let line = y * width
                // Rangée identique à celle de l'image source précédente : rien n'y change, puisque
                // l'image affichée a déjà été ajustée à cette source.
                if let before = previousRows, memcmp(before + y * rowBytes, row, rowBytes) == 0 {
                    memset(wanted.baseAddress! + line, Int32(GIFPalette.transparent), width)
                    continue
                }
                var rowChanged = false
                for x in 0..<width {
                    let p = row + 4 * x
                    let r = Int(p[0]), g = Int(p[1]), b = Int(p[2])
                    var q = cache[r << 16 | g << 8 | b]
                    if q == GIFPalette.transparent {
                        q = nearest(r, g, b)
                        cache[r << 16 | g << 8 | b] = q
                    }
                    // Tramage seulement là où la palette n'a pas la couleur (dégradés, ombres) :
                    // les aplats qu'elle a exactement restent nets.
                    if dithering, gifDistance(r, g, b, red[Int(q)], green[Int(q)], blue[Int(q)]) > ditherThreshold {
                        let o = offsets[(y & 3) << 2 | (x & 3)]
                        let dr = min(255, max(0, r + o)), dg = min(255, max(0, g + o)), db = min(255, max(0, b + o))
                        let key = dr << 16 | dg << 8 | db
                        q = cache[key]
                        if q == GIFPalette.transparent {
                            q = nearest(dr, dg, db)
                            cache[key] = q
                        }
                    }
                    let i = line + x
                    let shown = canvas[i]
                    if q == shown {
                        wanted[i] = GIFPalette.transparent
                        continue
                    }
                    let dq = gifDistance(r, g, b, red[Int(q)], green[Int(q)], blue[Int(q)])
                    if shown != GIFPalette.transparent {
                        // Ce qui est affiché est (presque) aussi proche de la source que le meilleur choix :
                        // on n'y touche pas.
                        let ds = gifDistance(r, g, b, red[Int(shown)], green[Int(shown)], blue[Int(shown)])
                        if ds <= dq || Double(ds).squareRoot() <= Double(dq).squareRoot() + tolerance {
                            wanted[i] = GIFPalette.transparent
                            continue
                        }
                    }
                    wanted[i] = q
                    if lossy > 0 {
                        let limit = Double(dq).squareRoot() + lossy
                        budget[i] = Int32(min(Double(Int32.max), limit * limit))
                    } else {
                        budget[i] = -1
                    }
                    if x < minX { minX = x }
                    if x > maxX { maxX = x }
                    rowChanged = true
                }
                if rowChanged {
                    if y < minY { minY = y }
                    maxY = y
                }
            }
            for y in 0..<height {
                memcpy(previousBuffer.baseAddress! + y * rowBytes, rgba + y * bytesPerRow, rowBytes)
            }
        }}}}}}}}}
        return maxX < 0 ? nil : Rect(minX: minX, minY: minY, maxX: maxX, maxY: maxY)
    }

    /// Couleur de la palette la plus proche : on part des couleurs dont le vert est le plus proche
    /// et on s'écarte des deux côtés, jusqu'à ce que l'écart de vert seul dépasse le meilleur trouvé.
    private func nearest(_ r: Int, _ g: Int, _ b: Int) -> UInt8 {
        let count = palette.count
        let sorted = byGreen
        // Premier rang dont le vert est ≥ g.
        var low = 0, high = count
        while low < high {
            let middle = (low + high) / 2
            if sorted[4 * middle + 1] < g { low = middle + 1 } else { high = middle }
        }
        var best = 0, bestDistance = Int.max
        var up = low, down = low - 1
        while up < count || down >= 0 {
            if up < count {
                let e = sorted + 4 * up
                let dg = e[1] - g
                if 4 * dg * dg >= bestDistance { up = count } else {
                    let d = gifDistance(r, g, b, e[0], e[1], e[2])
                    if d < bestDistance { bestDistance = d; best = e[3] }
                    up += 1
                }
            }
            if down >= 0 {
                let e = sorted + 4 * down
                let dg = e[1] - g
                if 4 * dg * dg >= bestDistance { down = -1 } else {
                    let d = gifDistance(r, g, b, e[0], e[1], e[2])
                    if d < bestDistance { bestDistance = d; best = e[3] }
                    down -= 1
                }
            }
        }
        return UInt8(best)
    }

    // MARK: LZW

    /// Encode le rectangle (descripteur d'image + données LZW) et met à jour l'image affichée.
    ///
    /// Chaque pixel accepte plusieurs index : celui voulu ; pour un pixel inchangé, la transparence
    /// ou l'index déjà affiché (le résultat est le même) ; avec perte, toute couleur dans son budget.
    /// Pour chaque code, on cherche dans le dictionnaire la plus longue suite qui convient aux pixels
    /// suivants (recherche en profondeur, bornée), comme le fait gifsicle.
    private func encode(_ rect: Rect, _ rgba: UnsafePointer<UInt8>, bytesPerRow: Int) -> [UInt8] {
        let clearCode = 256, endCode = 257
        let boxWidth = rect.maxX - rect.minX + 1, boxHeight = rect.maxY - rect.minY + 1
        let n = boxWidth * boxHeight
        let lossy = options.lossy > 0
        var codes: [UInt8] = []
        codes.reserveCapacity(n / 2 + 64)

        // Les pixels du rectangle, à la suite : index voulu, index affiché, budget et couleur source.
        var want = [UInt8](repeating: 0, count: n)
        var shown = [UInt8](repeating: 0, count: n)
        var limit = [Int32](repeating: 0, count: lossy ? n : 0)
        var source = [UInt8](repeating: 0, count: lossy ? 3 * n : 0)
        var chosen = [UInt8](repeating: 0, count: n)
        for y in 0..<boxHeight {
            let line = (rect.minY + y) * width + rect.minX
            let row = rgba + (rect.minY + y) * bytesPerRow + 4 * rect.minX
            for x in 0..<boxWidth {
                let p = y * boxWidth + x
                want[p] = wanted[line + x]
                shown[p] = canvas[line + x]
                if lossy {
                    limit[p] = budget[line + x]
                    source[3 * p] = row[4 * x]; source[3 * p + 1] = row[4 * x + 1]; source[3 * p + 2] = row[4 * x + 2]
                }
            }
        }

        var firstChild = [Int16](repeating: -1, count: 4096)
        var sibling = [Int16](repeating: -1, count: 4096)
        var parent = [Int16](repeating: -1, count: 4096)
        var suffix = [UInt8](repeating: 0, count: 4096)
        for k in 0..<256 { suffix[k] = UInt8(k) }
        // Pile de la recherche en profondeur : code, position du pixel suivant, prochain enfant à essayer.
        var stackCode = [Int16](repeating: 0, count: 4097)
        var stackNext = [Int16](repeating: 0, count: 4097)

        var accumulator: UInt64 = 0, pendingBits = 0
        var codeSize = 9, next = 258

        want.withUnsafeBufferPointer { want in
        shown.withUnsafeBufferPointer { shown in
        limit.withUnsafeBufferPointer { limit in
        source.withUnsafeBufferPointer { source in
        chosen.withUnsafeMutableBufferPointer { chosen in
        red.withUnsafeBufferPointer { red in
        green.withUnsafeBufferPointer { green in
        blue.withUnsafeBufferPointer { blue in
        firstChild.withUnsafeMutableBufferPointer { firstChild in
        sibling.withUnsafeMutableBufferPointer { sibling in
        parent.withUnsafeMutableBufferPointer { parent in
        suffix.withUnsafeMutableBufferPointer { suffix in
        stackCode.withUnsafeMutableBufferPointer { stackCode in
        stackNext.withUnsafeMutableBufferPointer { stackNext in

            @inline(__always) func write(_ code: Int) {
                accumulator |= UInt64(code) << UInt64(pendingBits)
                pendingBits += codeSize
                while pendingBits >= 8 {
                    codes.append(UInt8(truncatingIfNeeded: accumulator))
                    accumulator >>= 8
                    pendingBits -= 8
                }
            }
            /// Comme `compress` : la taille des codes grandit dès que le prochain code n'y tient plus.
            @inline(__always) func emit(_ code: Int) {
                write(code)
                if next > (1 << codeSize) - 1 && codeSize < 12 { codeSize += 1 }
            }

            /// Vrai si l'index `value` convient au pixel `p`.
            @inline(__always) func accepts(_ value: UInt8, _ p: Int) -> Bool {
                let wanted = want[p]
                if value == wanted { return true }
                let current = shown[p]
                if wanted == GIFPalette.transparent { return value == current }
                guard lossy else { return false }
                // La transparence laisse voir ce qui est affiché.
                let color = value == GIFPalette.transparent ? current : value
                guard color != GIFPalette.transparent else { return false }
                let k = Int(color)
                return gifDistance(Int(source[3 * p]), Int(source[3 * p + 1]), Int(source[3 * p + 2]),
                                   red[k], green[k], blue[k]) <= Int(limit[p])
            }

            /// Plus longue suite du dictionnaire qui part de `root` (déjà accepté pour le pixel `start`)
            /// et convient aux pixels suivants : rend son code et la position du premier pixel après elle.
            @inline(__always) func longest(from root: Int, at start: Int) -> (code: Int, end: Int) {
                var bestCode = root, bestEnd = start + 1
                var depth = 0
                stackCode[0] = Int16(root)
                stackNext[0] = firstChild[root]
                var visits = 0
                while depth >= 0 {
                    let child = Int(stackNext[depth])
                    let p = start + 1 + depth
                    // Quelques détours au plus, au-delà de la suite déjà trouvée.
                    if child < 0 || p >= n || visits > bestEnd - start + 48 {
                        depth -= 1
                        continue
                    }
                    stackNext[depth] = sibling[child]
                    guard accepts(suffix[child], p) else { continue }
                    visits += 1
                    if p + 1 > bestEnd { bestEnd = p + 1; bestCode = child }
                    depth += 1
                    stackCode[depth] = Int16(child)
                    stackNext[depth] = firstChild[child]
                }
                return (bestCode, bestEnd)
            }

            write(clearCode)
            var position = 0
            var previous = -1
            while position < n {
                // Premier pixel de la suite : l'index voulu ou, pour un pixel inchangé, celui affiché.
                var match = longest(from: Int(want[position]), at: position)
                if want[position] == GIFPalette.transparent, shown[position] != GIFPalette.transparent {
                    let other = longest(from: Int(shown[position]), at: position)
                    if other.end > match.end { match = other }
                }
                if previous >= 0 {
                    // L'entrée « suite précédente + premier pixel de celle-ci », comme le décodeur la crée.
                    if next < 4096 {
                        var root = match.code
                        while parent[root] >= 0 { root = Int(parent[root]) }
                        suffix[next] = UInt8(root)
                        parent[next] = Int16(previous)
                        firstChild[next] = -1
                        sibling[next] = firstChild[previous]
                        firstChild[previous] = Int16(next)
                        next += 1
                    } else {
                        // Dictionnaire plein : on repart de zéro.
                        write(clearCode)
                        codeSize = 9
                        for k in 0..<256 { firstChild[k] = -1 }
                        next = 258
                        // La suite trouvée peut utiliser des entrées effacées : on la cherche à nouveau.
                        match = longest(from: Int(want[position]), at: position)
                        if want[position] == GIFPalette.transparent, shown[position] != GIFPalette.transparent {
                            let other = longest(from: Int(shown[position]), at: position)
                            if other.end > match.end { match = other }
                        }
                    }
                }
                emit(match.code)
                // Les index réellement écrits, de la fin de la suite vers son début.
                var code = match.code
                var p = match.end - 1
                while code >= 0 {
                    chosen[p] = suffix[code]
                    code = Int(parent[code])
                    p -= 1
                }
                previous = match.code
                position = match.end
            }
            emit(endCode)
            if pendingBits > 0 { codes.append(UInt8(truncatingIfNeeded: accumulator)) }
        }}}}}}}}}}}}}}

        // L'image affichée devient celle qu'on vient d'écrire.
        for y in 0..<boxHeight {
            let line = (rect.minY + y) * width + rect.minX
            for x in 0..<boxWidth {
                let value = chosen[y * boxWidth + x]
                if value != GIFPalette.transparent { canvas[line + x] = value }
            }
        }

        // Descripteur d'image, puis les données en sous-blocs de 255 octets.
        var frame: [UInt8] = [0x2C]
        frame.reserveCapacity(codes.count + codes.count / 255 + 16)
        for value in [rect.minX, rect.minY, boxWidth, boxHeight] {
            frame.append(UInt8(value & 0xFF))
            frame.append(UInt8(value >> 8))
        }
        frame.append(0x00) // ni table locale, ni entrelacement
        frame.append(8)    // taille minimale des codes LZW
        var start = 0
        while start < codes.count {
            let end = min(start + 255, codes.count)
            frame.append(UInt8(end - start))
            frame.append(contentsOf: codes[start..<end])
            start = end
        }
        frame.append(0x00)
        return frame
    }
}

extension GIFEncoder {
    /// Encode une suite d'images RGBA (largeur × hauteur × 4 octets chacune) en un GIF complet,
    /// avec une palette calculée sur toutes les images. Pratique pour les tests.
    static func encode(frames: [[UInt8]], width: Int, height: Int, durations: [Double],
                       options: Options = .standard) throws -> Data {
        precondition(frames.count == durations.count)
        var builder = GIFPaletteBuilder()
        for frame in frames { builder.add(rgba: frame, width: width, height: height) }
        let encoder = GIFEncoder(width: width, height: height, palette: builder.build(), options: options)
        for (frame, duration) in zip(frames, durations) { try encoder.add(rgba: frame, duration: duration) }
        return try encoder.finish()
    }
}
