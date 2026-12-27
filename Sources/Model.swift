import SwiftUI

// MARK: - Model: elke 2 s meten (low impact: 5 s), geschiedenis van 1 uur + vandaag per minuut, CSV per minuut wegschrijven

enum TimeRange: String, CaseIterable, Identifiable {
    // `fiveMin` = de periode van de Live-grafieken (instelbaar, standaard 10 min). Id "5m" blijft voor bestaande instellingen.
    case fiveMin = "5m", hour = "1h", today = "today"
    static var shortMinutes: Int { max(1, min(60, UserDefaults.standard.integer(forKey: "shortMinutes"))) }
    var id: String { rawValue }
    /// Tekst voor de gebruiker; rawValue is een vaste korte id (veilig om op te slaan en te delen).
    var title: String {
        switch self {
        case .fiveMin: L("\(TimeRange.shortMinutes) min")
        case .hour: L("1 hour")
        case .today: L("Today")
        }
    }
}

final class Meter: ObservableObject {
    // Niet @Published: `publish` meldt zelf een wijziging, en alleen als er iemand kijkt (zie `looking`).
    private(set) var recent: [Sample] = []   // laatste uur, elke 2 s (low impact: 5 s)
    private(set) var today: [Sample] = []    // vandaag, gemiddelde per minuut
    /// Kijkt er iemand naar Fusebox (een venster dat te zien is, of een menubalk-plekje)? Zo niet, dan wel meten,
    /// loggen en melden, maar SwiftUI niet elke 2 s wakker maken: een verborgen venster hertekende anders gewoon door.
    private var screenAsleep = false
    private var looking: Bool {
        guard ticks > 5 else { return true }
        let label = UserDefaults.standard.string(forKey: "menubarStyle") != "off"
        return !screenAsleep && NSApp.windows.contains {
            Self.watched(statusBar: $0.className == "NSStatusBarWindow", clickThrough: $0.ignoresMouseEvents, label: label)
                && $0.isVisible && $0.occlusionState.contains(.visible)
        }
    }
    /// Telt dit soort venster als "iemand kijkt"? De dimlagen van Helderheid (klik-doorlatend) nooit; een menubalk-plekje
    /// alleen als er een Fusebox-meting in staat (het zonnetje toont geen metingen).
    static func watched(statusBar: Bool, clickThrough: Bool, label: Bool) -> Bool { !clickThrough && (label || !statusBar) }
    /// Minuten tot vol op basis van de stijging sinds ±5–15 min geleden; nil als het (nog) niet stijgt, te kort meet
    /// of in die tijd niet steeds aan het laden was (net ingeplugd: de daling ervoor telt niet mee).
    static func timeToFull(now b: Double, at t: Date, history: [Sample]) -> Int? {
        guard b < 100, let i = history.lastIndex(where: { t.timeIntervalSince($0.time) >= 300 }), let ob = history[i].battery,
              t.timeIntervalSince(history[i].time) <= 900, history[i...].allSatisfy(\.charging) else { return nil }
        let old = history[i]
        let perMin = (b - ob) / (t.timeIntervalSince(old.time) / 60)
        guard perMin > 0.05 else { return nil }
        return Int(((100 - b) / perMin).rounded())
    }

    /// Weer in beeld (venster terug, scherm wakker): meteen de nieuwste waarden tonen, niet pas bij de volgende meting.
    func refresh() { objectWillChange.send() }
    /// Programma's: `ui` ververst elke 2 s zolang die pagina open is; `minuteApps` meet per minuut voor de log/analyse.
    /// `minuteApps` leest ook internet per app (één nettop per minuut, alleen als iemand kijkt): de NET-kaart toont de grootste.
    let ui = AppMonitor(network: true), minuteApps = AppMonitor(netMaxAge: 150)
    /// Live › klik op een top-app: Processes opent meteen deze app-pagina.
    var openApp: AppRef?
    /// Pieken en wat ze veroorzaakte (Pieken.swift).
    lazy var peaks = PeakWatch { [unowned self] in self.file(for: $0, prefix: "peaks") }
    /// Bij openen van de Programs-pagina meteen meten, zodat de lijst niet 2 s leeg is.
    var programsVisible = false {
        didSet {
            if programsVisible && !oldValue { measurePrograms() }
        }
    }
    private func measurePrograms() {
        programsAt = Date()
        let s = latest
        Self.work.async { [self] in
            let apps = ui.measure(totalCPU: s.cpu, totalMemGB: s.ramUsedGB)
            DispatchQueue.main.async { self.ui.apps = apps }
        }
    }
    /// Is het hoofdvenster te zien? `looking` is ook waar door alleen een menubalk-plekje.
    private static func isMain(_ w: NSWindow) -> Bool { w.identifier?.rawValue.hasPrefix("main") == true }
    private var mainVisible: Bool { NSApp.windows.contains { Self.isMain($0) && $0.isVisible && $0.occlusionState.contains(.visible) } }
    /// Meten gebeurt hier (één tegelijk), niet op de hoofdthread: de SMC-sensoren (~11 ms per 10 s), de schijf
    /// (~6 ms per minuut) en de programmalijst (~120 ms de eerste keer) lieten anders animaties en tabwissels haperen.
    static let work = DispatchQueue(label: "fusebox.meten", qos: .utility)
    private let pinger = Pinger()
    private var ticks = 0
    private var pingHost = ""
    // Wanneer voor het laatst: op tijd, niet op aantal metingen (het meettempo wisselt met low impact)
    private var pingAt = Date.distantPast, programsAt = Date.distantPast, minuteAt = Date()
    private var streak: [Alert: Int] = [:], lastAlert: [Alert: Date] = [:]
    private var lastPeakAlert: [String: Date] = [:]   // per app (PeakAlert)
    /// Wordt waar bij afsluiten (dan geen instellingen meer terugzetten vanuit het stappenplan).
    private(set) var quitting = false
    let logDir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Fusebox")
    private lazy var sampler = Sampler()   // alleen op `work` gebruiken
    private let fanControl = FanController()
    private let chargeControl = ChargeController()
    private var timer: Timer?
    private var minute: [Sample] = []
    private var buffer = ""
    private var lastFlush = Date()

    var latest: Sample { recent.last ?? Sample() }

    init() {
        // Eenmalig: logmap van de oude naam (Meterkast) verhuizen naar Fusebox, zodat de geschiedenis meegaat
        let fm = FileManager.default, oldDir = logDir.deletingLastPathComponent().appendingPathComponent("Meterkast")
        if fm.fileExists(atPath: oldDir.path), !fm.fileExists(atPath: logDir.path) { try? fm.moveItem(at: oldDir, to: logDir) }
        // Log van een oudere versie (andere kolommen)? Omzetten naar de huidige kolommen, zonder data te verliezen.
        // Sneller opstarten: opruimen, omzetten en de log van vandaag inlezen gebeurt op de achtergrond
        let f = file(for: Date())
        Logs.queue.async { [weak self] in
            guard let self else { return }
            SSDHealth.refresh()   // alvast lezen: anders is "More details" bij SSD de eerste minuut leeg
            Self.migrate(f)
            Self.migrate(self.file(for: Date(), prefix: "apps"), header: AppUsage.csvHeader)   // apps-log van vandaag: nieuwe kolommen
            let loaded = self.loadToday()
            DispatchQueue.main.async {
                self.objectWillChange.send()
                // Wat deze sessie zelf al heeft weggeschreven staat ook in de log: niet dubbel
                let live = self.today.first?.time ?? self.minute.first?.time ?? .distantFuture
                self.today = loaded.filter { $0.time < live } + self.today
            }
            // Als laatste: kan na dagen zonder herstart lang duren, en de grafiek van vandaag wacht daar niet op
            Logs.tidy(dir: self.logDir)
        }
        // Eenmalig: op een Mac met ventilatoren de FAN-meting achteraan de Live-pagina zetten
        let d = UserDefaults.standard
        if Fans.count > 0, !d.bool(forKey: "fanMetricAdded") {
            d.set(true, forKey: "fanMetricAdded")
            let m = d.string(forKey: "metrics") ?? Metric.defaultOrder
            if !m.split(separator: ",").contains("fan") { d.set(m.isEmpty ? "fan" : m + ",fan", forKey: "metrics") }
        }
        Self.work.async { [self] in _ = sampler.sample() } // eerste meting = nulpunt voor de deltas
        // Eerste echte waarden snel tonen (de getallen flippen dan binnen), daarna elke 2 s
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in self?.tick() }
        lowImpactCheck()
        WifiWatch.shared.start()   // Wi-Fi-uitval voor Checkup › Log
        // Low impact "Automatic" volgt de energiebesparingsmodus van macOS; een andere keuze in Instellingen werkt meteen
        for name in [Notification.Name.NSProcessInfoPowerStateDidChange, UserDefaults.didChangeNotification] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in self?.lowImpactCheck() }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: nil) { [weak self] _ in self?.quitting = true; self?.flush() }
        // Scherm uit (slaapstand van het beeld, vergrendeld): vensters tellen dan nog als "te zien", maar niemand kijkt
        let ws = NSWorkspace.shared.notificationCenter
        ws.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in self?.screenAsleep = true }
        ws.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in self?.screenAsleep = false; self?.refresh() }
        NotificationCenter.default.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: nil, queue: .main) { [weak self] n in
            guard let self, let w = n.object as? NSWindow, w.occlusionState.contains(.visible) else { return }
            self.refresh()
            // Processes stond open achter een dicht of bedekt venster en werd dus niet gemeten: meteen bijwerken
            if self.programsVisible, Self.isMain(w), Date().timeIntervalSince(self.programsAt) > (LowImpact.on ? 10 : 2.5) { self.measurePrograms() }
        }
        Task { @MainActor [minuteApps] in PeakAlert.monitor = minuteApps }   // "Stop app" op een melding werkt ook na een herstart
    }

    /// Low impact opnieuw bepalen; bij een wissel (en bij de start) de meetklok op het tempo van nu zetten.
    private func lowImpactCheck() {
        let was = LowImpact.on
        LowImpact.update(latest)
        guard LowImpact.on != was || timer == nil else { return }
        timer?.invalidate()
        let t = Timer(timeInterval: LowImpact.interval, repeats: true) { [weak self] _ in self?.tick() }
        t.tolerance = 0.5 // laat macOS wake-ups bundelen
        RunLoop.main.add(t, forMode: .common)
        timer = t
        refresh()
    }

    /// Elke 2 s, in low impact elke 5 s (hoofdthread): meten op `work`, het resultaat in één keer terug op de hoofdthread verwerken.
    func tick() {
        ticks += 1
        let now = Date(), watched = looking
        // Programmalijst: elke meting, in low impact om de 10 s; hoofdvenster dicht of bedekt: niet meten
        let programs = programsVisible && watched && mainVisible && (!LowImpact.on || abs(now.timeIntervalSince(programsAt)) >= 9.5)
        if programs { programsAt = now }
        let minute = abs(now.timeIntervalSince(minuteAt)) >= 59   // één keer per minuut, bij elk meettempo
        if minute { minuteAt = now }
        let minuteNet = watched && Metric.enabled(UserDefaults.standard.string(forKey: "metrics") ?? Metric.defaultOrder).contains(.net)
        Self.work.async { [self] in
            let s = sampler.sample(watched: watched)
            if minute { minuteApps.network = minuteNet }
            let list = programs ? ui.measure(totalCPU: s.cpu, totalMemGB: s.ramUsedGB) : nil
            let minuteList = minute ? minuteApps.measure(totalCPU: s.cpu, totalMemGB: s.ramUsedGB) : nil
            DispatchQueue.main.async { self.publish(s, programs: list, minuteList: minuteList, watched: watched) }
        }
    }

    private func publish(_ sample: Sample, programs: [AppUsage]?, minuteList: [AppUsage]?, watched: Bool) {
        var s = sample
        if watched { objectWillChange.send() }
        pingHost = UserDefaults.standard.string(forKey: "pingHost") ?? ""
        // Elke 10 s als er iemand kijkt, anders elke 30 s (genoeg voor log en meldingen), low impact elke 60 s. "" = uit: geen netwerk
        let pingEvery: TimeInterval = LowImpact.on ? 60 : watched ? 10 : 30
        if !pingHost.isEmpty && abs(s.time.timeIntervalSince(pingAt)) >= pingEvery - 0.5 { pingAt = s.time; pinger.ping(host: pingHost) }
        s.pingMs = pingHost.isEmpty ? nil : pinger.lastMs
        s.pingOff = pingHost.isEmpty
        s.pingPending = !pingHost.isEmpty && !pinger.answered
        // Aan het laden maar macOS heeft (nog) geen schatting: zelf uitrekenen uit hoe snel het % de laatste minuten steeg
        if s.charging, s.batteryMinutes == nil, let b = s.battery { s.batteryMinutes = Self.timeToFull(now: b, at: s.time, history: recent) }
        // Op de accu: liever het tempo uit je eigen gebruik (instelling "learnedBattery"), gemengd met de laatste 15 min
        s.brightness = Brightness.builtin(now: s.time)
        if !s.charging, !s.onAC, let b = s.battery, UserDefaults.standard.bool(forKey: "learnedBattery"), let learned = LearnedBattery.cached {
            let rate = LearnedBattery.adjusted(learned, brightness: s.brightness)   // helderder dan gewoonlijk: sneller leeg
            let since = recent.reversed().prefix { !$0.onAC && s.time.timeIntervalSince($0.time) <= 900 }.last
            if let m = LearnedBattery.minutes(pct: b, at: s.time, learned: rate, since: since.flatMap { o in o.battery.map { (o.time, $0) } }) {
                s.batteryMinutes = m; s.batteryLearned = true
            }
        }
        s.wifiDbm = WifiWatch.shared.value()
        if let programs, programsVisible { ui.apps = programs }
        fanControl.update(s)
        chargeControl.update(s)
        if let minuteList { minuteApps.apps = minuteList; minuteTasks(s) }
        let cal = Calendar.current
        // Nieuwe dag (middernacht, of wakker na een nacht slaap): wat er nog ligt hoort in het bestand van gisteren, niet bij "Today"
        if let last = recent.last, !cal.isDate(last.time, inSameDayAs: s.time) {
            flush(day: last.time)
            today.removeAll(); minute.removeAll()
            Logs.queue.async { [self] in Logs.tidy(dir: logDir) }
        }
        if let first = minute.first, !cal.isDate(first.time, equalTo: s.time, toGranularity: .minute) {
            today.append(Sample.average(minute))
            minute.removeAll()
        }
        minute.append(s)
        recent.append(s)
        // Het laatste uur bewaren: op tijd (het meettempo wisselt), met een harde grens voor als de klok verzet wordt
        if let i = recent.firstIndex(where: { s.time.timeIntervalSince($0.time) <= 3600 }), i > 0 { recent.removeFirst(i) }
        if recent.count > 1800 { recent.removeFirst(recent.count - 1800) }
        peaks.feed(s, recent: recent)
        buffer += s.csv
        if abs(s.time.timeIntervalSince(lastFlush)) >= 60 { flush() }
        lowImpactCheck()   // accu onder de 20% gezakt of weer aan de lader
    }

    /// De metingen van de laatste `seconds`. Op tijd, niet op aantal: het meettempo is 2 s, of 5 s in low impact.
    /// Een halve stap marge, zodat het aantal punten niet wisselt als een meting een fractie te vroeg of te laat komt
    /// (dan zou de grafiek verspringen in plaats van glijden).
    func since(_ seconds: TimeInterval) -> [Sample] {
        guard let end = recent.last?.time else { return [] }
        let limit = seconds - LowImpact.interval / 2
        let from = recent.lastIndex { end.timeIntervalSince($0.time) > limit }.map { $0 + 1 } ?? 0
        return Array(recent[from...])
    }

    func samples(_ r: TimeRange) -> [Sample] {
        switch r {
        case .fiveMin: since(Double(TimeRange.shortMinutes) * 60)
        case .hour: recent
        case .today: minute.isEmpty ? today : today + [Sample.average(minute)]
        }
    }

    /// Gemeten seconden in de minuut die nog loopt (het laatste punt van "Today"); nil als die er niet is.
    var runningSpan: Double? { minute.first.map { min(max(latest.time.timeIntervalSince($0.time), 0) + LowImpact.interval, 60) } }

    /// Grafieken gebruiken altijd de hele breedte (zoals "Today"); het aslabel toont de echte tijdspanne.
    func fill(_ r: TimeRange) -> Double { 1 }

    func file(for day: Date, prefix: String = "meterkast") -> URL {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.calendar = Calendar(identifier: .gregorian); f.dateFormat = "yyyy-MM-dd"
        return logDir.appendingPathComponent("\(prefix)-\(f.string(from: day)).csv")
    }

    /// Elke minuut (programma's zijn net gemeten): top naar apps-CSV schrijven, en zo nodig een melding geven.
    private func minuteTasks(_ s: Sample) {
        let selfFile = file(for: s.time, prefix: "self")
        Task { @MainActor in SelfLog.record(s, to: selfFile) }   // beta: eigen verbruik per minuut (EigenVerbruik.swift)
        let apps = minuteApps.apps
        peaks.minute(apps, at: s.time)
        do {   // loggen staat altijd aan
            // Top 10 processor + top 10 geheugen, plus elke open app (dan klopt "hoe lang open" op de app-pagina)
            let top = Set(apps.sorted { $0.cpu > $1.cpu }.prefix(10).map(\.id) + apps.sorted { $0.memGB > $1.memGB }.prefix(10).map(\.id))
            let macW = String(format: "%.2f", apps.reduce(0) { $0 + $1.energyW })
            var lines = ""
            let t = Sample.stamp.string(from: s.time)
            for a in apps where top.contains(a.id) || a.kind == .app {
                let name = a.name.replacingOccurrences(of: ",", with: " ")
                lines += "\(t),\(name),\(a.kind.rawValue),\(String(format: "%.1f", a.cpu)),\(String(format: "%.2f", a.memGB)),\(String(format: "%.2f", a.energyW)),\(String(format: "%.1f", a.gpu)),\(macW)\n"
            }
            let file = file(for: s.time, prefix: "apps")
            try? FileManager.default.createDirectory(at: logDir, withIntermediateDirectories: true)
            if !FileManager.default.fileExists(atPath: file.path) { try? AppUsage.csvHeader.write(to: file, atomically: true, encoding: .utf8) }
            _ = Self.append(lines, to: file)
        }
        BatteryHealth.tick(s.time, dir: logDir)   // één regel per dag in battery-health.csv
        SSDHealth.refresh()                       // hooguit eens per uur, op de achtergrond
        // Hooguit eens per 30 min; aan de lader is het tempo niet nodig (na het loskoppelen volgt het binnen een minuut)
        if Power.hasBattery, !s.onAC || LearnedBattery.cached == nil, UserDefaults.standard.bool(forKey: "learnedBattery") { LearnedBattery.refresh(dir: logDir) }
        Analysis.trimCache()
        checkAlerts(s, top: apps.first { $0.kind != .macos })
        checkPeakAlert(s, apps: apps)
    }

    /// Elke minuut: een piek die al `alert.peak.min` minuten loopt → melding met de app erachter (hooguit eens per cooldown per app).
    private func checkPeakAlert(_ s: Sample, apps: [AppUsage]) {
        let d = UserDefaults.standard
        guard d.bool(forKey: "notify"), d.bool(forKey: PeakAlert.key("on")) else { return }
        let minutes = d.integer(forKey: PeakAlert.key("min")), cooldown = Double(max(1, d.integer(forKey: "alertCooldown"))) * 60
        for p in peaks.running() {
            // Oorzaak moet nog draaien (anders is hij het niet meer); de restpost "macOS itself" is nooit een oorzaak.
            // Diensten van macOS zelf (foto-analyse) wel: die melding heeft geen knop "Stop app" (canStop)
            guard let name = p.app, let app = apps.first(where: { $0.name == name && $0.id != "macos" }),
                  PeakAlert.due(p, app: app.id, now: s.time, minutes: minutes, cooldown: cooldown, last: lastPeakAlert) else { continue }
            lastPeakAlert[app.id] = s.time
            let t = PeakAlert.text(p, app: app.title)
            Notify.send(title: t.title, body: t.body, category: app.canStop ? PeakAlert.category : PeakAlert.categoryShow,
                        userInfo: ["app": app.id, "name": name])
        }
    }

    /// Eén keer per minuut: per soort melding tellen hoeveel minuten op rij de grens overschreden is.
    private func checkAlerts(_ s: Sample, top: AppUsage?) {
        let d = UserDefaults.standard
        let last = since(60)
        guard d.bool(forKey: "notify"), Double(last.count) * LowImpact.interval >= 40 else { streak = [:]; return }
        let pingOn = !(d.string(forKey: "pingHost") ?? "").isEmpty
        for a in Alert.allCases {
            let need = max(1, d.integer(forKey: a.key("min")))
            guard d.bool(forKey: a.key("on")),
                  let text = a.check(last, top: top, limit: d.double(forKey: a.key("limit")), minutes: need, pingOn: pingOn)
            else { streak[a] = 0; continue }
            streak[a, default: 0] += 1
            let cooldown = a == .disk ? 86_400 : Double(max(1, d.integer(forKey: "alertCooldown"))) * 60
            guard streak[a]! >= need, abs(s.time.timeIntervalSince(lastAlert[a] ?? .distantPast)) >= cooldown else { continue }
            lastAlert[a] = s.time
            Notify.send(title: a.title, body: text)
        }
    }

    /// "Delete all logs": ook wat nog in het geheugen staat, anders komt een deel terug bij de volgende minuut.
    func wipeLogs() {
        buffer = ""; minute.removeAll()
        Logs.queue.async { [self] in
            Logs.delete(dir: logDir)
            DispatchQueue.main.async { self.today.removeAll(); self.refresh() }
        }
    }

    /// `day`: de dag waar de regels bij horen (standaard die van de laatste meting, niet het moment van wegschrijven).
    func flush(day: Date? = nil) {
        lastFlush = Date()
        guard !buffer.isEmpty else { return }
        let file = file(for: day ?? recent.last?.time ?? lastFlush)
        try? FileManager.default.createDirectory(at: logDir, withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: file.path) {
            try? Sample.csvHeader.write(to: file, atomically: true, encoding: .utf8)
        }
        if Self.append(buffer, to: file) { buffer = "" }
        else if buffer.utf8.count > 2_000_000 { buffer = String(buffer.suffix(1_000_000)) }   // schijf vol: niet eindeloos groeien
    }

    /// Achteraan toevoegen met de API die een fout teruggeeft. De oude seekToEndOfFile/write gooien een
    /// Objective-C-uitzondering bij een volle schijf, en die laat de app crashen.
    static func append(_ text: String, to file: URL) -> Bool {
        guard let h = try? FileHandle(forWritingTo: file) else { return false }
        defer { try? h.close() }
        do { try h.seekToEnd(); try h.write(contentsOf: Data(text.utf8)); return true } catch { return false }
    }

    /// Zet een CSV met andere kolommen om naar `header`: kolommen op naam, ontbrekende blijven leeg.
    static func migrate(_ file: URL, header: String = Sample.csvHeader) {
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { return }
        var lines = text.split(separator: "\n", omittingEmptySubsequences: true)
        guard let head = lines.first, String(head) + "\n" != header else { return }
        lines.removeFirst()
        let old = head.split(separator: ",").map(String.init)
        let new = header.dropLast().split(separator: ",").map(String.init)
        guard let first = new.first, old.contains(first) else { return }   // geen kopregel: niet omzetten (zou alles leeg maken)
        let map = new.map { old.firstIndex(of: $0) }
        var out = header
        for line in lines {
            let v = line.split(separator: ",", omittingEmptySubsequences: false)
            out += map.map { i in i.flatMap { $0 < v.count ? String(v[$0]) : nil } ?? "" }.joined(separator: ",") + "\n"
        }
        try? out.write(to: file, atomically: true, encoding: .utf8)
    }

    /// Leest de CSV van vandaag terug en maakt er minuutgemiddelden van, zodat "Vandaag" na herstart niet leeg is.
    private func loadToday() -> [Sample] {
        guard let text = try? String(contentsOf: file(for: Date()), encoding: .utf8) else { return [] }
        return Self.minutes(text, day: String(Sample.stamp.string(from: Date()).prefix(10)))
    }

    /// CSV → minuutgemiddelden. Alleen regels van `day` (yyyy-MM-dd): oudere versies schreven ook de laatste regels van
    /// de avond ervoor in het bestand.
    static func minutes(_ text: String, day: String) -> [Sample] {
        var lines = text.split(separator: "\n")
        guard !lines.isEmpty else { return [] }
        let cols = Dictionary(lines.removeFirst().split(separator: ",").enumerated().map { (String($1), $0) }, uniquingKeysWith: { a, _ in a })   // dubbele kolom (in Excel bewerkt): niet crashen
        var out: [Sample] = [], bucket: [Sample] = [], key = "", keyTime: Date?
        for line in lines {
            let v = line.split(separator: ",", omittingEmptySubsequences: false)
            func d(_ c: String) -> Double? { cols[c].flatMap { $0 < v.count ? Double(v[$0]) : nil } }
            guard let ts = v.first, ts.count >= 16, ts.hasPrefix(day) else { continue }
            let k = String(ts.prefix(16)) // per minuut groeperen zonder elke regel te parsen
            if k != key {
                if !bucket.isEmpty { out.append(Sample.average(bucket)); bucket.removeAll() }
                key = k
                keyTime = Sample.stamp.date(from: k + ":00")
            }
            guard let time = keyTime else { continue }
            var s = Sample()
            s.time = time
            s.cpu = d("cpu_pct") ?? 0; s.ram = d("ram_pct") ?? 0; s.ramUsedGB = d("ram_gb") ?? 0; s.gpu = d("gpu_pct") ?? 0
            s.temp = d("temp_c"); s.gpuTemp = d("gpu_temp_c"); s.down = d("down_Bps") ?? 0; s.up = d("up_Bps") ?? 0
            s.pressure = (d("geheugendruk")).flatMap { Int(exactly: $0.rounded()) } ?? 1; s.battery = d("batterij_pct")
            s.diskFreeGB = d("schijf_vrij_gb") ?? 0; s.diskTotalGB = d("schijf_totaal_gb") ?? 0; s.batteryTemp = d("accu_temp_c")
            s.pingMs = d("ping_ms"); s.diskRead = d("lezen_Bps") ?? 0; s.diskWrite = d("schrijven_Bps") ?? 0; s.swapGB = d("swap_gb") ?? 0
            bucket.append(s)
        }
        if !bucket.isEmpty { out.append(Sample.average(bucket)) }
        return out
    }

    /// Eén zin over hoe het gaat, met een kleur.
    var status: (text: String, color: Color) {
        let s = latest
        let last = since(30)
        let cpu = last.isEmpty ? 0 : last.reduce(0) { $0 + $1.cpu } / Double(last.count)
        let temp = s.temp ?? 0
        let d = UserDefaults.standard, warnTemp = d.double(forKey: "warnTemp")
        if s.pressure >= 4 { return (L("Memory is full — close a few apps"), .red) }
        if temp >= warnTemp + 10 { return (L("Your Mac is very hot — it's slowing itself down"), .red) }
        if cpu >= d.double(forKey: "warnCPU") { return (L("Your Mac is busy"), .orange) }
        if s.pressure == 2 { return (L("Memory is filling up"), .orange) }
        if temp >= warnTemp { return (L("Your Mac is getting warm"), .orange) }
        return (L("All calm"), .green)
    }
}

// MARK: - Low impact: minder vaak meten, niets animeren, geen glas (instelling "lowImpact": off | on | auto)

enum LowImpact {
    /// Staat hij nu aan? Gezet op de hoofdthread, gelezen vanaf overal (één Bool).
    nonisolated(unsafe) private(set) static var on = false
    /// Gepost bij elke wissel (het venster tekent dan opnieuw: effen kleuren, geen animaties).
    static let changed = Notification.Name("fusebox.lowImpact")
    /// Seconden tussen twee metingen.
    static var interval: TimeInterval { on ? 5 : 2 }

    /// "auto": aan in de energiebesparingsmodus van macOS, of op de accu onder 20%.
    static func decide(_ setting: String?, lowPower: Bool, battery: Double?, onAC: Bool) -> Bool {
        switch setting {
        case "on": true
        case "off": false
        default: lowPower || (!onAC && (battery ?? 100) < 20)
        }
    }

    static func update(_ s: Sample) {
        let now = decide(UserDefaults.standard.string(forKey: "lowImpact"), lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled,
                         battery: s.battery, onAC: s.onAC)
        guard now != on else { return }
        on = now
        NotificationCenter.default.post(name: changed, object: nil)
    }

    static func selfTest() {
        precondition(decide("on", lowPower: false, battery: 100, onAC: true) && !decide("off", lowPower: true, battery: 5, onAC: false), "vaste keuze")
        precondition(decide("auto", lowPower: true, battery: nil, onAC: false) && decide("auto", lowPower: false, battery: 19, onAC: false), "auto aan")
        precondition(!decide("auto", lowPower: false, battery: 19, onAC: true) && !decide("auto", lowPower: false, battery: 20, onAC: false)
                     && !decide(nil, lowPower: false, battery: nil, onAC: false), "auto uit")   // aan de lader, 20% of meer, geen accu
        var a = Sample(); a.time = Date(timeIntervalSince1970: 0); a.battery = 30; a.charging = true
        precondition(Meter.timeToFull(now: 40, at: Date(timeIntervalSince1970: 600), history: [a]) == 60, "tijd tot vol")   // 1%/min → 60 min
        precondition(Meter.timeToFull(now: 30, at: Date(timeIntervalSince1970: 600), history: [a]) == nil, "stijgt niet")
        var b = a; b.charging = false
        precondition(Meter.timeToFull(now: 40, at: Date(timeIntervalSince1970: 600), history: [b, a]) == 60
                     && Meter.timeToFull(now: 40, at: Date(timeIntervalSince1970: 600), history: [a, b]) == nil, "net ingeplugd: geen schatting")
        print("low impact: ok")
    }
}

// MARK: - Meldingen per soort (sleutels alert.<id>.on/.limit/.min)

enum Alert: String, CaseIterable, Identifiable {
    case cpu, heat, mem, disk, net, battery, app
    var id: String { rawValue }
    /// Wat deze Mac kan melden (geen batterijmelding zonder batterij).
    static var offered: [Alert] { allCases.filter { $0 != .battery || Power.hasBattery } }
    func key(_ field: String) -> String { "alert.\(rawValue).\(field)" }
    var title: String {
        switch self {
        case .cpu: L("Processor busy")
        case .heat: L("Mac too hot")
        case .mem: L("Memory full")
        case .disk: L("Storage almost full")
        case .net: L("Internet slow or down")
        case .battery: L("Battery low")
        case .app: L("One app hogging")
        }
    }
    /// Standaard: aan, grens, minuten op rij.
    var start: (on: Bool, limit: Double, minutes: Int) {
        switch self {
        case .cpu: (true, 90, 5)
        case .heat: (true, 100, 5)
        case .mem: (true, 4, 2)
        case .disk: (true, 10, 1)
        case .net: (false, 300, 3)
        case .battery: (false, 20, 1)
        case .app: (false, 50, 10)
        }
    }
    /// Instelbereik van de grens.
    var range: ClosedRange<Double> {
        switch self {
        case .cpu, .app: 20...100
        case .heat: 70...110
        case .mem: 2...4
        case .disk: 1...200
        case .net: 50...1000
        case .battery: 5...50
        }
    }
    var step: Double {
        switch self {
        case .mem: 2
        case .disk: 1
        case .net: 50
        default: 5
        }
    }
    /// De grens in woorden: "boven 90%", "minder dan 10 GB vrij".
    func describe(_ limit: Double) -> String {
        let v = Int(limit)
        switch self {
        case .cpu: return L("above \(v)%")
        case .heat: return L("above \(v) °C")
        case .mem: return limit >= 4 ? L("pressure critical") : L("pressure high")
        case .disk: return L("less than \(v) GB free")
        case .net: return L("above \(v) ms or offline")
        case .battery: return L("\(v)% or less")
        case .app: return L("above \(v)%")
        }
    }

    /// Melding-tekst als de afgelopen minuut (`last`) over de grens ging, anders nil.
    func check(_ last: [Sample], top: AppUsage?, limit: Double, minutes: Int, pingOn: Bool) -> String? {
        guard let s = last.last else { return nil }
        func avg(_ v: [Double]) -> Double { v.isEmpty ? 0 : v.reduce(0, +) / Double(v.count) }
        let cpu = avg(last.map(\.cpu))
        switch self {
        case .cpu:
            guard cpu >= limit else { return nil }
            return L("Your Mac has been at \(Int(cpu))% processor for \(minutes) min") + (top.map { L(" — mostly because of \($0.name)") } ?? "")
        case .heat:
            let t = avg(last.compactMap(\.temp))
            return t >= limit ? L("Your Mac has been at \(Int(t)) °C for \(minutes) min and is slowing itself down") : nil
        case .mem:
            guard Double(s.pressure) >= limit else { return nil }
            return L("Your memory is full") + (top.map { L(" — \($0.name) is using \(one($0.memGB)) GB") } ?? "")
        case .disk:
            return s.diskFreeGB > 0 && s.diskFreeGB < limit ? L("Only \(Int(s.diskFreeGB)) GB free on your SSD") : nil
        case .net:
            guard pingOn else { return nil }
            let pings = last.compactMap(\.pingMs)
            if pings.isEmpty { return L("No internet for \(minutes) min") }
            return avg(pings) >= limit ? L("Internet has been slow for \(minutes) min (\(Int(avg(pings))) ms)") : nil
        case .battery:
            guard let b = s.battery, !s.charging, !s.onAC, b <= limit else { return nil }
            return L("Battery at \(Int(b))% — plug in the charger")
        case .app:
            guard let top, top.cpu >= limit else { return nil }
            return L("\(top.name) has been using \(Int(top.cpu))% processor for \(minutes) min")

        }
    }

    static func selfTest() {
        var s = Sample(); s.cpu = 95; s.diskFreeGB = 5; s.battery = 15; s.pressure = 2
        let hot = Array(repeating: s, count: 30)
        precondition(Alert.cpu.check(hot, top: nil, limit: 90, minutes: 5, pingOn: true) != nil, "cpu-melding")
        precondition(Alert.cpu.check(hot, top: nil, limit: 99, minutes: 5, pingOn: true) == nil, "cpu onder grens")
        precondition(Alert.disk.check(hot, top: nil, limit: 10, minutes: 1, pingOn: true) != nil, "schijf-melding")
        precondition(Alert.mem.check(hot, top: nil, limit: 4, minutes: 2, pingOn: true) == nil, "geheugen hoog ≠ kritiek")
        precondition(Alert.battery.check(hot, top: nil, limit: 20, minutes: 1, pingOn: true) != nil, "batterij")
        var plugged = s; plugged.onAC = true   // laden gepauzeerd (te warm): de lader zit er al in
        precondition(Alert.battery.check([plugged], top: nil, limit: 20, minutes: 1, pingOn: true) == nil, "batterij aan de lader")
        precondition(Alert.net.check(hot, top: nil, limit: 300, minutes: 3, pingOn: false) == nil, "ping uit = geen melding")
        precondition(Alert.net.check(hot, top: nil, limit: 300, minutes: 3, pingOn: true) != nil, "offline")
        // "Today" na een herstart: totale schijf en accutemperatuur mee terug, regels van gisteren niet
        var y = s; y.time = Sample.stamp.date(from: "2026-11-15 23:59:58")!; y.cpu = 1
        var t = s; t.time = Sample.stamp.date(from: "2026-11-16 08:00:02")!; t.diskTotalGB = 494; t.batteryTemp = 31
        var live = t; live.time += 60
        let back = Meter.minutes(Sample.csvHeader + y.csv + t.csv, day: "2026-11-16")
        precondition(back.count == 1 && back[0].cpu == 95 && back[0].diskTotalGB == 494 && back[0].batteryTemp == 31, "vandaag teruglezen")
        precondition(Metric.ssd.row(live, [y, live], abs: false).values == [489, 489], "SSD zonder totaal: nooit negatief")
        precondition(MetricRowData(label: "", value: "").graph(usage: [1, 1, 1], temp: [nil, 30, nil], mode: "temp").values == [30, 30, 30], "nooit 0°")
        // De lopende minuut telt voor de gemeten tijd, niet voor een hele minuut
        var r0 = Sample(), r1 = Sample(); r0.diskWrite = 10; r1.diskWrite = 100; r1.time = r0.time + 60
        precondition(total([r0, r1], \.diskWrite, lastSpan: 4) == 1000 && total([r1], \.diskWrite, lastSpan: 4) == 400, "lopende minuut")
        // Schijfkopieën niet dubbel, de schijf van een virtuele machine wel
        precondition(Sampler.isImage(["Physical Interconnect": "Virtual Interface", "Physical Interconnect Location": "File"])
                     && Sampler.isImage(["Physical Interconnect": "Virtual Interface"]) && !Sampler.isImage(nil)
                     && !Sampler.isImage(["Physical Interconnect": "Virtual Interface", "Physical Interconnect Location": "Internal"])
                     && !Sampler.isImage(["Physical Interconnect": "USB", "Physical Interconnect Location": "External"]), "schijfkopie")
        // VPN voor al het verkeer: de eerste echte verbinding in de volgorde van macOS
        let nets: [String: [String: Any]] = ["vpn": ["InterfaceName": "utun4", "Router": "10.0.0.1"], "usb": ["InterfaceName": "en8"],
                                             "wifi": ["InterfaceName": "en0", "Router": "192.168.1.1"], "lan": ["InterfaceName": "en9", "Router": "192.168.1.1"]]
        precondition(LinkRate.underlying(["vpn", "usb", "weg", "wifi", "lan"]) { nets[$0] } == "en0" && LinkRate.underlying(["lan", "wifi"]) { nets[$0] } == "en9"
                     && LinkRate.underlying(["vpn"]) { nets[$0] } == nil, "onder de vpn")
        precondition(short(3e8, bits: true) == "2.4 Gbit/s" && short(3e8) == "300.0 MB/s", "Gbit/s")
        print("meldingen: ok")
    }
}

// MARK: - Daglogs: de laatste week als gewone CSV, ouder ingepakt als .csv.xz (LZMA, opent ook met Archiefhulpprogramma).
// Eén jaar is zo ~230 MB in plaats van ~1,6 GB. Alles wat een daglog leest gaat via `Logs.read`.

enum Logs {
    static let prefixes = ["meterkast-", "apps-", "peaks-", "self-"]

    /// Opruimen, inpakken en alles weggooien gebeurt hier, één tegelijk.
    static let queue = DispatchQueue(label: "fusebox.logs", qos: .utility)

    private static func dayFormat() -> DateFormatter {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.calendar = Calendar(identifier: .gregorian); f.dateFormat = "yyyy-MM-dd"; return f
    }

    /// Eens per dag (bij de start of zodra de dag wisselt): weggooien wat ouder is dan "Keep logs", en de rest na een week
    /// inpakken. Een kortere bewaartijd wist dus nooit meteen, ook niet door Fusebox dezelfde dag opnieuw te starten.
    static func tidy(dir: URL, now: Date = Date(), defaults d: UserDefaults = .standard) {
        let day = dayFormat().string(from: now)
        guard d.string(forKey: "logsTidied") != day else { return }
        let keep = d.integer(forKey: "keepDays")
        if keep > 0 { delete(dir: dir, olderThan: keep, now: now) }
        pack(dir: dir, now: now)
        d.set(day, forKey: "logsTidied")
    }

    /// Daglogs (ook ingepakte) weggooien: ouder dan `days` dagen, of allemaal (nil). battery-health.csv blijft altijd:
    /// die geschiedenis van maanden is niet terug te halen.
    static func delete(dir: URL, olderThan days: Int? = nil, now: Date = Date()) {
        let fm = FileManager.default, f = dayFormat()
        guard let files = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { return }
        let cutoff = days.flatMap { Calendar.current.date(byAdding: .day, value: -$0, to: Calendar.current.startOfDay(for: now)) }
        for u in files where u.pathExtension == "csv" || u.lastPathComponent.hasSuffix(".csv.xz") {
            let name = u.lastPathComponent.replacingOccurrences(of: ".csv.xz", with: "").replacingOccurrences(of: ".csv", with: "")
            guard prefixes.contains(where: name.hasPrefix), let day = f.date(from: String(name.suffix(10))) else { continue }
            if cutoff.map({ day < $0 }) ?? true { try? fm.removeItem(at: u) }
        }
    }

    static func packed(_ url: URL) -> URL { url.appendingPathExtension("xz") }

    /// Gewone .csv, anders de ingepakte .csv.xz ernaast.
    static func read(_ url: URL) -> String? {
        if let t = try? String(contentsOf: url, encoding: .utf8) { return t }
        guard let d = try? Data(contentsOf: packed(url)), let raw = try? (d as NSData).decompressed(using: .lzma) else { return nil }
        return String(decoding: raw as Data, as: UTF8.self)
    }

    /// Wijzigingsdatum van de log (gewoon of ingepakt), voor caches.
    static func mtime(_ url: URL) -> String {
        for u in [url, packed(url)] {
            if let d = try? u.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate { return "\(d.timeIntervalSince1970)" }
        }
        return "-"
    }

    /// Daglogs ouder dan `days` dagen inpakken. Pas weggooien als de ingepakte versie terugleest als precies hetzelfde.
    static func pack(dir: URL, olderThan days: Int = 7, now: Date = Date()) {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil),
              let cutoff = Calendar.current.date(byAdding: .day, value: -days, to: Calendar.current.startOfDay(for: now)) else { return }
        let f = dayFormat()
        for u in files where u.pathExtension == "csv" {
            let name = u.deletingPathExtension().lastPathComponent
            guard prefixes.contains(where: name.hasPrefix), let day = f.date(from: String(name.suffix(10))), day < cutoff,
                  let raw = try? Data(contentsOf: u), let z = try? (raw as NSData).compressed(using: .lzma),
                  (try? (z as NSData).decompressed(using: .lzma)) as Data? == raw,
                  (try? (z as Data).write(to: packed(u), options: .atomic)) != nil else { continue }
            try? fm.removeItem(at: u)
        }
    }

    static func selfTest() {
        let f0 = dayFormat()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("fusebox-logs-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let old = dir.appendingPathComponent("meterkast-2020-01-01.csv"), fresh = dir.appendingPathComponent("apps-2099-01-01.csv")
        let other = dir.appendingPathComponent("battery-health.csv")
        let text = String(repeating: "2020-01-01 10:00:00,12.5,40\n", count: 500)
        for u in [old, fresh, other] { try? text.write(to: u, atomically: true, encoding: .utf8) }
        pack(dir: dir)
        let fm = FileManager.default
        precondition(!fm.fileExists(atPath: old.path) && fm.fileExists(atPath: packed(old).path), "oud ingepakt")
        precondition(fm.fileExists(atPath: fresh.path) && fm.fileExists(atPath: other.path), "nieuw en andere bestanden blijven")
        precondition(read(old) == text && read(fresh) == text && read(dir.appendingPathComponent("nope.csv")) == nil, "lezen")
        precondition(mtime(old) != "-", "mtime ingepakt")
        // Bewaartijd: een kortere keuze wist pas op een volgende dag
        let suite = "fusebox-logs-selftest", d = UserDefaults(suiteName: suite)!
        d.removePersistentDomain(forName: suite)
        defer { d.removePersistentDomain(forName: suite) }
        let now = f0.date(from: "2020-01-10")!
        d.set(365, forKey: "keepDays"); tidy(dir: dir, now: now, defaults: d)
        precondition(read(old) == text, "binnen de bewaartijd")
        d.set(7, forKey: "keepDays"); tidy(dir: dir, now: now, defaults: d)
        precondition(read(old) == text, "niet meteen wissen")
        tidy(dir: dir, now: now + 86_400, defaults: d)
        precondition(read(old) == nil && read(fresh) == text, "volgende dag wel")
        delete(dir: dir)
        precondition(read(fresh) == nil && fm.fileExists(atPath: other.path), "alles weg, accugeschiedenis blijft")
    }
}
