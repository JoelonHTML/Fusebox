import AppKit

// MARK: - Instellingen: één plek met alle sleutels en standaardwaarden.
// `register()` draait als eerste in Entry.main; daarna is dit de bron van waarheid voor
// @AppStorage én UserDefaults-lezers. Nieuwe instelling = één regel hier.
// Opgeslagen keuzes zijn altijd korte vaste ids (veilig om te delen), nooit de tekst die de gebruiker ziet.

enum Prefs {
    static let defaults: [String: Any] = {
        var d: [String: Any] = [
            // Weergave
            "theme": "instrument", "appearanceMode": "system", "accent": "", "textScale": 1.0, "font": "style", "numberStyle": "fade", "lowImpact": "auto",
            "page": "live", "settingsTab": "profile",
            "dockIcon": true, "keepRunning": true, "autoUpdate": true, "onTop": false,
            "hotkeyCode": 3, "hotkeyMods": 6400, "hotkeyLabel": "⌃⌥⌘F",   // F met ⌃⌥⌘ (Carbon: 4096+2048+256)
            // Live-pagina
            "metrics": Metric.defaultOrder, "metricsHidden": "",
            "graphs": "auto", "shortMinutes": 5, "absolute": "ram,ssd", "showAdvice": false, "netBits": false, "perCore": false, "batteryTime": true, "learnedBattery": true, "netSpeed": false, "netPing": false, "lastSeenBuild": 0, "dockedInternals": false, "cpuGraph": "usage", "gpuGraph": "usage", "batGraph": "usage", "moreDetails": "",
            "warnCPU": 85.0, "warnTemp": 95.0, "warnPing": 100.0,
            // Pagina's (Instellingen › Processes, Checkup, Network, Docked); "…Hide" = komma-lijst van wat uit staat
            "procFilter": "apps", "procSort": "cpu", "procHide": "", "procSmall": "idle",
            "checkupStart": "last", "checkupHide": "", "restartDays": 14,
            "netAutoScan": true, "notifyNewDevice": false, "netHide": "", "speedMB": false,
            "dockedEmpty": true, "dockedBytes": false, "dockedDisplays": true, "dockedWireless": true, "refreshMax": false,
            // Menubalk
            "menubarMetrics": "cpu", "menubarMetricsHidden": "", "menubarStyle": "text", "menubarSplit": false,
            "menuStyle": "panel", "menuParts": "status,values,top,links", "richPanel": true,
            // Trackpad als bedieningspaneel (standaard uit); randen: PadSlide-id's, knoppen: PadTaps, vormen: PadAction-id's, toetsen: PadLayer (één per regel)
            "trackpad": false, "padKeys": "", "padHaptic": true, "padStep": 1, "padPress": 3, "padSpan": 5, "padWidth": 10.0, "padFreeWidth": 4.0,
            "padSizes": "", "padShapes": "", "padFreeSizes": "", "padCornerTop": false, "padCornerBottom": false,
            "padHud": true, "padHudPlace": "bottom", "padHudShape": "auto", "padHudSize": "normal", "padHudNumber": true, "padHudMusic": true, "padHudLine": true, "padHudAction": true,
            "padShape.circle": "mission", "padShape.tick": "fusebox", "padShape.roof": "windows", "padShape.zed": "off",
            // Meldingen
            "notify": true, "smoothBig": true, "alertCooldown": 30, PeakAlert.key("on"): true, PeakAlert.key("min"): 2,
            // Gegevens en privacy
            "keepDays": 365, "brightnessMenu": true, "brightStyle": "fusebox", "brightMin": 5, "pingHost": "1.1.1.1", "pingHostLast": "1.1.1.1", "netPerApp": false,
            // Ventilatoren (alleen Macs met ventilator): "auto" | "curve" | "max", curve = "°C:%,…"
            "fanMode": "auto", "fanCurve": FanCurve.balanced,
            // Oplaadlimiet (alleen Macs met accu, via de helper)
            "chargeLimitOn": false, "chargeLimit": 80, "chargeHeat": false,
            "setupDone": false,
        ]
        for (z, what) in [(PadZone.left, "brightness"), (.right, "volume"), (.top, "scrub"), (.bottom, "off")] {
            d[z.key] = what; d[z.modeKey] = "relative"; d[z.speedKey] = 1.0; d[z.flipKey] = false; d[z.freeKey] = false; d[z.tapKey] = PadTaps.start(z)
        }
        for s in PadShape.more + PadShape.own { d[s.key] = "off" }
        for k in PadSlide.levels where k != .off { d[k.showKey] = k.hasApple ? "apple" : "own" }
        for a in Alert.allCases {
            d[a.key("on")] = a.start.on; d[a.key("limit")] = a.start.limit; d[a.key("min")] = a.start.minutes
        }
        return d
    }()

    /// Horen bij deze Mac, gaan niet mee bij delen en importeren.
    static let local: Set<String> = ["pingHost", "pingHostLast", "lastSeenBuild", "setupDone", "page", "settingsTab", "fanMode", "fanCurve", "chargeLimitOn", "chargeLimit", "chargeHeat", "keepDays", "autoUpdate"]   // niet via een gedeeld bestand: anders kan iemand je geschiedenis laten wissen of updates uitzetten

    static func register(_ d: UserDefaults = .standard) {
        d.register(defaults: defaults)
        // Tot 0.18.2 had alleen de bovenrand knoppen, met één schakelaar: uit blijft uit
        if d.object(forKey: "padButtons") as? Bool == false { d.set("0 0 previous,play,next", forKey: PadZone.top.tapKey) }
        d.removeObject(forKey: "padButtons")
    }

    /// Alle bekende instellingen als JSON: als momentopname compleet, om te delen zonder `local`.
    static func export(_ d: UserDefaults = .standard, skipping: Set<String> = []) -> Data {
        let values = defaults.keys.filter { !skipping.contains($0) }.reduce(into: [String: Any]()) { $0[$1] = d.object(forKey: $1) }
        return (try? JSONSerialization.data(withJSONObject: values, options: [.prettyPrinted, .sortedKeys])) ?? Data()
    }

    /// Bereik per getal, gelijk aan (of iets ruimer dan) wat de knoppen in Instellingen toelaten. Daarbuiten = weigeren:
    /// een getal als -1 of 1e300 laat het omzetten elders crashen, en dan bij elke start opnieuw.
    private static let ranges: [String: ClosedRange<Double>] = {
        var r: [String: ClosedRange<Double>] = [
            "textScale": 0.8...1.6, "shortMinutes": 1...60, "warnCPU": 50...100, "warnTemp": 70...110, "warnPing": 20...300,
            "restartDays": 0...3650, "keepDays": 0...36500, "alertCooldown": 5...240, PeakAlert.key("min"): 1...30,
            "brightMin": 1...50, "chargeLimit": 1...100, "padStep": 1...10, "padPress": 1...10, "padSpan": 0...60, "padWidth": 2...25, "padFreeWidth": 2...25,
        ]
        for z in PadZone.allCases { r[z.speedKey] = 0.1...5 }
        for a in Alert.allCases { r[a.key("limit")] = a.range; r[a.key("min")] = 1...60 }
        return r
    }()
    private static let hotkeyKeys = ["hotkeyCode", "hotkeyMods", "hotkeyLabel"]

    /// Vertrouwensgrens: alleen bekende sleutels, met hetzelfde type als de standaardwaarde, getallen binnen hun bereik, teksten ≤ 200 tekens.
    /// Geeft terug hoeveel instellingen zijn overgenomen.
    @discardableResult
    static func apply(_ values: [String: Any], skipping: Set<String> = [], to d: UserDefaults = .standard) -> Int {
        var n = 0
        // Sneltoets: toets, modifiers en label horen bij elkaar; klopt er één niet, dan geen van drieën
        let code = values["hotkeyCode"].map { coerce($0, like: 0) as? Int } ?? -1, mods = values["hotkeyMods"].map { coerce($0, like: 0) as? Int } ?? 0
        let hotkeyOK = if let code, let mods { Hotkey.storable(code: code, mods: mods) } else { false }
        for (key, raw) in values where !skipping.contains(key) && (hotkeyOK || !hotkeyKeys.contains(key)) {
            guard let def = defaults[key], let v = coerce(raw, like: def, longest: longest(key)) else { continue }
            if let r = ranges[key], let x = (v as? NSNumber)?.doubleValue, !r.contains(x) { continue }
            d.set(v, forKey: key)
            n += 1
        }
        return n
    }

    /// Snapshot (uit `export`) terugzetten.
    static func restore(_ data: Data) {
        if let v = try? JSONSerialization.jsonObject(with: data) as? [String: Any] { apply(v) }
    }

    static func longest(_ key: String) -> Int { key == "padKeys" || key.hasPrefix("padTaps.") ? 500 : 200 }   // vijf toetsen met elk een eigen indeling; drie app-id's

    private static func coerce(_ v: Any, like def: Any, longest: Int = 200) -> Any? {
        let num = v as? NSNumber, isBool = num.map { CFGetTypeID($0) == CFBooleanGetTypeID() } ?? false
        switch def {
        case is Bool: return isBool ? num!.boolValue : nil
        case is Int: return isBool ? nil : num.flatMap { Int(exactly: $0.doubleValue) }
        case is Double: return isBool ? nil : num.map(\.doubleValue).flatMap { $0.isFinite ? $0 : nil }
        case is String: return (v as? String).flatMap { $0.count <= longest ? $0 : nil }
        default: return nil
        }
    }

    /// Instellingen van een vriend: alles wat bekend is, behalve wat bij deze Mac hoort (zoals de ping-server).
    static func importFile(_ url: URL, to d: UserDefaults = .standard) throws -> Int {
        let data = try Data(contentsOf: url)
        guard data.count < 100_000, let values = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return apply(values, skipping: local, to: d)
    }

    static func reset(_ keys: some Sequence<String>, in d: UserDefaults = .standard) { keys.forEach(d.removeObject) }

    /// Dock-icoon aan/uit; nooit Dock én menubalk tegelijk weg (dan is de app onvindbaar).
    @MainActor static func applyDock(_ d: UserDefaults = .standard, activate: Bool = true) {
        if !d.bool(forKey: "dockIcon") && d.string(forKey: "menubarStyle") == "off" { d.set(true, forKey: "dockIcon") }
        let policy: NSApplication.ActivationPolicy = d.bool(forKey: "dockIcon") ? .regular : .accessory
        guard NSApp.activationPolicy() != policy else { return }
        NSApp.setActivationPolicy(policy)
        if activate { NSApp.activate() }
    }

    // MARK: Ping-server

    /// Pingmeting aan of uit; uitzetten onthoudt de eigen server voor de volgende keer.
    static func setPing(_ on: Bool, in d: UserDefaults = .standard) {
        let host = d.string(forKey: "pingHost") ?? "", last = d.string(forKey: "pingHostLast") ?? ""
        guard on == host.isEmpty else { return }
        if !on { d.set(host, forKey: "pingHostLast") }
        d.set(!on ? "" : last.isEmpty ? "1.1.1.1" : last, forKey: "pingHost")
    }
    /// Getypte server bewaren; een leeg veld verandert niets. Geeft terug wat er nu staat.
    static func savePing(_ draft: String, in d: UserDefaults = .standard) -> String {
        let host = d.string(forKey: "pingHost") ?? "", new = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty, !new.isEmpty, new != host else { return host }
        d.set(new, forKey: "pingHost")
        return new
    }

    // MARK: Profielen

    struct Preset: Identifiable {
        let id: String, title: String, icon: String, blurb: String
        let values: [String: Any]
    }

    static let presets: [Preset] = [
        Preset(id: "simple", title: L("Simple"), icon: "leaf", blurb: L("Big, calm, with advice"), values: [
            "theme": "liquid", "textScale": 1.15, "metrics": "cpu,ram,ssd,battery", "graphs": "never",
            "showAdvice": true, "menubarStyle": "icon"]),
        Preset(id: "gamer", title: L("Gamer"), icon: "gamecontroller", blurb: L("GPU and ping up front"), values: [
            "theme": "instrument", "metrics": "cpu,gpu,ram,net", "graphs": "auto", "shortMinutes": 5,
            "menubarStyle": "compact", "menubarMetrics": "cpu,gpu", "netBits": true, "warnPing": 60.0]),
        Preset(id: "nerd", title: L("Nerd"), icon: "terminal", blurb: L("Everything, in real values"), values: [
            "theme": "terminal", "metrics": "cpu,gpu,ram,net,ssd,io,battery,fan", "absolute": "cpu,ram,ssd",
            "menubarStyle": "graph", "menubarMetrics": "cpu,ram,net"]),
        Preset(id: "laptop", title: L("Laptop"), icon: "laptopcomputer", blurb: L("Battery first, alert when almost empty"), values: [
            "theme": "minimal", "metrics": "battery,cpu,ram,ssd", "menubarStyle": "text",
            "menubarMetrics": "battery,cpu", Alert.battery.key("on"): true]),
    ]

    /// Profiel toepassen: eerst alles terug wat een profiel kan raken, dan dit profiel (loggen, bewaren en ping blijven staan).
    static func applyPreset(_ p: Preset, to d: UserDefaults = .standard) {
        reset(Set(presets.flatMap(\.values.keys)), in: d)
        apply(p.values, to: d)
    }

    // MARK: Delen

    @MainActor static func shareDialog() {
        let p = NSSavePanel()
        p.nameFieldStringValue = "Fusebox-settings.json"
        p.allowedContentTypes = [.json]
        guard p.runModal() == .OK, let url = p.url else { return }
        try? export(skipping: local).write(to: url)
    }

    /// Geeft een zin terug voor de gebruiker, of nil als er geannuleerd is.
    @MainActor static func importDialog() -> String? {
        let p = NSOpenPanel()
        p.allowedContentTypes = [.json]
        guard p.runModal() == .OK, let url = p.url else { return nil }
        guard let n = try? importFile(url) else { return L("Fusebox can't read this file.") }
        return L("\(n) settings imported")
    }

    // MARK: Zelftest

    static func selfTest() {
        func fresh(_ name: String) -> UserDefaults {
            let d = UserDefaults(suiteName: name)!
            d.removePersistentDomain(forName: name)
            register(d)
            return d
        }
        let a = fresh("meterkast.selftest.a"), b = fresh("meterkast.selftest.b")
        a.set("terminal", forKey: "theme"); a.set(70.0, forKey: "warnCPU"); a.set(false, forKey: "notify"); a.set(7, forKey: "keepDays")
        let json = try! JSONSerialization.jsonObject(with: export(a)) as! [String: Any]
        precondition(apply(json, to: b) == defaults.count, "export → apply")
        precondition(b.string(forKey: "theme") == "terminal" && b.double(forKey: "warnCPU") == 70
                     && !b.bool(forKey: "notify") && b.integer(forKey: "keepDays") == 7, "round-trip")
        precondition(apply(["warnCPU": "x", "theme": 3], to: b) == 0, "verkeerd type")
        precondition(apply(["notify": 1, "keepDays": 2.5, "nope": "x", "theme": String(repeating: "x", count: 201)], to: b) == 0, "vertrouwensgrens")
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("meterkast-selftest.json")
        try! JSONSerialization.data(withJSONObject: ["pingHost": "evil.example", "theme": "minimal"]).write(to: file)
        precondition((try? importFile(file, to: b)) == 1 && b.string(forKey: "pingHost") == "1.1.1.1", "import negeert pingHost")
        try? FileManager.default.removeItem(at: file)
        let shared = try! JSONSerialization.jsonObject(with: export(a, skipping: local)) as! [String: Any]
        precondition(local.isDisjoint(with: shared.keys) && shared["theme"] as? String == "terminal", "delen zonder wat bij deze Mac hoort")
        b.set(3, forKey: "hotkeyCode")
        precondition(apply(["hotkeyCode": -2, "hotkeyLabel": "x"], to: b) == 0 && apply(["hotkeyCode": 5, "hotkeyMods": -1, "hotkeyLabel": "x"], to: b) == 0
                     && apply(["hotkeyMods": 5_000_000_000], to: b) == 0 && b.integer(forKey: "hotkeyCode") == 3, "onmogelijke sneltoets")
        precondition(apply(["hotkeyCode": -1, "hotkeyMods": 6400, "hotkeyLabel": "⌃⌥⌘F"], to: b) == 3, "sneltoets uit")
        precondition(apply([Alert.cpu.key("limit"): 1e300, Alert.cpu.key("min"): 0, PeakAlert.key("min"): 9_000_000_000_000_000, "warnCPU": -1.0], to: b) == 0
                     && apply([Alert.cpu.key("limit"): 100.0, Alert.cpu.key("min"): 60], to: b) == 2, "getallen buiten bereik")
        precondition(savePing("  ", in: b) == "1.1.1.1" && savePing(" router.example ", in: b) == "router.example", "ping-server bewaren")
        setPing(false, in: b)
        precondition(b.string(forKey: "pingHost") == "" && savePing("x", in: b) == "", "ping uit")
        setPing(true, in: b)
        precondition(b.string(forKey: "pingHost") == "router.example", "eigen server terug")
        for p in presets {
            precondition(apply(p.values, to: b) == p.values.count, "profiel \(p.id)")
            precondition(p.values.keys.allSatisfy { !["keepDays", "pingHost"].contains($0) }, "profiel \(p.id) raakt privacy")
        }
        applyPreset(presets[0], to: b)
        precondition(b.string(forKey: "menubarMetrics") == "cpu" && b.string(forKey: "theme") == "liquid", "profiel wisselen")
        a.removePersistentDomain(forName: "meterkast.selftest.a"); b.removePersistentDomain(forName: "meterkast.selftest.b")
        print("prefs: ok (\(defaults.count) sleutels)")
    }
}
