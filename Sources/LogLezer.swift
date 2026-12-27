import Foundation

// MARK: - CSV-logs zuinig lezen: rechtstreeks over de bytes, zonder per veld een Substring te maken.
// Voor de grote daglogs (meterkast-*.csv en apps-*.csv, 1–3 MB per dag).

/// Eén regel van een log. Alleen geldig binnen de `row`-closure van `read`.
final class LogRow {
    /// De eerste 16 tekens van een tijd ("yyyy-MM-dd HH:mm"), snel te vergelijken.
    struct Minute: Equatable { let a: UInt64, b: UInt64 }

    private var line: UnsafeBufferPointer<UInt8>
    private var ends: [Int] = []   // positie van de komma (of het regeleinde) achter elk veld

    private init(_ line: UnsafeBufferPointer<UInt8>) { self.line = line }

    /// Eerste niet-lege regel → `header` (kolomnaam → plaats; geeft onwaar om te stoppen), elke volgende niet-lege regel → `row`.
    static func read(_ text: String, header: ([String: Int]) -> Bool, row: (LogRow) -> Void) {
        var text = text
        text.withUTF8 { b in
            let r = LogRow(b)
            var i = 0, first = true
            while i < b.count {
                let end = b[i...].firstIndex(of: 10) ?? b.count
                let stop = end > i && b[end - 1] == 13 ? end - 1 : end   // Windows-regeleinde
                if stop > i {
                    r.set(UnsafeBufferPointer(rebasing: b[i..<stop]))
                    if first { first = false; if !header(r.columns) { return } } else { row(r) }
                }
                i = end + 1
            }
        }
    }

    private func set(_ l: UnsafeBufferPointer<UInt8>) {
        line = l
        ends.removeAll(keepingCapacity: true)
        for i in 0..<l.count where l[i] == 44 { ends.append(i) }
        ends.append(l.count)
    }

    var count: Int { ends.count }
    /// Deze regel als kopregel.
    var columns: [String: Int] {
        var out: [String: Int] = [:]
        for i in 0..<count { out[string(i)] = i }
        return out
    }

    private func bytes(_ i: Int) -> UnsafeBufferPointer<UInt8> {
        UnsafeBufferPointer(rebasing: line[(i == 0 ? 0 : ends[i - 1] + 1)..<ends[i]])
    }
    func string(_ i: Int) -> String { i < count ? String(decoding: bytes(i), as: UTF8.self) : "" }

    private static let pow10: [Double] = (0...15).map { Foundation.pow(10, Double($0)) }

    /// Zelfde uitkomst als Double(tekst), ook voor leeg, "off" en "nan"; gewone getallen ("12.5") zonder String ertussen.
    func double(_ i: Int?) -> Double? {
        guard let i, i < count else { return nil }
        let f = bytes(i)
        guard !f.isEmpty else { return nil }
        let neg = f[0] == 45
        var n: UInt64 = 0, digits = 0, frac = 0, dot = false
        for c in f.dropFirst(neg ? 1 : 0) {
            if c >= 48 && c <= 57 && digits < 15 { n = n * 10 + UInt64(c - 48); digits += 1; if dot { frac += 1 } }
            else if c == 46 && !dot { dot = true }
            else { return Double(string(i)) }
        }
        guard digits > 0, !dot || frac > 0 else { return Double(string(i)) }
        let v = Double(n) / Self.pow10[frac]   // ≤ 15 cijfers: precies afgerond, dus gelijk aan Double("…")
        return neg ? -v : v
    }

    /// Minuut van een tijdveld; nil als het korter is dan "yyyy-MM-dd HH:mm".
    func minute(_ i: Int) -> Minute? {
        guard i < count, case let f = bytes(i), f.count >= 16 else { return nil }
        let raw = UnsafeRawBufferPointer(f)
        return Minute(a: raw.loadUnaligned(as: UInt64.self), b: raw.loadUnaligned(fromByteOffset: 8, as: UInt64.self))
    }

    /// Twee cijfers op deze plek in een veld, onder de 60 (minuten, seconden), met een dubbele punt ervoor.
    fileprivate func sixty(_ i: Int, at o: Int) -> Int? {
        let f = bytes(i)
        guard f.count >= o + 2, f[o - 1] == 58, (48...53).contains(f[o]), (48...57).contains(f[o + 1]) else { return nil }
        return Int(f[o] - 48) * 10 + Int(f[o + 1] - 48)
    }
}

/// Tijdteksten → Date. Een DateFormatter kost ~70 µs per regel; die rekent hier alleen het begin van elk uur uit
/// (per uur, dus ook goed op de dag dat de klok verzet wordt).
struct LogClock {
    private let f: DateFormatter = { let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd HH"; return f }()
    private var key: LogRow.Minute?, start: Date?
    /// Uur van de dag (0–23) van de laatst gelezen tijd.
    private(set) var hour = 0

    /// `seconds: false` = het begin van de minuut; `true` = "yyyy-MM-dd HH:mm:ss" precies.
    mutating func date(_ row: LogRow, _ i: Int, seconds: Bool = false) -> Date? {
        guard let m = row.minute(i), let min = row.sixty(i, at: 14) else { return nil }
        let k = LogRow.Minute(a: m.a, b: m.b & 0xff_ffff_ffff)   // eerste 13 tekens: "yyyy-MM-dd HH"
        if k != key {
            key = k
            start = f.date(from: String(row.string(i).prefix(13)))
            if let start { hour = Calendar.current.component(.hour, from: start) }
        }
        guard let start else { return nil }
        guard seconds else { return start.addingTimeInterval(Double(min * 60)) }
        guard let s = row.sixty(i, at: 17) else { return nil }
        return start.addingTimeInterval(Double(min * 60 + s))
    }
}

enum LogRowTest {
    static func selfTest() {
        var cols: [String: Int] = [:], got: [[Double?]] = [], times: [Date?] = [], names: [String] = []
        var clock = LogClock(), minutes: [LogRow.Minute?] = []
        let nums = ["", "0", "12.5", "-3.25", "nan", "off", "1e3", "5.", ".5", "-", ".", "1.2.3", "123456789012345678", "0.1", " 1", "99.9"]
        // Lege regels, \r\n, geen regeleinde aan het slot, te korte regels en rare tijden
        var text = "\ntijd,x,app\r\n\n" + nums.map { "2026-11-16 10:07:09,\($0),Één\r\n" }.joined()
        text += "2026-11-16 10:61:00,1,a\n2026-11-16 1\n2026-13-40 10:00:00,2,b\n2026-11-16 23:59:58,7"
        LogRow.read(text, header: { cols = $0; return true }) { r in
            got.append([r.double(cols["x"])]); names.append(r.string(2)); times.append(clock.date(r, 0, seconds: true)); minutes.append(r.minute(0))
        }
        precondition(cols == ["tijd": 0, "x": 1, "app": 2] && got.count == nums.count + 4, "log-kolommen \(cols) \(got.count)")
        for (i, n) in nums.enumerated() {
            let want = Double(n), have = got[i][0]
            precondition(want == have || (want?.isNaN == true && have?.isNaN == true), "getal \(n): \(String(describing: have))")
        }
        let n = nums.count
        precondition(names[0] == "Één" && names[n + 3] == "", "log-tekst")
        precondition(times[0] == Sample.stamp.date(from: "2026-11-16 10:07:09") && times[n] == nil && times[n + 1] == nil && times[n + 2] == nil
                     && times[n + 3] == Sample.stamp.date(from: "2026-11-16 23:59:58") && clock.hour == 23, "log-tijden")
        precondition(minutes[0] == minutes[1] && minutes[0] != minutes[n + 3] && minutes[n + 1] == nil && got[n + 1][0] == nil && got[n + 3][0] == 7, "log-minuut")
        LogRow.read("a,b\n1,2\n", header: { _ in false }) { _ in preconditionFailure("stoppen na de kop") }
        LogRow.read("", header: { _ in true }) { _ in preconditionFailure("leeg") }
    }
}
