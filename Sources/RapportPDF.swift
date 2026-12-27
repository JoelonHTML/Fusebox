import CoreGraphics
import CoreText
import Foundation

// MARK: - PDF-rapporten: lichte A4-opmaak met echte pagina's (Checkup en Netwerk; Mac en iPhone)
//
// Zelfde opzet als de Windows-versie (windows/src/Fusebox.Core/Reports/ReportPdf.cs): witte pagina, donkergrijze tekst, één
// accentkleur, dunne lichtgrijze lijnen, 44 pt marge. Bovenaan "In één oogopslag" (blokjes) en "Valt op" (gekleurde streepjes),
// daarna secties met tabellen, grafieken en feiten. Een cursor `y` loopt omlaag; past iets niet meer, dan begint een nieuwe pagina.
// Alles wordt eerst per pagina opgenomen en pas bij `data()` getekend, zodat de voettekst "Pagina 1 van 3" kan zeggen.
// Coördinaten: oorsprong linksboven, y omlaag, tekst op de basislijn (zoals op Windows).

/// Kleur 0…1.
struct RGB: Equatable, Sendable {
    let r, g, b: Double
    static func gray(_ v: Double) -> RGB { RGB(r: v, g: v, b: v) }
    /// Mengen met wit: 0 = wit, 1 = de kleur zelf.
    func tint(_ a: Double) -> RGB { RGB(r: 1 - (1 - r) * a, g: 1 - (1 - g) * a, b: 1 - (1 - b) * a) }
    var cg: CGColor { CGColor(red: r, green: g, blue: b, alpha: 1) }
}

/// Laagste / mediaan / gemiddelde / 95e percentiel / hoogste van de eindige waarden.
struct ReportStats: Equatable, Sendable {
    let count: Int
    let min, median, avg, p95, max: Double

    static func of(_ values: [Double]) -> ReportStats? {
        let v = values.filter(\.isFinite).sorted()
        guard let lo = v.first, let hi = v.last else { return nil }
        return ReportStats(count: v.count, min: lo, median: percentile(v, 0.5), avg: v.reduce(0, +) / Double(v.count), p95: percentile(v, 0.95), max: hi)
    }

    /// Lineair tussen de dichtstbijzijnde rangen van gesorteerde waarden.
    static func percentile(_ sorted: [Double], _ p: Double) -> Double {
        guard !sorted.isEmpty else { return .nan }
        let pos = p * Double(sorted.count - 1)
        let lo = Int(pos.rounded(.down)), hi = Swift.min(lo + 1, sorted.count - 1)
        return sorted[lo] + (sorted[hi] - sorted[lo]) * (pos - Double(lo))
    }
}

/// Eén blokje van "In één oogopslag": label, groot getal, kleine eenheid, een regel eronder.
struct ReportTile: Sendable {
    let label: String, value: String
    var unit = "", note = ""
}

/// Eén regel van "Valt op". level 0 = goed / ter info, 1 = het bekijken waard, 2 = een probleem.
struct ReportMark: Sendable {
    let level: Int, text: String
    var detail = ""
}

/// Een lijn in een grafiek: punten in de x-eenheid van de grafiek (y = .nan is een gat), vlak eronder, stippel, stip op het hoogste punt.
struct ReportSeries {
    let name: String, color: RGB
    let points: [(x: Double, y: Double)]
    var fill = true, dashed = false, markMax = false
}

final class ReportPDF {
    static let width = 595.0, height = 842.0
    static let ink = RGB.gray(0.13), soft = RGB.gray(0.40), faint = RGB.gray(0.58), gridLine = RGB.gray(0.88), card = RGB.gray(0.965)
    static let accent = RGB(r: 0.0, g: 0.42, b: 0.85), warn = RGB(r: 0.80, g: 0.42, b: 0.0)
    static let danger = RGB(r: 0.77, g: 0.12, b: 0.12), good = RGB(r: 0.05, g: 0.55, b: 0.30)
    static let m = 44.0, right = width - m, contentWidth = width - 2 * m
    private static let bottom = height - 64

    static func levelColor(_ level: Int) -> RGB { level >= 2 ? danger : level == 1 ? warn : good }

    /// Getal in een rapport: onder de 10 met hoogstens één decimaal ("2.5", "3"), daarboven heel; altijd met een punt.
    static func number(_ v: Double) -> String {
        guard v.isFinite else { return "–" }
        if abs(v) >= 10 { return String(Int(v.rounded())) }
        let r = (v * 10).rounded() / 10
        return r == r.rounded() ? String(Int(r)) : String(format: "%.1f", locale: Locale(identifier: "en_US_POSIX"), r)
    }

    private typealias Op = (CGContext) -> Void
    private var pages: [[Op]] = [[]]
    private var target: Int?   // nil = de laatste pagina; anders een eerdere (voettekst)
    private let scrub: (String) -> String
    private var fonts: [String: CTFont] = [:]
    /// Cursor: basislijn van de volgende regel, vanaf de bovenkant van de pagina.
    var y: Double
    var pageCount: Int { pages.count }

    /// `title` "Network report", `subtitle` datum · soort Mac (geen namen). Elke tekst gaat door `scrub`.
    init(title: String, subtitle: String, scrub: @escaping (String) -> String) {
        self.scrub = scrub
        y = Self.m + 4
        text(Self.m, y + 6, "Fusebox", 10, Self.accent, bold: true)
        y += 30
        text(Self.m, y, s(title), 20, Self.ink, bold: true)
        y += 16
        for l in wrap(s(subtitle), 9, Self.contentWidth) { text(Self.m, y, l, 9, Self.soft); y += 12 }
        y += 4
        line(Self.m, y, Self.right, y, Self.gridLine, 0.75)
        y += 14
    }

    private func s(_ t: String) -> String { scrub(t) }

    /// Nieuwe pagina als `h` punten niet meer passen.
    func need(_ h: Double) {
        if y + h <= Self.bottom { return }
        pages.append([])
        y = Self.m
    }

    func gap(_ h: Double) { y += h }

    // MARK: Tekst meten

    private func font(_ size: Double, _ bold: Bool) -> CTFont {
        let key = "\(size)\(bold)"
        if let f = fonts[key] { return f }
        let f = CTFontCreateUIFontForLanguage(bold ? .emphasizedSystem : .system, CGFloat(size), nil)
            ?? CTFontCreateWithName("Helvetica" as CFString, CGFloat(size), nil)
        fonts[key] = f
        return f
    }

    private func ctLine(_ t: String, _ size: Double, _ color: RGB, _ bold: Bool) -> CTLine {
        let attrs: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font(size, bold),
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): color.cg,
        ]
        return CTLineCreateWithAttributedString(NSAttributedString(string: t, attributes: attrs) as CFAttributedString)
    }

    func textWidth(_ t: String, _ size: Double, bold: Bool = false) -> Double {
        t.isEmpty ? 0 : Double(CTLineGetTypographicBounds(ctLine(t, size, Self.ink, bold), nil, nil, nil))
    }

    /// Inkorten met "…" tot het in `w` past.
    func fit(_ t: String, _ size: Double, _ w: Double, bold: Bool = false) -> String {
        if textWidth(t, size, bold: bold) <= w { return t }
        var c = t
        while !c.isEmpty && textWidth(c + "…", size, bold: bold) > w { c.removeLast() }
        return c + "…"
    }

    /// Woorden over regels verdelen; een regeleinde begint een nieuwe regel; een te lang woord wordt ingekort.
    func wrap(_ t: String, _ size: Double, _ w: Double, bold: Bool = false) -> [String] {
        guard !t.isEmpty else { return [] }
        var out: [String] = []
        for para in t.components(separatedBy: "\n") {
            var cur = ""
            for word in para.split(separator: " ") {
                let next = cur.isEmpty ? String(word) : cur + " " + word
                if cur.isEmpty || textWidth(next, size, bold: bold) <= w { cur = next } else { out.append(cur); cur = String(word) }
            }
            out.append(cur)
        }
        return out.map { fit($0, size, w, bold: bold) }
    }

    // MARK: Tekenen (opgenomen per pagina)

    private func add(_ op: @escaping Op) { pages[target ?? pages.count - 1].append(op) }

    func text(_ x: Double, _ y: Double, _ t: String, _ size: Double, _ color: RGB, bold: Bool = false) {
        guard !t.isEmpty else { return }
        let l = ctLine(t, size, color, bold)
        add { ctx in ctx.textPosition = CGPoint(x: x, y: y); CTLineDraw(l, ctx) }
    }

    func textRight(_ x: Double, _ y: Double, _ t: String, _ size: Double, _ color: RGB, bold: Bool = false) {
        text(x - textWidth(t, size, bold: bold), y, t, size, color, bold: bold)
    }

    func textCenter(_ x: Double, _ y: Double, _ t: String, _ size: Double, _ color: RGB, bold: Bool = false) {
        text(x - textWidth(t, size, bold: bold) / 2, y, t, size, color, bold: bold)
    }

    func line(_ x1: Double, _ y1: Double, _ x2: Double, _ y2: Double, _ color: RGB, _ width: Double, dashed: Bool = false) {
        add { ctx in
            ctx.saveGState()
            ctx.setStrokeColor(color.cg); ctx.setLineWidth(CGFloat(width))
            if dashed { ctx.setLineDash(phase: 0, lengths: [3, 2]) }
            ctx.move(to: CGPoint(x: x1, y: y1)); ctx.addLine(to: CGPoint(x: x2, y: y2)); ctx.strokePath()
            ctx.restoreGState()
        }
    }

    /// Rechthoek (afgerond), gevuld en/of met rand.
    func rect(_ x: Double, _ y: Double, _ w: Double, _ h: Double, _ fill: RGB?, stroke: RGB? = nil, radius: Double = 0) {
        let w = Swift.max(w, 0), h = Swift.max(h, 0)
        guard w > 0, h > 0 else { return }
        let r = Swift.max(0, Swift.min(radius, w / 2, h / 2))
        let path = CGPath(roundedRect: CGRect(x: x, y: y, width: w, height: h), cornerWidth: CGFloat(r), cornerHeight: CGFloat(r), transform: nil)
        add { ctx in
            ctx.saveGState()
            if let fill { ctx.setFillColor(fill.cg); ctx.addPath(path); ctx.fillPath() }
            if let stroke { ctx.setStrokeColor(stroke.cg); ctx.setLineWidth(0.75); ctx.addPath(path); ctx.strokePath() }
            ctx.restoreGState()
        }
    }

    func dot(_ cx: Double, _ cy: Double, _ r: Double, _ color: RGB) {
        add { ctx in
            ctx.saveGState(); ctx.setFillColor(color.cg)
            ctx.fillEllipse(in: CGRect(x: cx - r, y: cy - r, width: 2 * r, height: 2 * r))
            ctx.restoreGState()
        }
    }

    func polygon(_ pts: [(x: Double, y: Double)], _ color: RGB) {
        guard pts.count > 2 else { return }
        add { ctx in
            ctx.saveGState(); ctx.setFillColor(color.cg)
            ctx.addLines(between: pts.map { CGPoint(x: $0.x, y: $0.y) }); ctx.closePath(); ctx.fillPath()
            ctx.restoreGState()
        }
    }

    func polyline(_ pts: [(x: Double, y: Double)], _ color: RGB, _ width: Double, dashed: Bool = false) {
        guard pts.count > 1 else { return }
        add { ctx in
            ctx.saveGState()
            ctx.setStrokeColor(color.cg); ctx.setLineWidth(CGFloat(width)); ctx.setLineJoin(.round); ctx.setLineCap(.round)
            if dashed { ctx.setLineDash(phase: 0, lengths: [3, 2]) }
            ctx.addLines(between: pts.map { CGPoint(x: $0.x, y: $0.y) }); ctx.strokePath()
            ctx.restoreGState()
        }
    }

    // MARK: Tekstblokken

    func section(_ title: String) {
        need(130)   // titel plus het begin van wat volgt: nooit een losse titel onderaan
        y += 18
        text(Self.m, y, s(title), 12.5, Self.ink, bold: true)
        y += 7
        line(Self.m, y, Self.right, y, Self.gridLine, 0.75)
        y += 14
    }

    func paragraph(_ t: String, size: Double = 9.5, color: RGB = ReportPDF.ink, indent: Double = 0) {
        for l in wrap(s(t), size, Self.contentWidth - indent) {
            need(size + 4)
            text(Self.m + indent, y, l, size, color)
            y += size + 3.5
        }
        y += 2
    }

    /// Gekleurde stip en een zin over meer regels (bevindingen, tips, crashes); `detail` kleiner eronder.
    func bullet(_ t: String, _ dotColor: RGB, detail: String = "") {
        let lines = wrap(s(t), 9.5, Self.contentWidth - 16)
        need(Double(lines.count) * 13 + 4)
        dot(Self.m + 3.5, y - 3.2, 2.8, dotColor)
        for l in lines { text(Self.m + 14, y, l, 9.5, Self.ink); y += 13 }
        for l in wrap(s(detail), 8.5, Self.contentWidth - 16) { need(12); text(Self.m + 14, y, l, 8.5, Self.soft); y += 11.5 }
        y += 3
    }

    // MARK: De twee vakken bovenaan

    /// Score-badge met kop en toelichting (Checkup).
    func score(_ score: String, level: Int, headline: String, detail: String) {
        let lines = wrap(s(headline), 12, Self.contentWidth - 90, bold: true)
        let dl = wrap(s(detail), 9, Self.contentWidth - 90)
        let h = Swift.max(56, Double(lines.count) * 15 + Double(dl.count) * 12 + 16)
        need(h + 12)
        let c = Self.levelColor(level)
        rect(Self.m, y, 70, h, c.tint(0.10), radius: 10)
        let sw = textWidth(score, 26, bold: true), w = sw + textWidth("/10", 10)
        text(Self.m + 35 - w / 2, y + h / 2 + 9, score, 26, c, bold: true)
        text(Self.m + 35 - w / 2 + sw, y + h / 2 + 9, "/10", 10, Self.soft)
        var ty = y + (h - Double(lines.count) * 15 - Double(dl.count) * 12) / 2 + 11
        for l in lines { text(Self.m + 86, ty, l, 12, Self.ink, bold: true); ty += 15 }
        for l in dl { text(Self.m + 86, ty, l, 9, Self.soft); ty += 12 }
        y += h + 12
    }

    /// "In één oogopslag": blokjes in een licht gekleurd vak, drie per rij.
    func glance(_ title: String, subtitle: String, _ tiles: [ReportTile]) {
        guard !tiles.isEmpty else { return }
        let rows = (tiles.count + 2) / 3
        let h = 42 + Double(rows) * 50
        need(h + 10)
        rect(Self.m, y, Self.contentWidth, h, Self.accent.tint(0.06), stroke: Self.accent.tint(0.25), radius: 10)
        head(title, subtitle, color: Self.accent)
        let colW = (Self.contentWidth - 28) / 3
        for (i, t) in tiles.enumerated() {
            let x = Self.m + 14 + Double(i % 3) * colW, ty = y + 40 + Double(i / 3) * 50
            text(x, ty, fit(s(t.label), 8.5, colW - 8), 8.5, Self.soft)
            let value = fit(s(t.value), 17, colW - 30, bold: true)
            text(x, ty + 20, value, 17, Self.ink, bold: true)
            if !t.unit.isEmpty { text(x + textWidth(value, 17, bold: true) + 3, ty + 20, s(t.unit), 9, Self.soft) }
            if !t.note.isEmpty { text(x, ty + 32, fit(s(t.note), 7.5, colW - 8), 7.5, Self.faint) }
        }
        y += h + 10
    }

    /// "Valt op": de opvallende waarden, belangrijkste eerst, elk met een kleurstreepje. Lege lijst = één groene regel `nothing`.
    func standsOut(_ title: String, subtitle: String, _ marks: [ReportMark], nothing: String) {
        let list = marks.isEmpty ? [ReportMark(level: 0, text: nothing)] : marks
        let wrapped = list.map { ($0, wrap(s($0.text), 9.5, Self.contentWidth - 44), wrap(s($0.detail), 8.5, Self.contentWidth - 44)) }
        var h = 36 + wrapped.reduce(0) { $0 + Double($1.1.count) * 12.5 + Double($1.2.count) * 11 + 5 } + 6
        need(Swift.min(h, Self.bottom - Self.m) + 10)
        let top = y
        if y + h > Self.bottom { h = Self.bottom - y }   // een heel lange lijst wordt afgekapt (nooit meer dan een pagina)
        rect(Self.m, y, Self.contentWidth, h, Self.card, radius: 10)
        head(title, subtitle, color: Self.ink)
        var ly = y + 40
        for (mark, lines, detail) in wrapped {
            if ly + Double(lines.count) * 12.5 > top + h { break }
            rect(Self.m + 14, ly - 8.5, 4, 10 + Double(lines.count - 1) * 12.5, Self.levelColor(mark.level), radius: 2)
            for l in lines { text(Self.m + 26, ly, l, 9.5, Self.ink); ly += 12.5 }
            for l in detail { text(Self.m + 26, ly, l, 8.5, Self.soft); ly += 11 }
            ly += 5
        }
        y = top + h + 10
    }

    /// Titel en ondertitel op één regel bovenin een vak.
    private func head(_ title: String, _ subtitle: String, color: RGB) {
        let t = s(title), tw = textWidth(t, 11.5, bold: true)
        text(Self.m + 14, y + 20, t, 11.5, color, bold: true)
        text(Self.m + 14 + tw + 8, y + 20, fit(s(subtitle), 8.5, Self.contentWidth - 40 - tw), 8.5, Self.soft)
    }

    // MARK: Feiten en tabellen

    /// Sleutel/waarde in twee kolommen; een waarde die niet in een halve breedte past krijgt een hele regel.
    func facts(_ list: [(key: String, value: String)]) {
        let colW = (Self.contentWidth - 20) / 2, keyW = 118.0
        var col = 0
        for (key, value) in list {
            let v = s(value)
            let wide = textWidth(v, 9.5) > colW - keyW
            if col == 1 && wide { col = 0; y += 15 }
            if col == 0 { need(15) }
            let x = Self.m + Double(col) * (colW + 20)
            text(x, y, fit(s(key), 8.5, keyW - 6), 8.5, Self.soft)
            text(x + keyW, y, fit(v, 9.5, (wide ? Self.contentWidth : colW) - keyW), 9.5, Self.ink)
            if wide || col == 1 { col = 0; y += 15 } else { col = 1 }
        }
        y += col == 1 ? 19 : 4
    }

    /// Tabel. `widths` = delen van de inhoudsbreedte; `align` per kolom "L" of "R" (standaard: eerste links, getallen rechts).
    func table(_ head: [String], _ rows: [[String]], widths: [Double], align: String? = nil) {
        guard !rows.isEmpty else { return }
        let al = Array(align ?? ("L" + String(repeating: "R", count: widths.count - 1)))
        var xs = [Self.m]
        for w in widths { xs.append(xs[xs.count - 1] + w * Self.contentWidth) }
        func row(_ cells: [String], _ size: Double, _ color: RGB) {
            for c in 0..<Swift.min(cells.count, widths.count) {
                let t = fit(s(cells[c]), size, xs[c + 1] - xs[c] - 6)
                if c < al.count && al[c] == "L" { text(xs[c] + (c > 0 ? 12 : 0), y, t, size, color) }   // ruimte na een rechts uitgelijnd getal
                else { textRight(xs[c + 1], y, t, size, color) }
            }
        }
        need(20 + Double(Swift.min(rows.count, 3)) * 16)
        row(head, 8, Self.soft)
        y += 5
        line(Self.m, y, Self.right, y, RGB.gray(0.80), 0.6)
        y += 12
        for r in rows {
            need(16)
            row(r, 9.5, Self.ink)
            y += 5
            line(Self.m, y, Self.right, y, Self.gridLine, 0.4)
            y += 11
        }
        y += 4
    }

    // MARK: Grafieken

    /// "Mooie" stap (1, 2, 2,5 of 5 × 10^k) voor ongeveer `parts` stukken tot `max`.
    static func niceStep(_ max: Double, parts: Int = 4) -> Double {
        guard max > 0, max.isFinite else { return 1 }
        let raw = max / Double(parts), exp = pow(10, (log10(raw)).rounded(.down)), f = raw / exp
        return (f <= 1 ? 1 : f <= 2 ? 2 : f <= 2.5 ? 2.5 : f <= 5 ? 5 : 10) * exp
    }

    /// Tijd-as in minuten vanaf `from`: elke 3 uur ("15:00") tot anderhalve dag, anders elke middernacht ("di 17").
    static func timeTicks(from: Date, to: Date, calendar: Calendar = .current, locale: Locale = .current) -> [(x: Double, label: String)] {
        var out: [(x: Double, label: String)] = []
        let f = DateFormatter(); f.calendar = calendar; f.timeZone = calendar.timeZone
        if to.timeIntervalSince(from) <= 36 * 3600 {
            f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "HH:mm"
            let day = calendar.startOfDay(for: from), h = calendar.component(.hour, from: from) / 3 * 3
            var t = calendar.date(byAdding: .hour, value: h, to: day) ?? from
            while t <= to {
                if t >= from { out.append((x: t.timeIntervalSince(from) / 60, label: f.string(from: t))) }
                t = calendar.date(byAdding: .hour, value: 3, to: t) ?? to.addingTimeInterval(1)
            }
        } else {
            f.locale = locale; f.setLocalizedDateFormatFromTemplate("EEE d")
            var t = calendar.startOfDay(for: from)
            while t <= to {
                if t >= from { out.append((x: t.timeIntervalSince(from) / 60, label: f.string(from: t))) }
                t = calendar.date(byAdding: .day, value: 1, to: t) ?? to.addingTimeInterval(1)
            }
        }
        return out
    }

    /// Minuutpunten (x in minuten) met een gat (.nan) waar langer dan `gap` minuten niets gemeten is (Mac uit of in slaap).
    static func gaps(_ pts: [(x: Double, y: Double)], over gap: Double = 5) -> [(x: Double, y: Double)] {
        var out: [(x: Double, y: Double)] = []
        for p in pts {
            if let last = out.last, p.x - last.x > gap { out.append((x: last.x + 0.01, y: .nan)) }
            out.append(p)
        }
        return out
    }

    /// Veel punten → hoogstens `buckets` gemiddelden langs x; een leeg vak wordt een gat (Mac uit of in slaap).
    static func bucket(_ pts: [(x: Double, y: Double)], _ x0: Double, _ x1: Double, buckets: Int = 360) -> [(x: Double, y: Double)] {
        guard pts.count > buckets, x1 > x0 else { return pts }
        var sum = [Double](repeating: 0, count: buckets), n = [Int](repeating: 0, count: buckets)
        for p in pts where p.y.isFinite {
            let b = Swift.min(Swift.max(Int((p.x - x0) / (x1 - x0) * Double(buckets)), 0), buckets - 1)
            sum[b] += p.y; n[b] += 1
        }
        var out: [(x: Double, y: Double)] = []
        for b in 0..<buckets { out.append((x: x0 + (Double(b) + 0.5) * (x1 - x0) / Double(buckets), y: n[b] > 0 ? sum[b] / Double(n[b]) : .nan)) }
        return out
    }

    /// Lijn/vlak-grafiek met rasterlijnen, y-labels, x-labels en een legenda. `yMax` nil = afgerond vanaf de data. y = .nan breekt de lijn.
    func chart(_ title: String, x0: Double, x1: Double, ticks: [(x: Double, label: String)], yLabel: (Double) -> String,
               _ series: [ReportSeries], yMax: Double? = nil, height: Double = 110, caption: String = "") {
        let all = series.flatMap { Self.bucket($0.points, x0, x1).map(\.y) }.filter(\.isFinite)   // as van wat getekend wordt (gemiddelde per stukje), niet van één uitschieter
        guard let hi = all.max() else { return }
        need(height + 46)
        chartHead(title, series.map { (name: $0.name, color: $0.color, dashed: $0.dashed) })
        var step = Self.niceStep(yMax ?? hi)
        let top = yMax ?? Swift.max(step, (hi / step - 1e-9).rounded(.up) * step)
        if yMax != nil { step = Self.niceStep(top) }
        let px0 = Self.m + 38, px1 = Self.right - 4, py0 = y, py1 = y + height
        func X(_ x: Double) -> Double { px0 + (x - x0) / Swift.max(x1 - x0, 1e-9) * (px1 - px0) }
        func Yv(_ v: Double) -> Double { py1 - Swift.min(Swift.max(v / top, 0), 1.04) * height }
        grid(px0, px1, py0, py1, top, step, yLabel)
        for t in ticks where t.x >= x0 && t.x <= x1 { textCenter(X(t.x), py1 + 11, s(t.label), 7.5, Self.faint) }

        for sr in series {
            let pts = Self.bucket(sr.points, x0, x1)
            var seg: [(x: Double, y: Double)] = []
            func flush() {
                if seg.count == 1 { dot(seg[0].x, seg[0].y, 1.2, sr.color) }
                else if seg.count > 1 {
                    if sr.fill {
                        var area = seg
                        area.insert((x: seg[0].x, y: py1), at: 0)
                        area.append((x: seg[seg.count - 1].x, y: py1))
                        polygon(area, sr.color.tint(0.14))
                    }
                    polyline(seg, sr.color, 1.1, dashed: sr.dashed)
                }
                seg = []
            }
            for p in pts {
                if !p.y.isFinite { flush(); continue }
                seg.append((x: X(p.x), y: Yv(p.y)))
            }
            flush()
            if sr.markMax, let peak = pts.filter({ $0.y.isFinite }).max(by: { $0.y < $1.y }) {   // op de getekende lijn
                let dx = X(peak.x), dy = Yv(peak.y)
                dot(dx, dy, 2.6, RGB.gray(1)); dot(dx, dy, 1.9, sr.color)
                let t = yLabel(peak.y), tw = textWidth(t, 7.5, bold: true)
                text(Swift.min(Swift.max(dx - tw / 2, px0), px1 - tw), Swift.max(dy - 5, py0 + 2), t, 7.5, Self.ink, bold: true)
            }
        }
        y = py1 + 24
        if !caption.isEmpty { text(px0, y, fit(s(caption), 7.5, px1 - px0), 7.5, Self.faint); y += 12 }
        y += 12
    }

    private func chartHead(_ title: String, _ legend: [(name: String, color: RGB, dashed: Bool)]) {
        text(Self.m, y, s(title), 10, Self.ink, bold: true)
        var x = Self.right
        for l in legend.reversed() where !l.name.isEmpty {
            let n = s(l.name)
            x -= textWidth(n, 8)
            text(x, y, n, 8, Self.soft)
            x -= 18
            line(x, y - 3, x + 13, y - 3, l.color, 1.6, dashed: l.dashed)
            x -= 12
        }
        y += 12
    }

    private func grid(_ px0: Double, _ px1: Double, _ py0: Double, _ py1: Double, _ top: Double, _ step: Double, _ yLabel: (Double) -> String) {
        var v = 0.0
        while v <= top + step / 1000 {
            let gy = py1 - v / top * (py1 - py0)
            line(px0, gy, px1, gy, v == 0 ? RGB.gray(0.78) : Self.gridLine, v == 0 ? 0.6 : 0.4)
            textRight(px0 - 5, gy + 2.5, s(yLabel(v)), 7.5, Self.faint)
            v += step
        }
    }

    /// Staafjes, één groep per label (één staaf per reeks); `highlight` = groep in de accentkleur.
    func bars(_ title: String, labels: [String], _ series: [(name: String, color: RGB, values: [Double])], yLabel: (Double) -> String,
              labelEvery: Int = 1, highlight: Int? = nil, height: Double = 90, valueOnTop: Bool = false, caption: String = "") {
        let n = labels.count
        let all = series.flatMap(\.values).filter(\.isFinite)
        guard n > 0, let hi = all.max(), hi > 0 else { return }
        need(height + 46)
        chartHead(title, series.count > 1 ? series.map { (name: $0.name, color: $0.color, dashed: false) } : [])
        let step = Self.niceStep(hi), top = Swift.max(step, (hi / step - 1e-9).rounded(.up) * step)
        let px0 = Self.m + 38, px1 = Self.right - 4, py0 = y + (valueOnTop ? 8 : 0), py1 = y + height
        grid(px0, px1, py0, py1, top, step, yLabel)
        let slot = (px1 - px0) / Double(n), barW = Swift.min(28, slot * 0.7 / Double(series.count))
        for i in 0..<n {
            let gx = px0 + Double(i) * slot + (slot - barW * Double(series.count)) / 2
            for (k, sr) in series.enumerated() where i < sr.values.count {
                let v = sr.values[i]
                guard v.isFinite, v > 0 else { continue }
                let h = v / top * (py1 - py0)
                rect(gx + Double(k) * barW + 0.5, py1 - h, barW - 1, h, highlight == i && k == 0 ? Self.accent : sr.color, radius: Swift.min(2, barW / 3))
                if valueOnTop { textCenter(gx + (Double(k) + 0.5) * barW, py1 - h - 3, s(yLabel(v)), 6.5, Self.soft) }
            }
            if i % Swift.max(labelEvery, 1) == 0 { textCenter(px0 + (Double(i) + 0.5) * slot, py1 + 11, s(labels[i]), 7.5, Self.faint) }
        }
        y = py1 + 24
        if !caption.isEmpty { text(px0, y, fit(s(caption), 7.5, px1 - px0), 7.5, Self.faint); y += 12 }
        y += 12
    }

    /// Liggende balkjes: naam, balk naar verhouding van de grootste, waarde rechts (top-apps).
    func hbars(_ title: String, _ rows: [(label: String, value: Double, text: String)], _ color: RGB) {
        guard !rows.isEmpty else { return }
        need(22 + Double(Swift.min(rows.count, 3)) * 16)
        text(Self.m, y, s(title), 10, Self.ink, bold: true)
        y += 14
        let mx = Swift.max(rows.map(\.value).max() ?? 0, 1e-9), lx = Self.m + 150, rx = Self.right - 64
        for r in rows {
            need(16)
            text(Self.m, y, fit(s(r.label), 9, 144), 9, Self.ink)
            rect(lx, y - 7, rx - lx, 7, RGB.gray(0.94), radius: 3.5)
            rect(lx, y - 7, Swift.max(3.5, (rx - lx) * Swift.min(Swift.max(r.value / mx, 0), 1)), 7, color, radius: 3.5)
            textRight(Self.right, y, s(r.text), 9, Self.ink, bold: true)
            y += 16
        }
        y += 6
    }

    /// Een balk over de periode met gekleurde stukken (drukke momenten) en stippen (pieken); ook gebruikt als schaal (wifi-signaal).
    func timeline(_ title: String, x0: Double, x1: Double, ticks: [(x: Double, label: String)],
                  spans: [(from: Double, to: Double, color: RGB)], dots: [(x: Double, color: RGB)], legend: [(name: String, color: RGB)]) {
        need(54)
        chartHead(title, legend.map { (name: $0.name, color: $0.color, dashed: false) })
        let px0 = Self.m + 38, px1 = Self.right - 4, ty = y + 6
        func X(_ x: Double) -> Double { px0 + Swift.min(Swift.max((x - x0) / Swift.max(x1 - x0, 1e-9), 0), 1) * (px1 - px0) }
        rect(px0, ty, px1 - px0, 10, RGB.gray(0.95), radius: 5)
        for sp in spans { rect(X(sp.from), ty, Swift.max(2.5, X(sp.to) - X(sp.from)), 10, sp.color, radius: 1.5) }
        for d in dots { dot(X(d.x), ty + 5, 3.2, RGB.gray(1)); dot(X(d.x), ty + 5, 2.4, d.color) }
        for t in ticks where t.x >= x0 && t.x <= x1 {
            line(X(t.x), ty + 11, X(t.x), ty + 14, RGB.gray(0.8), 0.4)
            textCenter(X(t.x), ty + 23, s(t.label), 7.5, Self.faint)
        }
        y = ty + 36
    }

    // MARK: Afronden

    /// Voettekst op elke pagina ("Fusebox · Network report · datum" links, "Page 1 of 2" rechts) en de privacyregel onderaan pagina 1.
    func finish(footer: String, note: String) {
        let n = pages.count
        for i in 0..<n {
            let fy = Self.height - 30
            target = i
            if i == 0 && !note.isEmpty {
                dot(Self.m + 3, fy - 19.5, 2.2, Self.good)
                text(Self.m + 10, fy - 17, fit(s(note), 8, Self.contentWidth - 10), 8, Self.soft)
            }
            line(Self.m, fy - 10, Self.right, fy - 10, Self.gridLine, 0.5)
            text(Self.m, fy, fit(s(footer), 7.5, Self.contentWidth - 80), 7.5, Self.faint)
            textRight(Self.right, fy, L("Page \(i + 1) of \(n)"), 7.5, Self.faint)
        }
        target = nil
    }

    /// Het PDF-bestand; leeg als CoreGraphics het niet kon maken.
    func data(title: String) -> Data {
        let out = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: Self.width, height: Self.height)
        let info = [kCGPDFContextTitle as String: s(title), kCGPDFContextCreator as String: "Fusebox"] as CFDictionary
        guard let consumer = CGDataConsumer(data: out as CFMutableData), let ctx = CGContext(consumer: consumer, mediaBox: &box, info) else { return Data() }
        for ops in pages {
            ctx.beginPDFPage(nil)
            ctx.saveGState()
            ctx.translateBy(x: 0, y: CGFloat(Self.height)); ctx.scaleBy(x: 1, y: -1)   // oorsprong linksboven
            ctx.textMatrix = CGAffineTransform(scaleX: 1, y: -1)                       // tekst weer rechtop
            for op in ops { op(ctx) }
            ctx.restoreGState()
            ctx.endPDFPage()
        }
        ctx.closePDF()
        return out as Data
    }

    /// Schrijven naar `url`; false = mislukt.
    func write(to url: URL, title: String) -> Bool {
        let d = data(title: title)
        guard !d.isEmpty else { return false }
        do { try d.write(to: url, options: .atomic); return true } catch { return false }
    }

    // MARK: Zelftest

    static func selfTest() {
        let sm = ReportStats.of([5, 1, .nan, 3, 2, 4])!
        precondition(sm.count == 5 && sm.min == 1 && sm.max == 5 && sm.median == 3 && sm.avg == 3 && abs(sm.p95 - 4.8) < 1e-9, "summary \(sm)")
        precondition(ReportStats.of([.nan, .infinity]) == nil && ReportStats.of([]) == nil && ReportStats.of([7])?.p95 == 7, "lege summary")
        precondition(niceStep(100) == 25 && niceStep(8) == 2 && niceStep(37) == 10 && niceStep(0) == 1 && niceStep(.nan) == 1, "niceStep")
        var many: [(x: Double, y: Double)] = []
        for i in 0..<1000 { many.append((x: Double(i), y: i < 500 ? 1.0 : .nan)) }
        let b = bucket(many, 0, 1000, buckets: 10)
        precondition(b.count == 10 && b[0].y == 1 && b[4].y == 1 && b[5].y.isNaN && abs(b[0].x - 50) < 1e-9, "bucket")
        precondition(bucket([(0, 1), (1, 2)], 0, 1).count == 2, "weinig punten blijven")
        let g = gaps([(0, 1), (1, 2), (6, 3), (300, 4), (301, 5)])
        precondition(g.map(\.y.isNaN) == [false, false, false, true, false, false] && g[3].x > 6 && g[3].x < 300 && gaps([]).isEmpty, "gat in de lijn \(g)")
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "Europe/Amsterdam")!
        let from = cal.date(from: DateComponents(year: 2026, month: 11, day: 16, hour: 8, minute: 20))!
        let day = timeTicks(from: from, to: from.addingTimeInterval(7 * 3600), calendar: cal)
        precondition(day.map(\.label) == ["09:00", "12:00", "15:00"] && abs(day[0].x - 40) < 1e-9, "ticks dag \(day.map(\.label))")
        precondition(timeTicks(from: from, to: from.addingTimeInterval(6.5 * 86_400), calendar: cal).count == 6, "ticks week")
        precondition(RGB.gray(0).tint(0.1) == RGB.gray(0.9) && levelColor(2) == danger && levelColor(0) == good, "kleur")

        // Hele rapport: tekst afbreken, pagina's, voettekst, en een echt PDF-bestand (CoreGraphics/CoreText)
        let doc = ReportPDF(title: "Test report", subtitle: "Mon 16 Nov · user secret", scrub: { $0.replacingOccurrences(of: "secret", with: "…") })
        precondition(doc.wrap("one two three four five six", 9.5, doc.textWidth("one two three", 9.5) + 1).first == "one two three", "wrap")
        precondition(doc.wrap("", 9.5, 100).isEmpty && doc.wrap("a\nb", 9.5, 100) == ["a", "b"], "wrap regels")
        precondition(doc.fit(String(repeating: "W", count: 200), 9, 50).hasSuffix("…") && doc.fit("ok", 9, 50) == "ok", "fit")
        doc.score("7", level: 1, headline: "Busy now and then", detail: "Measured: 5h")
        doc.glance("At a glance", subtitle: "typical", [ReportTile(label: "CPU", value: "12", unit: "%", note: "95% below 40%")])
        doc.standsOut("Stands out", subtitle: "", [], nothing: "Nothing unusual.")
        doc.section("Graphs")
        var curve: [(x: Double, y: Double)] = []
        for i in 0...100 { curve.append((x: Double(i), y: Double(i % 30))) }
        doc.chart("CPU", x0: 0, x1: 100, ticks: [(x: 0, label: "0"), (x: 50, label: "50")], yLabel: pct, [ReportSeries(name: "CPU", color: accent, points: curve, markMax: true)], yMax: 100)
        doc.bars("By hour", labels: (0..<24).map { String($0) }, [("CPU", accent, (0..<24).map { Double($0) })], yLabel: pct, labelEvery: 2, highlight: 23)
        doc.hbars("Top", [("App", 10, "10%"), ("Other", 0, "0%")], accent)
        doc.timeline("When", x0: 0, x1: 10, ticks: [], spans: [(1, 2, accent)], dots: [(5, warn)], legend: [("Busy", accent)])
        for i in 0..<120 { doc.bullet("Finding \(i) with a long sentence that wraps over more than one line in the report, to fill pages.", warn) }
        doc.table(["A", "B"], [["x", "1"]], widths: [0.5, 0.5])
        doc.facts([("Key", "Value"), ("Long", String(repeating: "word ", count: 30))])
        precondition(doc.pageCount >= 3, "pagina's \(doc.pageCount)")
        doc.finish(footer: "Fusebox · Test", note: "Contains no names.")
        let pdf = doc.data(title: "Test")
        precondition(pdf.count > 1000 && pdf.starts(with: Array("%PDF".utf8)), "pdf-bestand")
        let parsed = CGDataProvider(data: pdf as CFData).flatMap { CGPDFDocument($0) }
        precondition(parsed?.numberOfPages == doc.pageCount, "pagina's in het bestand")
        print("rapport-pdf ok")
    }
}
