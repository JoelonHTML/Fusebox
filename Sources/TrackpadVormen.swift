import Foundation

// MARK: - Trackpad: getekende vorm herkennen
// Eerst je eigen voorbeelden (Instellingen › Trackpad › Leren), dan de meetkunde van de lijn: een cirkel draait rond en komt
// bijna terug, een vinkje en een dakje hebben één hoek, een Z heeft er twee. Verhouding, grootte en ronde hoeken maken niet uit.
// Bij twijfel: niets.

enum PadShape: String, CaseIterable {
    case circle, tick, roof, zed
    case ess, ell, em, wave, before, after      // S, L, M, W, < en >
    case toRight, toLeft, up, down              // rechte strepen, op richting
    case own1, own2, own3                       // zelf bedacht: alleen te herkennen aan je eigen voorbeelden
    static let basic: [PadShape] = [.circle, .tick, .roof, .zed], own: [PadShape] = [.own1, .own2, .own3]
    static let more = allCases.filter { !basic.contains($0) && !own.contains($0) }
    var isOwn: Bool { Self.own.contains(self) }

    /// Tekening voor in Instellingen, 0–1 vanaf linksboven; leeg = rond of eigen vorm.
    var outline: [(Double, Double)] {
        switch self {
        case .circle, .own1, .own2, .own3: []
        case .tick: [(0, 0.6), (0.33, 0.95), (1, 0.1)]
        case .roof: [(0, 0.85), (0.5, 0.15), (1, 0.85)]
        case .zed: [(0.05, 0.05), (0.95, 0.05), (0.05, 0.95), (0.95, 0.95)]
        case .ess: [(0.9, 0.15), (0.65, 0), (0.25, 0.05), (0.12, 0.27), (0.3, 0.45), (0.7, 0.55), (0.88, 0.73), (0.75, 0.95), (0.35, 1), (0.1, 0.85)]
        case .ell: [(0.15, 0.05), (0.15, 0.95), (0.85, 0.95)]
        case .em: [(0, 0.95), (0.2, 0.05), (0.5, 0.7), (0.8, 0.05), (1, 0.95)]
        case .wave: [(0, 0.05), (0.2, 0.95), (0.5, 0.3), (0.8, 0.95), (1, 0.05)]
        case .before: [(0.8, 0.05), (0.2, 0.5), (0.8, 0.95)]
        case .after: [(0.2, 0.05), (0.8, 0.5), (0.2, 0.95)]
        case .toRight: [(0, 0.5), (1, 0.5), (0.7, 0.2), (1, 0.5), (0.7, 0.8)]
        case .toLeft: [(1, 0.5), (0, 0.5), (0.3, 0.2), (0, 0.5), (0.3, 0.8)]
        case .up: [(0.5, 1), (0.5, 0), (0.2, 0.3), (0.5, 0), (0.8, 0.3)]
        case .down: [(0.5, 0), (0.5, 1), (0.2, 0.7), (0.5, 1), (0.8, 0.7)]
        }
    }

    private static let n = 64
    private static func dist(_ a: CGPoint, _ b: CGPoint) -> Double { hypot(b.x - a.x, b.y - a.y) }
    private static func length(_ p: [CGPoint]) -> Double { zip(p, p.dropFirst()).reduce(0) { $0 + dist($1.0, $1.1) } }

    /// `n` punten op gelijke afstand, licht gladgestreken, grootste maat = 1, midden op 0.
    static func normal(_ p: [CGPoint]) -> [CGPoint] {
        let total = length(p)
        guard total > 0 else { return [] }
        var out = [p[0]], seg = 0, before = 0.0
        for i in 1..<n {
            let want = total * Double(i) / Double(n - 1)
            var l = dist(p[seg], p[seg + 1])
            while before + l < want, seg + 2 < p.count { before += l; seg += 1; l = dist(p[seg], p[seg + 1]) }
            let f = l > 0 ? min(1, (want - before) / l) : 0
            out.append(CGPoint(x: p[seg].x + (p[seg + 1].x - p[seg].x) * f, y: p[seg].y + (p[seg + 1].y - p[seg].y) * f))
        }
        let raw = out
        for i in 1..<(n - 1) {
            out[i] = CGPoint(x: (raw[i - 1].x + 2 * raw[i].x + raw[i + 1].x) / 4, y: (raw[i - 1].y + 2 * raw[i].y + raw[i + 1].y) / 4)
        }
        let xs = out.map(\.x), ys = out.map(\.y)
        let x0 = xs.min()!, x1 = xs.max()!, y0 = ys.min()!, y1 = ys.max()!, size = max(x1 - x0, y1 - y0)
        guard size > 0 else { return [] }
        return out.map { CGPoint(x: ($0.x - (x0 + x1) / 2) / size, y: ($0.y - (y0 + y1) / 2) / size) }
    }

    /// Ongeveer 6 mm: kleiner is een tik of een veegje, geen vorm.
    static func bigEnough(_ p: [CGPoint]) -> Bool {
        guard let x0 = p.map(\.x).min(), let x1 = p.map(\.x).max(), let y0 = p.map(\.y).min(), let y1 = p.map(\.y).max() else { return false }
        return max(x1 - x0, y1 - y0) > 0.07
    }

    /// `own`: eigen voorbeelden, al door `normal` gehaald.
    static func match(_ points: [CGPoint], own: [(PadShape, [CGPoint])] = []) -> PadShape? {
        guard points.count > 3, points.allSatisfy({ $0.x.isFinite && $0.y.isFinite }), bigEnough(points) else { return nil }
        let p = normal(points)
        guard p.count == n else { return nil }
        return learned(p, own) ?? round(p) ?? straight(p, points) ?? cornered(p) ?? curved(p)
    }

    private static func learned(_ p: [CGPoint], _ own: [(PadShape, [CGPoint])]) -> PadShape? {
        var best: [PadShape: Double] = [:]
        for (s, t) in own where t.count == n {
            for q in [t, t.reversed()] { best[s] = min(best[s] ?? .infinity, zip(p, q).reduce(0) { $0 + dist($1.0, $1.1) } / Double(n)) }
        }
        let order = best.sorted { $0.value < $1.value }
        guard let first = order.first, first.value < 0.1, order.count == 1 || order[1].value > first.value * 1.2 else { return nil }
        return first.key
    }

    /// Rond: de lijn loopt bijna helemaal om het midden heen, steeds dezelfde kant op en nergens dicht bij het midden.
    /// Kijken vanuit het midden (en niet naar de bochten) maakt trillen, afplatten en te ver doorgaan onschuldig.
    private static func round(_ p: [CGPoint]) -> PadShape? {
        let w = p.map(\.x).max()! - p.map(\.x).min()!, h = p.map(\.y).max()! - p.map(\.y).min()!
        guard min(w, h) > 0.42 else { return nil }
        let q = p.map { CGPoint(x: $0.x / w, y: $0.y / h) }   // op maat 1 bij 1: een ovaal wordt een cirkel
        var turn = 0.0, all = 0.0
        for (a, b) in zip(q, q.dropFirst()) {
            let d = remainder(atan2(b.y, b.x) - atan2(a.y, a.x), 2 * .pi)
            turn += d; all += abs(d)
        }
        let r = q.map { hypot($0.x, $0.y) }.sorted()
        // Een cirkel van 1 breed heeft overal straal 0,5; een ster, Z of krul niet. De uiteinden mogen afwijken.
        guard abs(turn) > 1.5 * .pi, abs(turn) < 3.2 * .pi, abs(turn) > all * 0.85, r[n / 10] > 0.3 else { return nil }
        return .circle
    }

    /// Een ronde S: eerst ruim de ene kant op draaien, dan ruim de andere, van boven naar beneden (of andersom).
    private static func curved(_ p: [CGPoint]) -> PadShape? {
        let k = 5
        let heading = stride(from: 0, to: n - k, by: 2).map { atan2(p[$0 + k].y - p[$0].y, p[$0 + k].x - p[$0].x) }
        var sum = [0.0]
        for (a, b) in zip(heading, heading.dropFirst()) { sum.append((sum.last ?? 0) + remainder(b - a, 2 * .pi)) }
        guard let peak = sum.max(), let end = sum.last, let at = sum.firstIndex(of: peak), let low = sum[at...].min() else { return nil }
        let wide = 1.9...5.6   // 110° tot 320°
        let start = sum[...at].min() ?? 0, all = zip(sum, sum.dropFirst()).reduce(0) { $0 + abs($1.1 - $1.0) }
        // Geen derde bocht vooraf of achteraf (dan is het een golf) en weinig gewiebel onderweg
        guard wide.contains(peak - start), wide.contains(peak - end), start > -0.6, end - low < 0.6, all < (2 * peak - start - end) * 1.3, abs(p[0].y - p[n - 1].y) > 0.5 else { return nil }
        return .ess
    }

    /// Een rechte streep, langer dan een vegende vinger, bijna recht opzij of recht omhoog.
    private static func straight(_ p: [CGPoint], _ raw: [CGPoint]) -> PadShape? {
        let a = p[0], b = p[n - 1], dx = b.x - a.x, dy = b.y - a.y, l = dist(a, b)
        guard length(p) < l * 1.12, dist(raw[0], raw[raw.count - 1]) > 0.18, simplify(p[...], 0.08).count == 2 else { return nil }
        if abs(dx) > abs(dy) * 2.2 { return dx > 0 ? .toRight : .toLeft }
        if abs(dy) > abs(dx) * 2.2 { return dy > 0 ? .up : .down }
        return nil
    }

    /// Recht tot aan de hoeken: de lijn vereenvoudigen, steeds grover, tot er een bekende vorm overblijft.
    private static func cornered(_ p: [CGPoint]) -> PadShape? {
        let whole = length(p)
        for eps in [0.07, 0.1, 0.13, 0.16, 0.19] {
            var c = simplify(p[...], eps)
            // Haakje aan het begin of eind (neerzetten en optillen van de vinger)
            while c.count > 3, dist(c[0], c[1]) < 0.17 { c.removeFirst() }
            while c.count > 3, dist(c[c.count - 2], c[c.count - 1]) < 0.17 { c.removeLast() }
            guard whole < length(c) * 1.3 else { continue }
            if c.count == 5, let s = zigzag(c) { return s }
            if c.count == 4, let s = sideways(c) { return s }
            if c.count == 3, let s = corner(c[0], c[1], c[2]) { return s }
        }
        return nil
    }

    /// M of W: steeds verder opzij en beurtelings op en neer.
    private static func zigzag(_ c: [CGPoint]) -> PadShape? {
        let steps = zip(c, c.dropFirst()).map { CGPoint(x: $1.x - $0.x, y: $1.y - $0.y) }, way: Double = steps[0].x + steps[1].x > 0 ? 1 : -1
        guard steps.allSatisfy({ $0.x * way > -0.08 && abs($0.y) > 0.22 }), zip(steps, steps.dropFirst()).allSatisfy({ $0.y * $1.y < 0 }) else { return nil }
        return steps[0].y > 0 ? .em : .wave
    }

    private static func sideways(_ c: [CGPoint]) -> PadShape? {
        let a = CGPoint(x: c[1].x - c[0].x, y: c[1].y - c[0].y), b = CGPoint(x: c[2].x - c[1].x, y: c[2].y - c[1].y), e = CGPoint(x: c[3].x - c[2].x, y: c[3].y - c[2].y)
        // Eerste en laatste streep liggend en dezelfde kant op, de middelste schuin terug
        guard abs(a.x) > abs(a.y) * 1.3, abs(e.x) > abs(e.y) * 1.3, a.x * e.x > 0, b.x * a.x < 0, min(abs(a.x), abs(e.x)) > 0.2, abs(b.y) > 0.3 else { return nil }
        return (a.x > 0) == (b.y < 0) ? .zed : .ess   // een S is het spiegelbeeld
    }

    private static func corner(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint) -> PadShape? {
        let l = dist(a, b), r = dist(b, c)
        guard min(l, r) > 0.17 else { return nil }
        let cosine = ((a.x - b.x) * (c.x - b.x) + (a.y - b.y) * (c.y - b.y)) / (l * r)
        guard cosine > cos(140 * .pi / 180), cosine < cos(12 * .pi / 180), true else { return nil }
        // L: recht omlaag en dan recht opzij (of andersom getekend)
        for (top, side) in [(a, c), (c, a)] where top.y - b.y > 0.35 && side.x - b.x > 0.3 {
            if abs(top.x - b.x) < 0.3 * dist(top, b), abs(side.y - b.y) < 0.3 * dist(side, b) { return .ell }
        }
        // < en >: de punt opzij, de armen erboven en eronder
        if (a.y - b.y) * (c.y - b.y) < 0, min(abs(a.y - b.y), abs(c.y - b.y)) > 0.18 {
            if min(a.x, c.x) - b.x > 0.18 { return .before }
            if b.x - max(a.x, c.x) > 0.18 { return .after }
        }
        guard (a.x - b.x) * (c.x - b.x) < 0.02 else { return nil }
        if min(a.y, c.y) - b.y > 0.1 { return .tick }
        if b.y - max(a.y, c.y) > 0.1 { return .roof }
        return nil
    }

    /// Douglas-Peucker: alleen de punten die er echt toe doen.
    private static func simplify(_ p: ArraySlice<CGPoint>, _ eps: Double) -> [CGPoint] {
        guard let a = p.first, let b = p.last, p.count > 2 else { return Array(p) }
        let l = dist(a, b)
        var far = 0.0, at = p.startIndex
        for i in p.indices {
            let d = l > 0.001 ? abs((b.x - a.x) * (a.y - p[i].y) - (a.x - p[i].x) * (b.y - a.y)) / l : dist(a, p[i])
            if d > far { far = d; at = i }
        }
        guard far > eps else { return [a, b] }
        return simplify(p[p.startIndex...at], eps).dropLast() + simplify(p[at...], eps)
    }

    // MARK: Eigen voorbeelden

    static let lessons = 3
    var ownKey: String { "padOwn." + rawValue }   // hoort bij deze hand, dus niet in Prefs.defaults (gaat niet mee bij delen)

    /// Bewaard als hele duizendsten: "x,y x,y …" per regel één voorbeeld.
    static func pack(_ p: [CGPoint]) -> String { normal(p).map { "\(Int(($0.x * 1000).rounded())),\(Int(($0.y * 1000).rounded()))" }.joined(separator: " ") }
    static func unpack(_ s: String) -> [[CGPoint]] {
        s.split(separator: "\n").map { line in
            line.split(separator: " ").compactMap { v in
                let c = v.split(separator: ",").compactMap { Int($0) }
                return c.count == 2 ? CGPoint(x: Double(c[0]) / 1000, y: Double(c[1]) / 1000) : nil
            }
        }.filter { $0.count == n }
    }
}

extension PadShape {
    static func selfTest() {
        // Vaste "bibberhand": geen toeval in de test
        func draw(_ c: [(Double, Double)], size: Double = 0.3, tilt: Double = 0, shake: Double = 0.02) -> [CGPoint] {
            var out: [CGPoint] = []
            for (a, b) in zip(c, c.dropFirst()) {
                for i in 0..<25 {
                    let t = Double(i) / 25, k = Double(out.count)
                    let x: Double = a.0 + (b.0 - a.0) * t + shake * sin(k * 0.9)
                    let y: Double = a.1 + (b.1 - a.1) * t + shake * cos(k * 1.3)
                    let rx: Double = x * cos(tilt) - y * sin(tilt), ry: Double = x * sin(tilt) + y * cos(tilt)
                    out.append(CGPoint(x: 0.4 + size * rx, y: 0.2 + size * ry))
                }
            }
            return out
        }
        /// `round` in twaalfden van een slag: 10 = net niet dicht, 14 = te ver door.
        func ring(_ round: Int, flat: Double = 0.9) -> [(Double, Double)] {
            (0...round).map { i in
                let a = Double(i) * Double.pi / 6 + 1
                return (0.5 + 0.5 * cos(a), 0.5 + 0.5 * flat * sin(a))
            }
        }
        for tilt in [-0.2, 0, 0.2] {
            for r in [10, 11, 12, 13, 14] { for flat in [0.65, 0.9, 1.2] {
                let c = ring(r, flat: flat)
                precondition(match(draw(c, tilt: tilt)) == .circle && match(draw(c.reversed(), tilt: tilt)) == .circle, "cirkel \(r) \(flat) \(tilt)")
            } }
            precondition(match(draw([(0, 0.4), (0.35, 0), (1, 0.95)], tilt: tilt)) == .tick, "vinkje")
            precondition(match(draw([(0, 0.55), (0.2, 0.15), (0.35, 0.05), (0.5, 0.1), (1, 0.75)], tilt: tilt)) == .tick, "vinkje met ronde hoek")
            precondition(match(draw([(0, 0.3), (0.2, 0), (0.5, 1)], tilt: tilt)) == .tick, "smal vinkje")
            precondition(match(draw([(0, 0), (0.5, 0.8), (1, 0.05)], tilt: tilt)) == .roof, "dakje")
            precondition(match(draw([(0, 1), (0.95, 1), (0.05, 0), (1, 0)], tilt: tilt)) == .zed, "Z")
        }
        precondition(match(draw(ring(12), size: 0.09, shake: 0.03)) == .circle && match(draw([(0, 0.4), (0.35, 0), (1, 0.95)], size: 0.09)) == .tick, "klein getekend")
        for (s, line) in [(PadShape.toRight, [(0.0, 0.0), (1.0, 0.1)]), (.toLeft, [(1, 0), (0, 0.1)]), (.up, [(0, 0), (0.1, 1)]), (.down, [(0, 1), (0, 0)])] {
            precondition(match(draw(line, size: 0.4)) == s && match(draw(line, size: 0.12)) == nil, "streep \(s); een kort veegje niet")
        }
        precondition(match(draw([(0, 0), (1, 1)], size: 0.4)) == nil, "schuine streep is niets")
        for s in more where !s.outline.isEmpty && ![PadShape.toRight, .toLeft, .up, .down].contains(s) {
            for tilt in [-0.12, 0, 0.12] {
                let c = s.outline.map { ($0.0, 1 - $0.1) }
                precondition(match(draw(c, tilt: tilt)) == s && match(draw(c.reversed(), tilt: tilt)) == s, "\(s) \(tilt)")
            }
        }
        precondition(match(draw(ring(12), size: 0.05)) == nil && match([]) == nil && match(Array(repeating: CGPoint(x: 0, y: 0), count: 9)) == nil, "te klein")
        precondition(match(draw([(0, 0), (1, 0), (1, 1), (0.5, 0.2), (0, 1), (0.2, 0.5)])) == nil, "gekrabbel")
        precondition(match(draw([(1, 1), (0, 1), (1, 0), (0, 0)])) == .ess, "een hoekige S is geen Z")
        // Eigen voorbeeld: een trap hoort nergens bij, tot je hem leert
        let stairs = [(0.0, 0.0), (0.33, 0.0), (0.33, 0.5), (0.66, 0.5), (0.66, 1.0), (1.0, 1.0)]
        precondition(match(draw(stairs)) == nil, "trap onbekend")
        let own = unpack(pack(draw(stairs)) + "\n" + "1,2 kapot").map { (PadShape.own1, $0) }
        precondition(own.count == 1 && match(draw(stairs, tilt: 0.1), own: own) == .own1 && match(draw(ring(12)), own: own) == .circle, "geleerd")
    }
}
