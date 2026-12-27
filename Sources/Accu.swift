import SwiftUI
import IOKit.ps
import CoreGraphics

// MARK: - Accu en slaap (Checkup-pagina)
//
// Vier onderdelen: wat de accu leegtrok (apps-CSV), verbruik tijdens slaap (`pmset -g log`), wat de Mac wakker houdt
// (`pmset -g assertions`) en accugezondheid over weken (battery-health.csv, één regel per dag).
// Alles wordt pas gelezen als Checkup open gaat, buiten de hoofdthread; alleen de dagelijkse gezondheidsregel loopt mee
// met de minuutmeting (Meter.minuteTasks) en schrijft alleen als de datum veranderde.

enum Power {
    /// Eén regel uit `pmset -g log` die ertoe doet.
    struct Event: Sendable, Equatable {
        enum Kind: Sendable { case sleep, darkWake, wake, summary }
        let time: Date, kind: Kind
        let reason: String          // tekst na "due to" (of de slaapreden tussen quotes)
        let ac: Bool?, charge: Int? // "Using AC (Charge:100%)" / "Using Batt (Charge:48%)"
    }

    private static let stamp: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd HH:mm:ss Z"; return f
    }()
    private static let day: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.calendar = Calendar(identifier: .gregorian); f.dateFormat = "yyyy-MM-dd"; return f
    }()
    static func dayName(_ d: Date) -> String { day.string(from: d) }

    /// "2026-11-18 12:40:31 +0100 DarkWake            \tDarkWake from Deep Idle [CDNP] : due to … Using BATT (Charge:48%) 6 secs"
    static func parse(_ line: Substring) -> Event? {
        guard line.count > 26, let tab = line.firstIndex(of: "\t"), let time = stamp.date(from: String(line.prefix(25))) else { return nil }
        let type = line[line.index(line.startIndex, offsetBy: 25)..<tab].trimmingCharacters(in: .whitespaces)
        let msg = line[line.index(after: tab)...]
        let kind: Event.Kind
        switch type {
        case "Sleep": kind = .sleep
        case "Wake": kind = .wake
        case "DarkWake": kind = .darkWake
        case "Assertions" where msg.hasPrefix("Summary"): kind = .summary
        default: return nil
        }
        return event(time, kind, msg)
    }

    /// Reden, stroombron en lading staan in de tekst; `ac`/`charge` = al los bekend (velden uit de .asl-bestanden).
    private static func event(_ time: Date, _ kind: Event.Kind, _ msg: Substring, ac: Bool? = nil, charge: Int? = nil) -> Event {
        var ac = ac, charge = charge
        if let u = msg.range(of: "Using ") {
            let rest = msg[u.upperBound...]
            ac = rest.hasPrefix("AC")
            if let c = rest.range(of: "Charge:") { charge = Int(rest[c.upperBound...].drop { $0 == " " }.prefix { $0.isNumber }) }
        }
        var reason = ""
        if let d = msg.range(of: "due to ") {
            reason = String(msg[d.upperBound...]).components(separatedBy: " Using ")[0].trimmingCharacters(in: .whitespaces)
            if reason.hasPrefix("'"), let q = reason.dropFirst().firstIndex(of: "'") { reason = String(reason[reason.index(after: reason.startIndex)..<q]) }
        }
        return Event(time: time, kind: kind, reason: reason, ac: ac, charge: charge)
    }

    private static let aslFormat = "$((Time)(sec))|$((com.apple.iokit.domain)(str))|$((powersource)(str))|$((batterypercentage)(str))|$((Message)(str))"

    /// "1798244922|Sleep|Batt|100|Entering Sleep state due to 'Clamshell Sleep':TCPKeepAlive=active" (velden van `aslFormat`)
    static func parseASL(_ line: Substring) -> Event? {
        let v = line.split(separator: "|", maxSplits: 4, omittingEmptySubsequences: false)
        guard v.count == 5, let sec = Double(v[0]) else { return nil }
        let kind: Event.Kind
        switch v[1] {
        case "Sleep": kind = .sleep
        case "Wake": kind = .wake
        case "DarkWake": kind = .darkWake
        case "Assertions" where v[4].hasPrefix("Summary"): kind = .summary
        default: return nil
        }
        return event(Date(timeIntervalSince1970: sec), kind, v[4], ac: v[2].isEmpty ? nil : v[2] == "AC", charge: Int(v[3]))
    }

    /// Slaap, wekken en stroombron van de laatste 2 dagen; nil als het lezen niet lukte (later opnieuw proberen).
    /// Eerst uit de dagbestanden waar pmset zelf ook uit leest (~0,5 s processor). Lukt dat niet, dan het hele log via pmset:
    /// dat kan bij een druk log 20 s of langer duren, en de nieuwste regels komen als laatste.
    static func readLog(now: Date = Date()) -> [Event]? {
        let cutoff = now.addingTimeInterval(-2 * 86400)
        let files = (0...2).reversed().compactMap { Calendar.current.date(byAdding: .day, value: -$0, to: now) }
            .map { "/private/var/log/powermanagement/\(dayName($0).replacingOccurrences(of: "-", with: ".")).asl" }
            .filter { FileManager.default.fileExists(atPath: $0) }
        if !files.isEmpty, files.allSatisfy(FileManager.default.isReadableFile) {
            let out = Diag.run("/usr/bin/syslog", ["-f"] + files + ["-F", aslFormat, "-k", "com.apple.iokit.domain", "Req", "^(Sleep|Wake|DarkWake)$",
                                                                     "-o", "-k", "com.apple.iokit.domain", "Assertions", "-k", "Message", "Req", "^Summary"], timeout: 30)
            let ev = out.split(separator: "\n").compactMap(parseASL).filter { $0.time >= cutoff }
            if !ev.isEmpty { return ev }
        }
        let limit = 90.0, start = Date()
        let out = Diag.run("/bin/sh", ["-c", "/usr/bin/pmset -g log | /usr/bin/grep -E '[+-][0-9]{4} (Sleep|Wake|DarkWake) |Summary- '"], timeout: limit)
        if Date().timeIntervalSince(start) >= limit { return nil }
        return out.split(separator: "\n").compactMap(parse).filter { $0.time >= cutoff }
    }

    /// Waarom de Mac wakker werd, in gewone taal. Volgorde telt: "lid … multi-touch" is het deksel.
    static func reason(_ raw: String) -> String {
        let s = raw.lowercased()
        let rules: [(String, String)] = [("usb-c_plug", L("charger connected")), ("acattach", L("charger connected")), ("lid", L("lid opened")),
                                         ("pwrbtn", L("power button")), ("keyboard", L("keyboard")), ("multi-touch", L("trackpad")),
                                         ("hid activity", L("keyboard or trackpad")), ("useractivity", L("you")), ("notification", L("a notification")),
                                         ("maintenance", L("Power Nap / maintenance")), ("sleepservice", L("scheduled background task")),
                                         ("wifibt", L("network access (Wi-Fi/Bluetooth)")), ("bluetooth", "Bluetooth"), ("wlan", L("network access (Wi-Fi)")),
                                         ("usb", L("USB device")), ("rtc", L("timer"))]
        return rules.first { s.contains($0.0) }?.1 ?? (s.isEmpty ? L("unknown") : L("other"))
    }

    // MARK: Slaap

    struct SleepSpan: Sendable, Identifiable {
        let start: Date, end: Date
        let from: Int?, to: Int?
        let charger: Bool               // ergens tijdens de slaap aan de lader: verlies zegt dan niets
        let darkWakes: [String: Int]    // korte wekmomenten per reden
        let wokeBy: String
        var id: Date { start }
        var lost: Int? { charger ? nil : from.flatMap { f in to.map { f - $0 } } }
        var minutes: Int { Int(end.timeIntervalSince(start) / 60) }
    }

    /// Een slaapperiode loopt van de eerste Sleep na een volledige Wake tot de volgende volledige Wake;
    /// DarkWakes (even wakker voor onderhoud/netwerk) horen erbij. Korter dan `minMinutes` telt niet.
    static func sleeps(_ events: [Event], minMinutes: Double = 30) -> [SleepSpan] {
        var spans: [SleepSpan] = []
        var open: (start: Date, from: Int?, charger: Bool, dark: [String: Int])?
        for e in events {
            switch e.kind {
            case .sleep:
                if open == nil { open = (e.time, e.charge, e.ac == true, [:]) } else if e.ac == true { open!.charger = true }
            case .darkWake:
                guard open != nil else { continue }
                open!.dark[reason(e.reason), default: 0] += 1
                if e.ac == true { open!.charger = true }
            case .wake:
                guard let o = open else { continue }
                open = nil
                guard e.time.timeIntervalSince(o.start) >= minMinutes * 60 else { continue }
                spans.append(SleepSpan(start: o.start, end: e.time, from: o.from, to: e.charge, charger: o.charger || e.ac == true,
                                       darkWakes: o.dark, wokeBy: reason(e.reason)))
            case .summary: break
            }
        }
        return spans
    }

    // MARK: Wat de accu leegtrok

    /// Laatste stuk op de accu: vanaf de overgang lader → accu tot (eventueel) weer aan de lader.
    struct Stretch: Sendable, Equatable { var start: Date, from: Int?, end: Date? = nil, to: Int? = nil }
    static func lastStretch(_ events: [Event]) -> Stretch? {
        var cur: Stretch?, last: Stretch?, prev: Bool?
        for e in events {
            guard let ac = e.ac else { continue }
            if !ac && prev != false { cur = Stretch(start: e.time, from: e.charge) }
            if ac && prev == false, var c = cur { c.end = e.time; c.to = e.charge; last = c; cur = nil }
            prev = ac
        }
        return cur ?? last
    }

    /// Wh per app tussen `from` en `to` (tijd als tekst "yyyy-MM-dd HH:mm:ss": vergelijken zonder datums te lezen).
    /// Elke regel is één minuut. Totaal: mac_energie_w (alle processen) per minuut, anders de som van de regels.
    static func rank(_ texts: [String], from: String, to: String) -> (apps: [(name: String, wh: Double)], total: Double) {
        var perApp: [String: Double] = [:], mac: [String: Double] = [:]
        for text in texts {
            var cols: [String: Int] = [:]
            for line in text.split(separator: "\n") {
                let v = line.split(separator: ",", omittingEmptySubsequences: false)
                if cols.isEmpty || v.first == "tijd" { for (i, c) in v.enumerated() { cols[String(c)] = i }; continue }
                guard let ti = cols["tijd"], let ai = cols["app"], let ei = cols["energie_w"], v.count > max(ti, ai, ei) else { continue }
                let t = String(v[ti])
                guard t >= from, t <= to, let w = Double(v[ei]), w > 0 else { continue }
                perApp[String(v[ai]), default: 0] += w / 60
                if let mi = cols["mac_energie_w"], mi < v.count, let m = Double(v[mi]) { mac[t] = m / 60 }
            }
        }
        let sum = perApp.values.reduce(0, +)
        let total = max(mac.values.reduce(0, +), sum)
        return (perApp.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.map { ($0.key, $0.value) }, total)
    }

    struct Drain: Sendable {
        var from: Date, to: Date?
        var unplugged: Bool             // false: heel vandaag (aan de lader, of loskoppelen niet gezien)
        var onAC = true                 // nu aan de lader
        var startPct: Int?, endPct: Int?
        var apps: [(name: String, wh: Double)] = []
        var total = 0.0
    }

    /// Accu nu: nil op een Mac zonder accu.
    static func state() -> (ac: Bool, pct: Int?)? {
        let info = IOPSCopyPowerSourcesInfo().takeRetainedValue()
        for src in IOPSCopyPowerSourcesList(info).takeRetainedValue() as [CFTypeRef] {
            if let d = IOPSGetPowerSourceDescription(info, src)?.takeUnretainedValue() as? [String: Any],
               d[kIOPSTypeKey] as? String == kIOPSInternalBatteryType {
                return (d[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue, d[kIOPSCurrentCapacityKey] as? Int)
            }
        }
        return nil
    }
    static let hasBattery = state() != nil

    /// Loskoppelen volgens de eigen metingen: de laatste meting aan de lader en de eerste daarna op de accu.
    typealias Unplug = (lastAC: Date, at: Date, pct: Int?)
    static func unplug(_ recent: [Sample]) -> Unplug? {
        guard let i = recent.lastIndex(where: \.onAC), i + 1 < recent.count else { return nil }
        return (recent[i].time, recent[i + 1].time, recent[i + 1].battery.map { Int($0.rounded()) })
    }

    /// Het stuk op de accu om te laten zien. macOS schrijft loskoppelen pas bij de volgende slaap/wek/samenvatting-regel op en het
    /// log is tot een uur oud: op de accu gaan de eigen metingen dus voor, tenzij het log na de laatste lader-meting een eerder begin heeft.
    /// nil = heel vandaag.
    static func shown(_ last: Stretch?, onAC: Bool, unplug: Unplug?, now: Date) -> Stretch? {
        if onAC { return last?.end.map { Calendar.current.isDate($0, inSameDayAs: now) } == true ? last : nil }
        let open = last?.end == nil ? last : nil
        guard let u = unplug else { return open }
        if let o = open, o.start > u.lastAC, o.start < u.at { return o }
        return Stretch(start: u.at, from: u.pct)
    }

    static func drain(_ events: [Event], unplug: Unplug?, dir: URL, now: Date = Date()) -> Drain {
        let st = state(), cal = Calendar.current, onAC = st?.ac != false
        var d = Drain(from: cal.startOfDay(for: now), to: nil, unplugged: false, onAC: onAC)
        if let s = shown(lastStretch(events), onAC: onAC, unplug: unplug, now: now) {
            d = Drain(from: s.start, to: s.end, unplugged: true, onAC: onAC, startPct: s.from, endPct: s.end == nil ? st?.pct : s.to)
        }
        var texts: [String] = [], day = cal.startOfDay(for: d.from)
        while day <= now {
            if let t = Logs.read(dir.appendingPathComponent("apps-\(dayName(day)).csv")) { texts.append(t) }
            day = cal.date(byAdding: .day, value: 1, to: day)!
        }
        let r = rank(texts, from: Sample.stamp.string(from: d.from), to: Sample.stamp.string(from: d.to ?? now))
        d.apps = Array(r.apps.prefix(6)); d.total = r.total
        return d
    }

    // MARK: Wat houdt de Mac wakker

    struct Hold: Sendable, Identifiable, Equatable {
        let app: String, what: String, age: String
        var id: String { app + what }
    }

    /// "   pid 36877(Claude): [0x…] 00:02:29 NoIdleSleepAssertion named: "Electron"" (+ evt. "Created for PID: 4895.")
    static func assertions(_ text: String) -> [(pid: Int32, process: String, type: String, age: String, name: String, forPID: Int32?)] {
        var out: [(pid: Int32, process: String, type: String, age: String, name: String, forPID: Int32?)] = []
        for raw in text.split(separator: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("Created for PID: "), !out.isEmpty {
                out[out.count - 1].forPID = Int32(line.dropFirst(17).prefix { $0.isNumber }); continue
            }
            guard line.hasPrefix("pid "), let open = line.firstIndex(of: "("), let close = line.range(of: "): ["),
                  let pid = Int32(line[line.index(line.startIndex, offsetBy: 4)..<open]),
                  let bracket = line.range(of: "] ", range: close.upperBound..<line.endIndex) else { continue }
            let rest = line[bracket.upperBound...].split(separator: " ", maxSplits: 2)
            guard rest.count == 3 else { continue }
            let name = rest[2].range(of: "named: \"").map { String(rest[2][$0.upperBound...].dropLast(rest[2].hasSuffix("\"") ? 1 : 0)) } ?? ""
            out.append((pid, String(line[line.index(after: open)..<close.lowerBound]), String(rest[1]), String(rest[0]), name, nil))
        }
        return out
    }

    /// Alleen wat slaap of schermslaap tegenhoudt; vaste systeemonderdelen (powerd, WindowServer …) niet.
    /// `appName` = gewone naam van een app, `exeName` = bestandsnaam van een ander proces; nil = onbekend of al weg.
    static func holds(_ text: String, appName: (Int32) -> String? = { _ in nil }, exeName: (Int32) -> String? = { _ in nil }) -> [Hold] {
        let what = ["PreventUserIdleDisplaySleep": L("keeping the screen on"), "NoDisplaySleepAssertion": L("keeping the screen on"),
                    "PreventUserIdleSystemSleep": L("preventing sleep"), "NoIdleSleepAssertion": L("preventing sleep"),
                    "PreventSystemSleep": L("preventing all sleep")]
        let system: Set<String> = ["powerd", "WindowServer", "kernel_task", "hidd", "loginwindow", "sharingd", "bluetoothd"]
        var seen = Set<String>(), out: [Hold] = []
        for a in assertions(text) {
            guard let w = what[a.type] else { continue }
            let app: String
            if let p = a.forPID {
                guard let n = appName(p) ?? (a.process == "coreaudiod" ? L("Audio playing") : exeName(p)) else { continue }
                app = n
            }
            else if a.process == "runningboardd" || system.contains(a.process) { continue }
            else if a.process == "coreaudiod" { app = L("Audio playing") }
            else { app = appName(a.pid) ?? a.process }
            // "00:02:29" → "2m"; korter dan een minuut: geen tijd
            let p = a.age.split(separator: ":").compactMap { Int($0) }
            let mins = p.count == 3 ? p[0] * 60 + p[1] : 0
            let h = Hold(app: app, what: w, age: mins > 0 ? duration(mins) : "")
            if seen.insert(h.id).inserted { out.append(h) }
        }
        return out
    }

    static func readHolds() -> [Hold] {
        func path(_ pid: Int32) -> String? {
            var buf = [CChar](repeating: 0, count: 4096)
            return proc_pidpath(pid, &buf, UInt32(buf.count)) > 0 ? String(cString: buf) : nil
        }
        return holds(Diag.run("/usr/bin/pmset", ["-g", "assertions"], timeout: 5), appName: { pid in
            // WhatsApp begint met een onzichtbaar richtingsteken; sommige systeemdelen hebben als naam alléén zo'n teken
            if let n = NSRunningApplication(processIdentifier: pid)?.localizedName?.trimmingCharacters(in: .whitespaces.union(.controlCharacters)), !n.isEmpty { return n }
            return path(pid).flatMap(appInPath)
        }, exeName: { path($0).map { ($0 as NSString).lastPathComponent } })
    }

    /// "/Applications/Zoom.app/Contents/…/Helper.app/…" → "Zoom" (buitenste app); nil voor onderdelen van macOS.
    static func appInPath(_ path: String) -> String? {
        guard !path.hasPrefix("/System/") else { return nil }
        return path.split(separator: "/").first { $0.hasSuffix(".app") }.map { String($0.dropLast(4)) }
    }

    static func selfTest() {
        let log = """
        2026-11-17 23:10:00 +0100 Sleep               \tEntering Sleep state due to 'Clamshell Sleep':TCPKeepAlive=active Using Batt (Charge:80%) 600 secs
        2026-11-18 01:00:00 +0100 DarkWake            \tDarkWake from Deep Idle [CDNP] : due to smc.sysState.Wake(0x70070000) wifibt SMC.OutboxNotEmpty/ Using BATT (Charge:79%) 6 secs
        2026-11-18 01:00:06 +0100 Sleep               \tEntering Sleep state due to 'Maintenance Sleep':TCPKeepAlive=active Using Batt (Charge:79%) 99 secs
        2026-11-18 02:00:00 +0100 DarkWake            \tDarkWake from Deep Idle [CDNP] : due to NUB.SPMI0.SW3 nub-spmi0.0x02 rtc/Maintenance Using BATT (Charge:78%) 5 secs
        2026-11-18 02:00:00 +0100 Wake Requests       \t[process=mDNSResponder request=Maintenance]
        2026-11-18 07:40:00 +0100 Wake                \tWake from Deep Idle [CDNVA] : due to smc.sysState.Wake(0x70070000) lid SMC.OutboxNotEmpty RTP.multi-touch/HID Activity Using BATT (Charge:74%)
        2026-11-18 08:00:00 +0100 Sleep               \tEntering Sleep state due to 'Idle Sleep':TCPKeepAlive=active Using Batt (Charge:73%) 60 secs
        2026-11-18 08:05:00 +0100 Wake                \tWake from Deep Idle [CDNVA] : due to UserActivity Assertion Using BATT (Charge:73%)
        2026-11-18 09:00:00 +0100 Assertions          \tSummary- [System: PrevIdle DeclUser kDisp] Using AC(Charge: 73)
        2026-11-18 10:00:00 +0100 Assertions          \tSummary- [System: PrevIdle DeclUser kDisp] Using Batt(Charge: 90)
        rommel
        """
        let ev = log.split(separator: "\n").compactMap(parse)
        precondition(ev.count == 9 && ev[0].kind == .sleep && ev[0].reason == "Clamshell Sleep" && ev[0].charge == 80 && ev[0].ac == false
                     && ev[8].kind == .summary && ev[7].ac == true && ev[7].charge == 73, "pmset-regels \(ev.count)")
        let s = sleeps(ev)
        precondition(s.count == 1 && s[0].lost == 6 && s[0].wokeBy == "lid opened" && s[0].minutes == 510
                     && s[0].darkWakes == ["network access (Wi-Fi/Bluetooth)": 1, "Power Nap / maintenance": 1], "slaapperiodes \(s)")
        precondition(reason("NUB.SPMI0.SW3 nub-spmi0.0x02 rtc/SleepService") == "scheduled background task"
                     && reason("MTP.DOCK.CHANNELS.AP0.IRQ RTP.keyboard/UserActivity Assertion") == "keyboard", "wekredenen")
        let st = lastStretch(ev)
        precondition(st?.from == 90 && st?.end == nil && st?.start == ev[8].time, "laatste stuk op de accu \(String(describing: st))")
        let done = lastStretch(Array(ev.prefix(8)))
        precondition(done?.from == 80 && done?.to == 73 && done?.end == ev[7].time, "afgesloten stuk")

        // Dagbestanden (.asl): zelfde gebeurtenissen, stroombron en lading in eigen velden
        let asl = """
        1798244922|Sleep|Batt|80|Entering Sleep state due to 'Clamshell Sleep':TCPKeepAlive=active
        1798245510|DarkWake|BATT|79|DarkWake from Deep Idle [CDNP] : due to NUB.SPMI0.SW3 nub-spmi0.0x02 rtc/Maintenance
        1798279864|Wake|AC|74|Wake from Deep Idle [CDNVA] : due to UserActivity Assertion | lid
        1798279900|Assertions|||Summary- [System: PrevIdle SysAct] Using Batt(Charge: 73)
        1798279901|Assertions|||Created something
        rommel
        """.split(separator: "\n").compactMap(parseASL)
        precondition(asl.map(\.kind) == [.sleep, .darkWake, .wake, .summary] && asl.map(\.ac) == [false, false, true, false] && asl.map(\.charge) == [80, 79, 74, 73]
                     && asl[0].reason == "Clamshell Sleep" && reason(asl[1].reason) == "Power Nap / maintenance" && asl[2].time.timeIntervalSince1970 == 1798279864, "asl \(asl)")

        // Nu op de accu, maar het log weet dat nog niet
        let t0 = ev[8].time
        func smp(_ min: Double, _ ac: Bool, _ pct: Double) -> Sample { var x = Sample(); x.time = t0.addingTimeInterval(min * 60); x.onAC = ac; x.battery = pct; return x }
        let u = unplug([smp(-9, false, 60), smp(-5, true, 88), smp(-4, false, 88), smp(1, false, 87)])
        precondition(u?.lastAC == t0.addingTimeInterval(-300) && u?.at == t0.addingTimeInterval(-240) && u?.pct == 88, "losgekoppeld")
        precondition(unplug([smp(0, true, 80)]) == nil && unplug([smp(0, false, 80)]) == nil && unplug([]) == nil, "niet gezien")
        let own = Stretch(start: t0.addingTimeInterval(-240), from: 88), ended = Stretch(start: t0.addingTimeInterval(-9000), from: 80, end: t0.addingTimeInterval(-3600), to: 73)
        precondition(shown(ended, onAC: false, unplug: u, now: t0) == own && shown(nil, onAC: false, unplug: u, now: t0) == own, "log loopt achter")
        precondition(shown(st, onAC: false, unplug: u, now: t0) == own, "log schreef het later op")
        precondition(shown(Stretch(start: t0.addingTimeInterval(-9000), from: 95), onAC: false, unplug: u, now: t0) == own, "intussen geladen")
        precondition(shown(Stretch(start: t0.addingTimeInterval(-270), from: 88), onAC: false, unplug: u, now: t0)?.start == t0.addingTimeInterval(-270), "log is preciezer (sliep)")
        precondition(shown(st, onAC: false, unplug: nil, now: t0) == st && shown(ended, onAC: false, unplug: nil, now: t0) == nil, "zonder eigen meting")
        precondition(shown(ended, onAC: true, unplug: nil, now: t0) == ended && shown(st, onAC: true, unplug: u, now: t0) == nil
                     && shown(ended, onAC: true, unplug: nil, now: t0.addingTimeInterval(2 * 86400)) == nil, "aan de lader")

        let csv = AppUsage.csvHeader + """
        2026-11-18 09:59:00,Zoom,app,30.0,1.00,6.00,0.0,12.00
        2026-11-18 10:00:00,Zoom,app,30.0,1.00,6.00,0.0,12.00
        2026-11-18 10:00:00,Safari,app,5.0,1.00,3.00,0.0,12.00
        2026-11-18 10:01:00,Safari,app,5.0,1.00,9.00,0.0,
        2026-11-18 10:01:00,kort,app
        """
        let r = rank([csv], from: "2026-11-18 10:00:00", to: "2026-11-18 23:59:59")
        precondition(r.apps.map(\.name) == ["Safari", "Zoom"] && abs(r.apps[0].wh - 0.2) < 1e-9 && abs(r.total - 0.3) < 1e-9, "energie-ranglijst \(r)")

        let asr = """
        Listed by owning process:
           pid 416(runningboardd): [0x000051580001a0da] 00:00:02 PreventUserIdleSystemSleep named: "app<application.net.whatsapp>(FinishTask)"
        \tCreated for PID: 4895.
           pid 411(WindowServer): [0x0000501500099f0e] 00:02:29 UserIsActive named: "com.apple.iohideventsystem.queue.tickle"
           pid 36877(zoom.us): [0x000050c50001a06c] 01:12:29 PreventUserIdleDisplaySleep named: "Zoom meeting"
           pid 354(powerd): [0x0000501500019f10] 00:05:25 PreventUserIdleSystemSleep named: "Powerd - Prevent sleep while display is on"
           pid 120(coreaudiod): [0x0000501500019f11] 00:03:00 PreventUserIdleSystemSleep named: "com.apple.audio.context"
        No kernel assertions.
        """
        let h = holds(asr, appName: { $0 == 4895 ? "WhatsApp" : $0 == 36877 ? "Zoom" : nil })
        precondition(h == [Hold(app: "WhatsApp", what: "preventing sleep", age: ""), Hold(app: "Zoom", what: "keeping the screen on", age: "1h 12m"),
                           Hold(app: "Audio playing", what: "preventing sleep", age: "3m")], "assertions \(h)")
        // Namens een ander proces: nooit een kaal procesnummer
        func forPid(_ owner: String, _ pid: Int) -> String {
            "   pid 9(\(owner)): [0x0000501500019f11] 00:03:00 PreventUserIdleSystemSleep named: \"x\"\n\tCreated for PID: \(pid).\n"
        }
        let h2 = holds(forPid("coreaudiod", 1) + forPid("runningboardd", 2) + forPid("runningboardd", 3), exeName: { $0 == 2 ? "nsurlsessiond" : nil })
        precondition(h2.map(\.app) == ["Audio playing", "nsurlsessiond"], "zonder naam \(h2)")
        precondition(appInPath("/Applications/Zoom.app/Contents/Frameworks/Aid.app/Contents/MacOS/Aid") == "Zoom" && appInPath("/System/Library/CoreServices/X.app/Contents/MacOS/X") == nil
                     && appInPath("/usr/libexec/nsurlsessiond") == nil, "app in pad")
        precondition(BatteryHealth.parse(BatteryHealth.header + "2026-11-17,103,31\n2026-11-18,102,\nrommel\n").map(\.pct) == [103, 102], "gezondheid-csv")
    }
}

// MARK: - Accugezondheid per dag (Documents/Fusebox/battery-health.csv)

enum BatteryHealth {
    static let header = "datum,gezondheid_pct,cycli\n"
    nonisolated(unsafe) private static var lastDay = ""   // alleen vanaf de hoofdthread (Meter.minuteTasks)

    static func file(_ dir: URL) -> URL { dir.appendingPathComponent("battery-health.csv") }

    /// Elke minuut aangeroepen; doet pas iets als de datum veranderde (dus één keer per dag, en bij opstarten).
    static func tick(_ now: Date, dir: URL) {
        let day = Power.dayName(now)
        guard day != lastDay else { return }
        lastDay = day
        DispatchQueue.global(qos: .utility).async { record(day, dir: dir) }
    }

    private static func record(_ day: String, dir: URL) {
        guard let b = Diag.battery(), let cap = b.capacity else { return }
        let f = file(dir), text = (try? String(contentsOf: f, encoding: .utf8)) ?? ""
        guard !text.contains("\n\(day),") else { return }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if text.isEmpty { try? header.write(to: f, atomically: true, encoding: .utf8) }
        _ = Meter.append("\(day),\(cap),\(b.cycles.map(String.init) ?? "")\n", to: f)
    }

    static func parse(_ text: String) -> [(day: String, pct: Int, cycles: Int?)] {
        text.split(separator: "\n").compactMap { l in
            let v = l.split(separator: ",", omittingEmptySubsequences: false)
            guard v.count >= 2, let p = Int(v[1]) else { return nil }
            return (String(v[0]), p, v.count > 2 ? Int(v[2]) : nil)
        }
    }
}

// MARK: - Weergave

/// Het energielog één keer lezen voor beide accu-onderdelen; een uur bewaard (een mislukte poging niet).
@MainActor private enum PowerLog {
    private static var task: Task<[Power.Event]?, Never>?, at = Date.distantPast
    static func events() async -> [Power.Event] {
        if task == nil || Date().timeIntervalSince(at) > 3600 {
            at = Date(); task = Task.detached(priority: .utility) { Power.readLog() } }
        let t = task!, ev = await t.value
        if ev == nil, task == t { task = nil }
        return ev ?? []
    }
}

private let when: DateFormatter = { let f = DateFormatter(); f.locale = uiLocale; f.dateFormat = "EEE HH:mm"; return f }()

private struct PowerCard<Content: View>: View {
    @Environment(\.theme) private var theme
    let title: String, icon: String, index: Int
    var tone = 0
    var refresh: (() -> Void)?
    @ViewBuilder let content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                CardTitle(icon: icon, title: title, tone: tone)
                Spacer()
                if let refresh {
                    Button(action: refresh) { Image(systemName: "arrow.clockwise") }.buttonStyle(.plain).foregroundStyle(theme.onRow(true)).help("Check again")
                }
            }
            content.font(theme.label(11))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .themedRow(theme, index: index)
    }
}

/// 1. Wat trok de accu leeg: apps op energie sinds het loskoppelen.
struct DrainSection: View {
    @Environment(\.theme) private var theme
    let index: Int, meter: Meter
    @MainActor private static var cache: Power.Drain?
    @State private var drain = MainActor.assumeIsolated { DrainSection.cache }

    var body: some View {
        PowerCard(title: L("What drained my battery"), icon: "battery.25percent", index: index) {
            if let d = drain {
                if let a = d.apps.first, d.total > 0 {
                    Headline(big: "\(a.name) \(pct(a.wh / d.total * 100))", small: subtitle(d))
                } else {
                    Text(subtitle(d)).foregroundStyle(theme.onRow(true)).fixedSize(horizontal: false, vertical: true)
                }
                if d.apps.isEmpty { Text("No app data for this time yet").foregroundStyle(theme.onRow(true)) }
                let top = d.apps.first?.wh ?? 1, bar = theme.rowStyle == .blocks ? Color.white : theme.accent
                // De grootste staat al in de kop
                ForEach(d.total > 0 ? Array(d.apps.dropFirst()) : d.apps, id: \.name) { a in
                    HStack(spacing: 6) {
                        Text(a.name).foregroundStyle(theme.onRow()).lineLimit(1).truncationMode(.tail)
                        Spacer(minLength: 4)
                        Capsule().fill(bar.opacity(0.7)).frame(width: 50 * max(a.wh / max(top, 0.001), 0.04), height: 4)
                        // Alleen het aandeel: macOS telt per app maar een deel van de energie (scherm e.d. niet), de Wh zeiden niets
                        Text(d.total > 0 ? pct(a.wh / d.total * 100) : "–").font(theme.number(11)).foregroundStyle(theme.onRow()).frame(width: 38, alignment: .trailing)
                    }
                }
            } else { ProgressView().controlSize(.small) }
        }
        .task {
            let ev = await PowerLog.events(), dir = meter.logDir, unplug = Power.unplug(meter.recent)
            let d = await Task.detached(priority: .utility) { Power.drain(ev, unplug: unplug, dir: dir) }.value
            Self.cache = d; drain = d
        }
    }

    private func subtitle(_ d: Power.Drain) -> String {
        guard d.unplugged else { return d.onAC ? L("Today · on the charger now") : L("Today · on battery") }
        let pcts = d.startPct.map { s in "\(s)% → " + (d.endPct.map { "\($0)%" } ?? "?") } ?? ""
        return L("Since unplugged \(when.string(from: d.from))") + (d.to.map { L(" until \(when.string(from: $0))") } ?? "") + (pcts.isEmpty ? "" : " · " + pcts)
    }
}

/// 2. Accuverbruik tijdens slaap en wat de Mac wekte.
struct SleepDrainSection: View {
    @Environment(\.theme) private var theme
    let index: Int
    @MainActor static var cache: [Power.SleepSpan]?
    @State private var spans = MainActor.assumeIsolated { SleepDrainSection.cache }

    var body: some View {
        PowerCard(title: L("Battery use while asleep"), icon: "moon.zzz", index: index, tone: spans?.contains(where: heavy) == true ? 1 : 0) {
            if let spans {
                if spans.isEmpty { Text("No sleep longer than 30 minutes in the last 2 days").foregroundStyle(theme.onRow(true)) }
                if let s = spans.last(where: { $0.lost != nil }) {
                    Headline(big: s.lost.map { $0 > 0 ? "−\($0)%" : "0%" } ?? "", small: L("during the last sleep on battery (\(duration(s.minutes)))"), tone: heavy(s) ? 1 : 0)
                }
                ForEach(spans.suffix(4).reversed()) { s in
                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 6) {
                            Text("\(when.string(from: s.start)) → \(when.string(from: s.end))").foregroundStyle(theme.onRow())
                            Text(duration(s.minutes)).foregroundStyle(theme.onRow(true))
                            Spacer(minLength: 4)
                            Text(s.lost.map { $0 > 0 ? "−\($0)%" : "0%" } ?? L("on charger")).font(theme.number(11))
                                .foregroundStyle(heavy(s) ? theme.tone(1, icon: false) : theme.onRow())
                        }
                        Text(detail(s)).font(theme.label(10)).foregroundStyle(theme.onRow(true)).fixedSize(horizontal: false, vertical: true)
                    }
                }
            } else { ProgressView().controlSize(.small) }
        }
        .task {
            let ev = await PowerLog.events()
            let s = await Task.detached(priority: .utility) { Power.sleeps(ev) }.value
            Self.cache = s; spans = s
        }
    }

    /// Meer dan 1% per uur (en minstens 3%): opvallend.
    private func heavy(_ s: Power.SleepSpan) -> Bool { (s.lost ?? 0) >= 3 && (s.lost ?? 0) * 60 > s.minutes }

    /// "Woken by lid opened · woke briefly 41×, mostly network access (Wi-Fi/Bluetooth)"
    private func detail(_ s: Power.SleepSpan) -> String {
        let n = s.darkWakes.values.reduce(0, +)
        let most = s.darkWakes.max { $0.value < $1.value }?.key
        return L("Woken by \(s.wokeBy)") + (n > 0 ? L(" · woke briefly \(n)×") + (most.map { L(", mostly \($0)") } ?? "") : "")
    }
}

/// 3. Wat houdt de Mac nu wakker (pmset -g assertions).
struct AwakeSection: View {
    @Environment(\.theme) private var theme
    let index: Int
    @MainActor private static var cache: [Power.Hold]?
    @State private var holds = MainActor.assumeIsolated { AwakeSection.cache }
    @State private var run = 0

    var body: some View {
        PowerCard(title: L("What keeps my Mac awake"), icon: holds?.contains { $0.what == L("keeping the screen on") } == true ? "eye" : "cup.and.saucer", index: index, refresh: { run += 1 }) {
            if let holds {
                if holds.isEmpty { Text("Nothing: your Mac can sleep normally").foregroundStyle(theme.onRow(true)) }
                ForEach(holds) { h in
                    HStack(spacing: 6) {
                        Text(h.app).foregroundStyle(theme.onRow()).lineLimit(1).truncationMode(.tail)
                        Text(h.what).font(theme.label(10)).foregroundStyle(theme.onRow(true)).lineLimit(1)
                        Spacer(minLength: 4)
                        if !h.age.isEmpty { Text(h.age).font(theme.number(11)).foregroundStyle(theme.onRow(true)) }
                    }
                }
            } else { ProgressView().controlSize(.small) }
        }
        .task(id: run) {
            let h = await Task.detached(priority: .utility) { Power.readHolds() }.value
            Self.cache = h; holds = h
        }
    }
}

/// 4. Accugezondheid over weken: lijn van de dagelijkse metingen + laadcycli.
struct BatteryHealthSection: View {
    @Environment(\.theme) private var theme
    let index: Int, dir: URL
    @State private var data: (rows: [(day: String, pct: Int, cycles: Int?)], now: Diag.Battery?)?

    var body: some View {
        PowerCard(title: L("Battery health"), icon: "heart.text.square", index: index, tone: data?.now?.worn == true ? 1 : 0) {
            if let data {
                let rows = data.rows
                if let b = data.now {
                    Headline(big: b.capacity.map { "\($0)%" } ?? (b.condition ?? b.health),
                             small: [b.capacity.map { _ in L("of original capacity") }, b.cycles.map { L("\($0) cycles") }]
.compactMap { $0 }.joined(separator: " · "),
                             tone: b.worn ? 1 : 0)
                }
                if rows.count >= 2, let first = rows.first, let last = rows.last {
                    let v = rows.map { Double($0.pct) }, lo = (v.min() ?? 0) - 1, hi = (v.max() ?? 100) + 1
                    Spark(values: v, top: hi, fill: 1, closed: false, bottom: lo)
                        .stroke(theme.rowStyle == .blocks ? Color.white : theme.accent, style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
                        .frame(height: 28)
                    let cyc = first.cycles.flatMap { f in last.cycles.map { $0 - f } }
                    Text(L("Since \(first.day): \(first.pct)% → \(last.pct)%") + (cyc.map { L(" · +\($0) cycles") } ?? ""))

                        .foregroundStyle(theme.onRow(true))
                } else {
                    Text("Recorded once a day; the trend shows after a few days").foregroundStyle(theme.onRow(true))
                }
            } else { ProgressView().controlSize(.small) }
        }
        .task {
            let f = BatteryHealth.file(dir)
            data = await Task.detached(priority: .utility) {
                (BatteryHealth.parse((try? String(contentsOf: f, encoding: .utf8)) ?? ""), Diag.battery())
            }.value
        }
    }
}

// MARK: - Helderheid van het ingebouwde scherm (DisplayServices, geen toestemming nodig). Hooguit eens per 30 s echt gelezen.

enum Brightness {
    private typealias GetFn = @convention(c) (UInt32, UnsafeMutablePointer<Float>) -> Int32
    private static let get: GetFn? = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_LAZY)
        .flatMap { dlsym($0, "DisplayServicesGetBrightness") }.map { unsafeBitCast($0, to: GetFn.self) }
    nonisolated(unsafe) private static var last: (at: Date, v: Double?) = (.distantPast, nil)

    /// 0–100, of nil als het deksel dicht is of er geen ingebouwd scherm is.
    static func builtin(now: Date = Date()) -> Double? {
        if abs(now.timeIntervalSince(last.at)) < 30 { return last.v }
        let v = readBuiltin()
        last = (now, v)
        return v
    }
    /// Zelfde, maar altijd vers van het scherm (Helderheid).
    static func readBuiltin() -> Double? {
        var v: Double?
        var ids = [CGDirectDisplayID](repeating: 0, count: 16), n: UInt32 = 0
        if let get, CGGetOnlineDisplayList(16, &ids, &n) == .success, let id = ids.prefix(Int(n)).first(where: { CGDisplayIsBuiltin($0) != 0 }) {
            var b: Float = -1
            if get(id, &b) == 0, b >= 0, b <= 1 { v = Double(b) * 100 }
        }
        return v
    }
}

// MARK: - Geleerde accutijd: hoe snel jóuw accu leegloopt, uit de eigen minuutlog (meterkast-*.csv, laatste 7 dagen).
// Hooguit eens per 30 min opnieuw uitgerekend, buiten de hoofdthread; per meting alleen een mengsom met de laatste 15 min.

enum LearnedBattery {
    typealias Point = (t: Date, pct: Double)

    /// Gemiddeld %/uur over de stukken op de accu, plus hoeveel uur dat is (ongewogen).
    /// Een stuk = aaneengesloten minuten (gat ≤ 3 min: anders slaap of Fusebox dicht) waarin het % niet stijgt (stijgen = laden).
    /// Vlak begin/eind valt af (vol aan de lader, of de oplaadlimiet die vasthoudt). Recent en zelfde tijd van de dag tellen zwaarder.
    static func rate(_ pts: [Point], now: Date) -> (perHour: Double, hours: Double)? {
        let cal = Calendar.current
        let hourNow = Double(cal.component(.hour, from: now)) + Double(cal.component(.minute, from: now)) / 60
        var wDrop = 0.0, wHours = 0.0, hours = 0.0
        for (a, b) in pieces(pts) {
            let h = pts[b].t.timeIntervalSince(pts[a].t) / 3600, drop = pts[a].pct - pts[b].pct
            let mid = pts[a].t.addingTimeInterval(h * 1800)
            let age = now.timeIntervalSince(mid) / 86400
            let hourThen = Double(cal.component(.hour, from: mid)) + Double(cal.component(.minute, from: mid)) / 60
            let diff = min(abs(hourNow - hourThen), 24 - abs(hourNow - hourThen))
            let w = pow(0.5, age / 2) * (0.75 + 0.25 * cos(diff * .pi / 12))   // halveert per 2 dagen; zelfde uur ×1, 12 uur verschil ×0,5
            wDrop += w * drop; wHours += w * h; hours += h
        }
        return wHours > 0 ? (wDrop / wHours, hours) : nil
    }

    /// Stukken op de accu (begin- en eindindex): aaneengesloten (gat ≤ 3 min), % stijgt niet, vlak begin/eind eraf, ≥ 10 min en ≥ 1%.
    static func pieces(_ pts: [Point]) -> [(a: Int, b: Int)] {
        var out: [(a: Int, b: Int)] = [], i = 0
        while i < pts.count {
            var j = i
            while j + 1 < pts.count, pts[j + 1].t.timeIntervalSince(pts[j].t) <= 180, pts[j + 1].pct <= pts[j].pct + 0.05 { j += 1 }
            var a = i, b = j
            while a < b, abs(pts[a + 1].pct - pts[a].pct) < 0.05 { a += 1 }
            if a < b { a += 1 }   // vanaf de eerste daling: hoeveel van het eerste hele procent al weg was weten we niet
            while b > a, abs(pts[b - 1].pct - pts[b].pct) < 0.05 { b -= 1 }
            i = j + 1
            let h = pts[b].t.timeIntervalSince(pts[a].t) / 3600, drop = pts[a].pct - pts[b].pct
            // ponytail: de log weet niet of de lader erin zat; < 1,5 %/uur zien we als "aan de lader" (wakker op de accu is altijd meer)
            if h >= 1.0 / 6, drop >= 1, drop / h >= 1.5 { out.append((a, b)) }
        }
        return out
    }

    /// Wat helderheid jóuw accu kost: per stuk op de accu het tempo (%/uur) tegen de gemiddelde helderheid, rechte lijn erdoor
    /// (gewogen naar duur). `perPoint` = extra %/uur per procent helderder; `usual` = de gemiddelde helderheid in die stukken.
    /// Alleen als er genoeg verschil in helderheid was (≥ 20 punten over ≥ 4 stukken, ≥ 3 uur) en helderder ook echt meer kost.
    /// ponytail: andere drukte (zware app bij fel scherm) telt mee als "helderheid"; met meer weken data middelt dat uit.
    static func brightnessEffect(_ pts: [Point], _ br: [Double?]) -> (perPoint: Double, usual: Double)? {
        var xs: [(x: Double, y: Double, w: Double)] = []
        for (a, b) in pieces(pts) {
            let v = br[a...b].compactMap { $0 }
            guard v.count * 2 >= b - a + 1 else { continue }   // deksel meestal dicht: weet niets van helderheid
            let h = pts[b].t.timeIntervalSince(pts[a].t) / 3600
            xs.append((v.reduce(0, +) / Double(v.count), (pts[a].pct - pts[b].pct) / h, h))
        }
        let w = xs.reduce(0) { $0 + $1.w }
        guard xs.count >= 4, w >= 3, let lo = xs.map(\.x).min(), let hi = xs.map(\.x).max(), hi - lo >= 20 else { return nil }
        let mx = xs.reduce(0) { $0 + $1.x * $1.w } / w, my = xs.reduce(0) { $0 + $1.y * $1.w } / w
        let cov = xs.reduce(0) { $0 + $1.w * ($1.x - mx) * ($1.y - my) }, varx = xs.reduce(0) { $0 + $1.w * ($1.x - mx) * ($1.x - mx) }
        guard varx > 0, case let slope = cov / varx, slope > 0 else { return nil }
        return (slope, mx)
    }

    /// Geleerd tempo bijgesteld voor de helderheid van nu (nooit minder dan de helft).
    static func adjusted(_ rate: Double, brightness: Double?) -> Double {
        guard let brightness, let e = effect else { return rate }
        return max(rate * 0.5, rate + e.perPoint * (brightness - e.usual))
    }

    /// Minuten tot leeg: geleerd tempo, gemengd met het tempo sinds `since` (≤ 15 min geleden, al die tijd op de accu).
    static func minutes(pct: Double, at t: Date, learned: Double, since: Point?) -> Int? {
        var r = learned
        if let s = since, case let span = t.timeIntervalSince(s.t), span >= 300, s.pct - pct >= 1 {
            let a = 0.5 * min(span / 900, 1)   // hooguit half: het % springt per hele procent
            r = r * (1 - a) + (s.pct - pct) / (span / 3600) * a
        }
        guard r > 0, pct > 0 else { return nil }
        return Int((pct / r * 60).rounded())
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var value: (perHour: Double, hours: Double)?, at = Date.distantPast, busy = false
    nonisolated(unsafe) private static var learnedEffect: (perPoint: Double, usual: Double)?
    static var effect: (perPoint: Double, usual: Double)? { lock.lock(); defer { lock.unlock() }; return learnedEffect }
    /// Alleen als er genoeg geschiedenis is (≥ 2 uur op de accu).
    static var cached: Double? { lock.lock(); defer { lock.unlock() }; return value.flatMap { $0.hours >= 2 ? $0.perHour : nil } }

    /// Eens per 30 min opnieuw (achtergrond).
    static func refresh(dir: URL, now: Date = Date()) {
        lock.lock()
        guard !busy, now.timeIntervalSince(at) >= 1800 else { lock.unlock(); return }
        busy = true; at = now
        lock.unlock()
        DispatchQueue.global(qos: .utility).async {
            let all = load(dir: dir, now: now), pts = all.map { ($0.t, $0.pct) }
            let v = rate(pts, now: now), e = brightnessEffect(pts, all.map(\.br))
            lock.lock(); value = v; learnedEffect = e; busy = false; lock.unlock()
        }
    }

    /// (tijd, batterij_pct, helderheid) uit de laatste 7 dagen, één per minuut, op volgorde. Helderheid nil in oudere logs of met het deksel dicht.
    static func load(dir: URL, now: Date) -> [(t: Date, pct: Double, br: Double?)] {
        let cal = Calendar.current, from = now.addingTimeInterval(-7 * 86400)
        var out: [(t: Date, pct: Double, br: Double?)] = []
        for back in (0...7).reversed() {
            guard let day = cal.date(byAdding: .day, value: -back, to: now) else { continue }
            autoreleasepool {
                guard let text = Logs.read(dir.appendingPathComponent("meterkast-\(Power.dayName(day)).csv")) else { return }
                var ti = 0, bi: Int?, hi: Int?, prev: LogRow.Minute?, clock = LogClock()
                LogRow.read(text, header: { ti = $0["tijd"] ?? 0; bi = $0["batterij_pct"]; hi = $0["helderheid_pct"]; return bi != nil }) { r in
                    // Eén punt per minuut is genoeg (pieces rekent met gaten tot 3 min)
                    guard let k = r.minute(ti), k != prev, let p = r.double(bi), let t = clock.date(r, ti, seconds: true) else { return }
                    prev = k
                    if t >= from { out.append((t, p, r.double(hi))) }
                }
            }
        }
        return out
    }

    static func selfTest() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var pts: [Point] = []
        func add(_ minutes: Int, from: Double, perHour: Double, start: Date) -> Date {
            for m in 0...minutes { pts.append((start.addingTimeInterval(Double(m) * 60), from - perHour * Double(m) / 60)) }
            return start.addingTimeInterval(Double(minutes) * 60)
        }
        var t = now.addingTimeInterval(-86400)
        t = add(10, from: 100, perHour: 0, start: t)                 // vol, nog aan de lader: vlak, telt niet
        t = add(180, from: 100, perHour: 10, start: t.addingTimeInterval(60))   // 3 uur, 10 %/uur → 70%
        t = add(30, from: 70, perHour: -40, start: t.addingTimeInterval(60))    // laden: stijgt, telt niet
        t = add(120, from: 90, perHour: 0, start: t.addingTimeInterval(60))     // oplaadlimiet houdt vast: vlak, telt niet
        t = add(60, from: 90, perHour: 10, start: t.addingTimeInterval(7200))   // na 2 uur slaap (gat): 1 uur, 10 %/uur
        let r = rate(pts, now: now)!
        precondition(abs(r.perHour - 10) < 0.3 && abs(r.hours - 4) < 0.1, "geleerd tempo \(r)")
        precondition(rate(Array(pts.prefix(15)), now: now) == nil, "te kort/vlak")
        // Hele procenten (zo meldt macOS het) en korte sessies: het half gebruikte eerste procent telt niet als heel
        var short: [Point] = []
        for i in 0..<12 {
            let s0 = now.addingTimeInterval(Double(i - 13) * 7200), from = 80 + Double(i) / 12
            for m in 0...20 { short.append((s0.addingTimeInterval(Double(m) * 60), (from - Double(m) / 6).rounded(.up))) }
        }
        let sr = rate(short, now: now)!
        precondition(abs(sr.perHour - 10) < 0.3, "hele procenten \(sr)")
        // Inlezen: één punt per minuut, ook met lege en kapotte velden
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("fusebox-accu-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let d0 = Power.dayName(now)
        try? "tijd,cpu_pct,batterij_pct,helderheid_pct\n\(d0) 00:00:01,5,,40\n\(d0) 00:00:03,5,81.0,40\n\(d0) 00:00:05,5,80.0,\n\(d0) 00:01:01,5,80.0,\nrommel\n"
            .write(to: tmp.appendingPathComponent("meterkast-\(d0).csv"), atomically: true, encoding: .utf8)
        let ld = load(dir: tmp, now: now)
        precondition(ld.map(\.pct) == [81, 80] && ld[0].br == 40 && ld[1].br == nil && ld[0].t == Sample.stamp.date(from: "\(d0) 00:00:03"), "log inlezen \(ld)")
        // Mengen: 50% bij 10 %/uur = 300 min; laatste 15 min 5% weg (20 %/uur) → half/half 15 %/uur = 200 min
        precondition(minutes(pct: 50, at: now, learned: 10, since: nil) == 300, "zonder recent")
        precondition(minutes(pct: 50, at: now, learned: 10, since: (now.addingTimeInterval(-900), 55)) == 200, "mengen")
        precondition(minutes(pct: 50, at: now, learned: 10, since: (now.addingTimeInterval(-120), 51)) == 300, "te kort recent")
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Documents/Fusebox")
        // Helderheid: 4 stukken van 1 uur; 40% → 8 %/uur, 100% → 14 %/uur, dus 0,1 %/uur per punt, gewoonlijk 70%
        var bp: [Point] = [], bb: [Double?] = []
        var st = now.addingTimeInterval(-20 * 3600)
        for (br, r) in [(40.0, 8.0), (100.0, 14.0), (40.0, 8.0), (100.0, 14.0)] {
            for m in 0...60 { bp.append((st.addingTimeInterval(Double(m) * 60), 90 - r * Double(m) / 60)); bb.append(br) }
            st = st.addingTimeInterval(5 * 3600)
        }
        let e = brightnessEffect(bp, bb)!
        precondition(abs(e.perPoint - 0.1) < 0.005 && abs(e.usual - 70) < 0.5, "helderheid \(e)")
        precondition(brightnessEffect(bp, bb.map { _ in 70 }) == nil && brightnessEffect(bp, bb.map { _ in nil }) == nil, "geen verschil, geen gok")
        if let real = rate(load(dir: dir, now: Date()).map { ($0.t, $0.pct) }, now: Date()) { print("accu geleerd: \(one(real.perHour)) %/uur over \(one(real.hours)) uur") } else { print("accu geleerd: te weinig geschiedenis") }
    }
}
