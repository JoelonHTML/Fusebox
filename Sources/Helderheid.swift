import AppKit
import SwiftUI

// MARK: - Helderheid: eigen menubalk-item (zonnetje) met een regelaar per scherm en één voor alle schermen.
// Per scherm de beste methode: MacBook = echte achtergrondverlichting (DisplayServices), externe monitor met DDC = echte
// helderheid (DDC.swift), anders (DisplayLink, hubs zonder DDC) een zwart, klik-doorlatend venster erover ("dimmen").
// "Alle schermen" is relatief: werkelijk = eigen stand × alle / 100. De schermregelaars tonen de werkelijke stand en
// bewegen dus mee; een scherm hoger zetten dan "Alle schermen" trekt die mee omhoog. Instellingen staan in het eigen ⚙︎-submenu.
// Prefs: brightnessMenu (aan/uit), brightStyle ("fusebox"/"system"), brightMin (%), brightMaster, brightOwn
// (eigen stand per scherm), brightMethod (per scherm "overlay" = altijd dimmen).

@MainActor
final class BrightnessMenu: NSObject {
    static let shared = BrightnessMenu()

    enum Kind { case builtin, ddc, overlay }

    final class Screen {
        let id: CGDirectDisplayID, kind: Kind, key: String, name: String
        var own: Double          // niet afgerond: anders verliest een scherm bij elk sleepstapje een procent
        var port: DDC.Port?      // nil bij .ddc = poort nog niet terug na aansluiten of wakker worden
        let ddcMax: Int
        var overlay: NSWindow?
        weak var slider: NSSlider?
        weak var valueLabel: NSTextField?
        init(id: CGDirectDisplayID, kind: Kind, key: String, name: String, own: Double, port: DDC.Port? = nil, ddcMax: Int = 100) {
            self.id = id; self.kind = kind; self.key = key; self.name = name; self.own = own; self.port = port; self.ddcMax = ddcMax
        }
    }

    /// Het rekenwerk van "Alle schermen": eigen stand per scherm × alle / 100.
    struct Levels {
        var master: Int, own: [Double]
        func actual(_ i: Int) -> Double { own[i] * Double(master) / 100 }

        /// Scherm `i` op `v`%. Hoger dan "Alle schermen": die gaat mee omhoog, de andere schermen houden hun echte helderheid.
        mutating func set(_ i: Int, _ v: Int) {
            if v > master {
                for o in own.indices where o != i { own[o] = min(100, actual(o) * 100 / Double(v)) }
                master = v; own[i] = 100
            } else if master > 0 { own[i] = Double(v) * 100 / Double(master) }
        }

        /// Het scherm zelf staat op `read`% (helderheidstoetsen, knop op de monitor). Tot 2% verschil is afronding, en onder de
        /// ondergrens `low` zegt de gelezen stand niets over de eigen stand: dan blijft alles zoals het was.
        mutating func sync(_ i: Int, read: Int, low: Int) -> Bool {
            guard abs(Double(read) - max(actual(i), Double(low))) > 2.5 else { return false }
            set(i, read)
            return true
        }

        static func selfTest() {
            for step in [1, 3, 7] {
                var l = Levels(master: 50, own: [100, 60])
                for v in stride(from: 50, through: 100, by: step) { l.set(0, v) }
                precondition(abs(l.actual(1) - 30) < 0.001 && l.own[0] == 100, "ander scherm houdt zijn helderheid")
            }
            var l = Levels(master: 0, own: [80, 50])
            l.set(0, 0)
            precondition(!l.sync(0, read: 5, low: 5) && l.own == [80, 50], "ondergrens verandert de verhouding niet")
            l.master = 100
            precondition(!l.sync(0, read: 79, low: 5) && l.sync(0, read: 40, low: 5) && l.own == [40, 50], "toetsen: lager")
            l.master = 50
            precondition(l.sync(0, read: 80, low: 5) && l.master == 80 && l.actual(0) == 80 && abs(l.actual(1) - 25) < 0.001, "toetsen: hoger dan alle schermen")
        }
    }

    private var item: NSStatusItem?
    private var screens: [Screen] = []
    private var building = false, pending = false
    private var lastLook = "", lastMin = 0
    private var menuOpen = false, menuStale = false
    private var edits = 0   // telt elke beweging aan een regelaar: een stand die daarvoor gelezen is, telt niet meer
    private let ddcQueue = DispatchQueue(label: "fusebox.ddc", qos: .userInitiated)
    private var ddcWanted: [String: Int] = [:]   // laatste gevraagde DDC-stand per scherm (oudere opdrachten vervallen)
    /// Monitors die deze sessie via DDC antwoordden. Zwijgt er één even (na slaap, of kort losgekoppeld), dan niet meteen dimmen.
    private struct Known { let max: Int; var own: Double; var missed: Date? }
    private var ddcKnown: [String: Known] = [:]
    /// Schermen opnieuw gezocht: Instellingen › Helderheid ververst zijn lijst.
    static let screensChanged = Notification.Name("fusebox.brightnessScreens")

    private var d: UserDefaults { .standard }
    private var master: Int { get { d.object(forKey: "brightMaster") as? Int ?? 100 } set { d.set(newValue, forKey: "brightMaster") } }
    private var minLevel: Int { max(1, min(d.object(forKey: "brightMin") as? Int ?? 5, 50)) }
    private var style: String { d.string(forKey: "brightStyle") ?? "fusebox" }
    /// Waar het uiterlijk van het menu van afhangt. Alleen teksten vergelijken: dit loopt bij elke opgeslagen instelling.
    private var look: String {
        ([style, "\(minLevel)"] + (style == "fusebox" ? ["theme", "accent", "font"].map { d.string(forKey: $0) ?? "" } : [])).joined(separator: "|")
    }

    // MARK: Aan/uit

    func start() {
        apply()
        NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { BrightnessMenu.shared.apply() }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { BrightnessMenu.shared.rebuildSoon() }
        }
    }

    /// Volgt de instellingen: item tonen of weghalen; bij een andere stijl of ondergrens het menu opnieuw opbouwen.
    func apply() {
        let on = d.object(forKey: "brightnessMenu") as? Bool ?? true
        if !on {
            guard let item else { return }
            NSStatusBar.system.removeStatusItem(item); self.item = nil
            menuOpen = false; menuStale = false
            screens.forEach { $0.overlay?.orderOut(nil) }   // dimmen weg: anders blijft een scherm donker zonder regelaar
            screens = []; ddcKnown = [:]
            NotificationCenter.default.post(name: Self.screensChanged, object: nil)
            return
        }
        if item == nil {
            let i = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
            i.button?.image = NSImage(systemSymbolName: "sun.max", accessibilityDescription: L("Brightness"))
            item = i
            lastMin = minLevel
            rebuild()
        } else if look != lastLook {
            if minLevel != lastMin {   // andere ondergrens: schermen die daar tegenaan zitten meteen bijstellen
                let edge = Double(max(minLevel, lastMin))
                lastMin = minLevel
                for s in screens where actual(s) < edge { set(s, final: true) }
            }
            menu()
        }
    }

    private func rebuildSoon() {
        guard item != nil else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.rebuild() }   // schermen melden zich vaak in een paar stappen
    }

    // MARK: Schermen zoeken

    /// Schermen opnieuw zoeken (DDC-poorten lezen kost tijd: buiten de hoofdthread), overlays opnieuw maken, menu opbouwen.
    func rebuild() {
        guard item != nil else { return }
        if building { pending = true; return }
        building = true
        let ids = Self.activeDisplays(), forced = d.dictionary(forKey: "brightMethod") as? [String: String] ?? [:]
        // Twee dezelfde monitors zonder (of met hetzelfde) serienummer: de tweede krijgt "#2", anders delen ze één stand
        var keys: [CGDirectDisplayID: String] = [:], seen: [String: Int] = [:]
        for id in ids.sorted() {
            let k = Self.key(id)
            seen[k, default: 0] += 1
            keys[id] = seen[k] == 1 ? k : "\(k)#\(seen[k] ?? 0)"
        }
        let names = keys, started = edits
        ddcQueue.async {
            let ports = DDC.ports(), externals = ids.filter { CGDisplayIsBuiltin($0) == 0 }
            var found: [CGDirectDisplayID: Found] = [:]
            for id in externals where forced[names[id] ?? ""] != "overlay" {
                if let p = DDC.port(for: id, in: ports, externals: externals) { found[id] = Found(port: p, read: DDC.read(p)) }
            }
            let result = found
            DispatchQueue.main.async { MainActor.assumeIsolated { self.finish(ids, keys: names, ddc: result, forced: forced, started: started) } }
        }
    }

    private struct Found { let port: DDC.Port; let read: (current: Int, max: Int)? }

    private func finish(_ ids: [CGDirectDisplayID], keys: [CGDirectDisplayID: String], ddc: [CGDirectDisplayID: Found], forced: [String: String], started: Int) {
        building = false
        defer { if pending { pending = false; rebuild() } }
        guard item != nil else { return }
        let saved = d.dictionary(forKey: "brightOwn") as? [String: Int] ?? [:]
        let before = Dictionary(screens.map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })
        for s in screens where s.kind == .ddc { ddcKnown[s.key]?.own = s.own }
        for k in ddcKnown.keys where !keys.values.contains(k) { ddcKnown[k]?.missed = nil }
        // Bestaande dimlagen hergebruiken: weghalen en opnieuw maken laat het scherm even fel oplichten (knipperen)
        var spare = Dictionary(screens.compactMap { s in s.overlay.map { (s.key, $0) } }, uniquingKeysWith: { a, _ in a })
        // Echte helderheid (MacBook, DDC) lezen we van het scherm zelf. Een eigen stand gaat alleen mee bij dezelfde methode:
        // de stand van een dimlaag zegt niets over de monitor zelf, en andersom.
        var reads: [Int: Int] = [:], retry = false
        screens = ids.enumerated().map { i, id in
            let key = keys[id] ?? "\(id)", name = Self.name(id), old = before[key]
            if forced[key] == "overlay" {
                ddcKnown[key] = nil
            } else if CGDisplayIsBuiltin(id) != 0 {
                if let v = Brightness.readBuiltin() {
                    reads[i] = Int(v.rounded())
                    return Screen(id: id, kind: .builtin, key: key, name: name, own: old?.kind == .builtin ? old?.own ?? 100 : 100)
                }
            } else if let x = ddc[id], let r = x.read {
                let own = old?.kind == .overlay ? 100 : old?.own ?? ddcKnown[key]?.own ?? 100
                reads[i] = DDC.percent(r.current, max: r.max)
                ddcKnown[key] = Known(max: r.max, own: own)
                return Screen(id: id, kind: .ddc, key: key, name: name, own: own, port: x.port, ddcMax: r.max)
            } else if let k = ddcKnown[key] {
                // Antwoordt even niet: DDC houden. Ook geen poort: na 3 s nog één keer kijken, dan pas dimmen.
                let port = ddc[id]?.port
                if port == nil, k.missed == nil { ddcKnown[key]?.missed = Date(); retry = true }
                if port != nil || k.missed.map({ Date().timeIntervalSince($0) < 2.5 }) ?? true {
                    return Screen(id: id, kind: .ddc, key: key, name: name, own: k.own, port: port, ddcMax: k.max)
                }
                ddcKnown[key] = nil
            }
            // Van DDC naar dimmen: de monitor houdt zijn eigen (lage) stand, dus de laag begint doorzichtig, ook als "Alle schermen" laag staat
            if old?.kind == .ddc { reads[i] = 100 }
            return Screen(id: id, kind: .overlay, key: key, name: name, own: old?.kind == .overlay ? old?.own ?? 100 : Double(saved[key] ?? 100))
        }
        // Staat het menu open, dan blijft het oude staan tot het sluit: die regelaars moeten blijven werken
        for s in screens { s.slider = before[s.key]?.slider; s.valueLabel = before[s.key]?.valueLabel }
        // Tijdens het zoeken aan een regelaar gezeten: de gelezen stand is dan oud, behalve voor een nieuw scherm
        sync(reads.filter { edits == started || before[screens[$0.key].key]?.kind != screens[$0.key].kind })
        for s in screens where s.kind == .overlay {
            let dark = Self.darkness(max(shown(s), minLevel))
            if let w = spare.removeValue(forKey: s.key), let frame = Self.screen(s.id)?.frame {
                w.setFrame(frame, display: false); w.alphaValue = dark; s.overlay = w
            } else {
                s.overlay = Self.overlayWindow(s.id, alpha: dark)   // meteen op de juiste donkerte, niet eerst doorzichtig
            }
        }
        spare.values.forEach { $0.orderOut(nil) }   // scherm weg (of nu DDC): die laag mag weg
        menu()
        NotificationCenter.default.post(name: Self.screensChanged, object: nil)
        if retry { DispatchQueue.main.asyncAfter(deadline: .now() + 3) { self.rebuild() } }
    }

    // MARK: Toepassen

    private func actual(_ s: Screen) -> Double { s.own * Double(master) / 100 }
    private func shown(_ s: Screen) -> Int { Int(actual(s).rounded()) }

    private func levels<T>(_ change: (inout Levels) -> T) -> T {
        var l = Levels(master: master, own: screens.map(\.own))
        let r = change(&l)
        for (s, own) in zip(screens, l.own) { s.own = own }
        if l.master != master { master = l.master }
        return r
    }

    /// Standen die van de schermen zelf gelezen zijn (index → %) overnemen.
    private func sync(_ reads: [Int: Int]) {
        let low = minLevel
        let changed = levels { l in reads.sorted { $0.key < $1.key }.filter { l.sync($0.key, read: $0.value, low: low) } }
        guard !changed.isEmpty else { return }
        save()
        masterSlider?.integerValue = master; masterLabel?.stringValue = "\(master)%"
        for s in screens { s.slider?.integerValue = shown(s); s.valueLabel?.stringValue = "\(shown(s))%" }
    }

    /// `final`: losgelaten (DDC pas dan: een opdracht duurt ~100 ms). MacBook en dimmen volgen ook tijdens het slepen.
    /// `live`: ook DDC tijdens het schuiven bijwerken (trackpad); wat intussen verouderd is, vervalt.
    private func set(_ s: Screen, final: Bool, live: Bool = false) {
        let v = shown(s)
        s.valueLabel?.stringValue = "\(v)%"
        switch s.kind {
        case .builtin: Self.setBuiltin(s.id, max(v, minLevel))
        case .overlay: s.overlay?.alphaValue = Self.darkness(max(v, minLevel))
        case .ddc:
            guard final || live, let port = s.port else { return }
            let key = s.key, target = max(v, minLevel), raw = DDC.raw(target, max: s.ddcMax)
            ddcWanted[key] = target
            ddcQueue.async {
                let still = DispatchQueue.main.sync { MainActor.assumeIsolated { BrightnessMenu.shared.ddcWanted[key] == target } }
                if still { DDC.write(port, value: raw); if !final { usleep(50_000) } }   // monitors hebben ~50 ms nodig per opdracht
            }
        }
    }

    private func save() {
        d.set(Dictionary(screens.filter { $0.kind == .overlay }.map { ($0.key, Int($0.own.rounded())) }, uniquingKeysWith: { a, _ in a })
                .merging(d.dictionary(forKey: "brightOwn") as? [String: Int] ?? [:]) { new, _ in new }, forKey: "brightOwn")
    }

    @objc private func changed(_ slider: NSSlider) {
        let v = slider.integerValue, final = NSApp.currentEvent?.type != .leftMouseDragged
        edits += 1
        // Op de regelaar zelf zoeken: een nog open menu kan van vóór een schermwissel zijn
        if slider === masterSlider {
            master = v
            screens.forEach { set($0, final: final); $0.slider?.integerValue = shown($0) }   // schermregelaars bewegen mee
        } else if let i = screens.firstIndex(where: { $0.slider === slider }) {
            levels { $0.set(i, v) }
            masterSlider?.integerValue = master
            set(screens[i], final: final)
        }
        masterLabel?.stringValue = "\(master)%"
        if final { save() }
    }

    // MARK: Voor het trackpad (TrackpadActies.swift)

    var lowest: Int { minLevel }

    /// Stand van dit scherm nu; nil = niet te regelen (zonnetje uit en geen ingebouwd scherm).
    func padLevel(_ id: CGDirectDisplayID) -> Double? {
        let builtin = CGDisplayIsBuiltin(id) != 0 ? Brightness.readBuiltin() : nil
        guard let i = screens.firstIndex(where: { $0.id == id }) else { return builtin }
        if screens[i].kind == .builtin, let v = builtin { sync([i: Int(v.rounded())]); return v }
        return actual(screens[i])
    }

    /// Eén scherm zetten, precies zoals met zijn regelaar in het menu.
    func padSet(_ id: CGDirectDisplayID, _ v: Int, final: Bool) {
        guard let i = screens.firstIndex(where: { $0.id == id }) else {
            if CGDisplayIsBuiltin(id) != 0 { Self.setBuiltin(id, max(v, minLevel)) }
            return
        }
        edits += 1
        levels { $0.set(i, v) }
        set(screens[i], final: final, live: true)
        screens[i].slider?.integerValue = shown(screens[i])
        masterSlider?.integerValue = master; masterLabel?.stringValue = "\(master)%"
        if final { save() }
    }

    /// Alle schermen samen, zoals de bovenste regelaar in het menu; nil = zonnetje staat uit.
    var padAll: Double? { screens.isEmpty ? nil : Double(master) }
    func padSetAll(_ v: Int, final: Bool) {
        edits += 1
        master = v
        for s in screens { set(s, final: final, live: true); s.slider?.integerValue = shown(s) }
        masterSlider?.integerValue = master; masterLabel?.stringValue = "\(master)%"
        if final { save() }
    }

    // MARK: Menu

    private weak var masterLabel: NSTextField?
    private weak var masterSlider: NSSlider?

    private func menu() {
        guard let item else { return }
        if menuOpen { menuStale = true; return }   // niet onder je muis vervangen: na het sluiten
        lastLook = look
        actions = [:]
        let m = NSMenu()
        m.delegate = self
        let (top, ms, label) = row(L("All screens"), value: master, bold: true, method: nil)
        masterLabel = label; masterSlider = ms
        m.addItem(top)
        m.addItem(.separator())
        for s in screens {
            let method = Self.method(s.kind)
            let (mi, slider, label) = row(s.kind == .builtin ? "MacBook" : s.name, value: shown(s), bold: false, method: method)   // regelaar = echte helderheid
            s.slider = slider; s.valueLabel = label
            m.addItem(mi)
        }
        m.addItem(.separator())
        let settings = NSMenuItem(title: L("Brightness settings"), action: nil, keyEquivalent: "")
        settings.image = NSImage(systemSymbolName: "gearshape", accessibilityDescription: nil)
        settings.submenu = settingsMenu()
        m.addItem(settings)
        item.menu = m
    }

    private func settingsMenu() -> NSMenu {
        let m = NSMenu()
        m.addItem(header(L("Style")))
        for (id, title) in [("fusebox", L("Fusebox style")), ("system", L("System style"))] {
            let i = action(title) { UserDefaults.standard.set(id, forKey: "brightStyle") }
            i.state = style == id ? .on : .off
            m.addItem(i)
        }
        m.addItem(.separator())
        m.addItem(header(L("Lowest level")))
        for v in [1, 5, 10, 20] {
            let i = action("\(v)%") { UserDefaults.standard.set(v, forKey: "brightMin") }
            i.state = minLevel == v ? .on : .off
            m.addItem(i)
        }
        let externals = screens.filter { $0.kind != .builtin }
        if !externals.isEmpty {
            m.addItem(.separator())
            m.addItem(header(L("Method per screen")))
            for s in externals {
                let forced = (d.dictionary(forKey: "brightMethod") as? [String: String] ?? [:])[s.key] == "overlay"
                let sub = NSMenu()
                for (always, title) in [(false, L("Automatic (DDC when the monitor allows it)")), (true, L("Always dim with an overlay"))] {
                    let key = s.key
                    let i = action(title) {
                        var all = UserDefaults.standard.dictionary(forKey: "brightMethod") as? [String: String] ?? [:]
                        all[key] = always ? "overlay" : nil
                        UserDefaults.standard.set(all, forKey: "brightMethod")
                        BrightnessMenu.shared.rebuild()
                    }
                    i.state = forced == always ? .on : .off
                    sub.addItem(i)
                }
                let i = NSMenuItem(title: s.name, action: nil, keyEquivalent: "")
                i.submenu = sub
                m.addItem(i)
            }
        }
        m.addItem(.separator())
        m.addItem(action(L("Find screens again")) { BrightnessMenu.shared.rebuild() })
        m.addItem(action(L("Hide from menu bar")) { UserDefaults.standard.set(false, forKey: "brightnessMenu") })
        m.addItem(action(L("More settings…")) { Hotkey.openSettings(.brightness) })
        return m
    }

    private func header(_ t: String) -> NSMenuItem {
        let i = NSMenuItem(title: t, action: nil, keyEquivalent: "")
        i.isEnabled = false
        return i
    }

    private var actions: [Int: () -> Void] = [:]
    private func action(_ title: String, _ run: @escaping () -> Void) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: #selector(runAction(_:)), keyEquivalent: "")
        i.target = self
        i.tag = actions.count + 1000
        actions[i.tag] = run
        return i
    }
    @objc private func runAction(_ i: NSMenuItem) { actions[i.tag]?() }

    /// Eén regel: naam (+ methode klein), percentage rechts, regelaar eronder. Fusebox-stijl: kleur en lettertype van je stijl.
    private func row(_ title: String, value: Int, bold: Bool, method: String?) -> (NSMenuItem, NSSlider, NSTextField) {
        let fusebox = style == "fusebox"
        let theme = Theme.resolved(d.string(forKey: "theme") ?? "instrument")
        let size = NSFont.systemFontSize
        func font(_ weight: NSFont.Weight, _ s: CGFloat) -> NSFont {
            let base = NSFont.systemFont(ofSize: s, weight: weight)
            guard fusebox else { return base }
            let design: NSFontDescriptor.SystemDesign
            switch theme.font {   // zelfde keuzes als AppFont.font
            case .style: design = theme.design == .monospaced ? .monospaced : theme.design == .rounded ? .rounded : theme.design == .serif ? .serif : .default
            case .sfPro: design = .default
            case .rounded: design = .rounded
            case .mono: design = .monospaced
            case .serif: design = .serif
            case .montserrat, .ubuntu:
                let w = weight == .semibold ? 8 : weight == .medium ? 6 : 5   // schaal van NSFontManager: 5 = gewoon
                return NSFontManager.shared.font(withFamily: theme.font == .ubuntu ? "Ubuntu" : "Montserrat", traits: [], weight: w, size: s) ?? base
            }
            return base.fontDescriptor.withDesign(design).flatMap { NSFont(descriptor: $0, size: s) } ?? base
        }
        let view = NSView(frame: NSRect(x: 0, y: 0, width: 280, height: 50))
        let name = NSTextField(labelWithString: title)
        name.font = font(bold ? .semibold : .regular, size)
        name.lineBreakMode = .byTruncatingTail
        name.frame = NSRect(x: 16, y: 27, width: 190, height: 17)
        view.addSubview(name)
        if let method {
            let m = NSTextField(labelWithString: method)
            m.font = font(.regular, size - 3)
            m.textColor = .secondaryLabelColor
            m.sizeToFit()
            m.frame.origin = NSPoint(x: min(16 + name.intrinsicContentSize.width + 6, 200), y: 28)
            view.addSubview(m)
        }
        let pct = NSTextField(labelWithString: "\(value)%")
        pct.font = fusebox ? font(.medium, size - 1) : .monospacedDigitSystemFont(ofSize: size - 1, weight: .regular)
        pct.textColor = .secondaryLabelColor
        pct.alignment = .right
        pct.frame = NSRect(x: 214, y: 27, width: 50, height: 17)
        view.addSubview(pct)
        let slider = NSSlider(value: Double(value), minValue: 0, maxValue: 100, target: self, action: #selector(changed(_:)))
        slider.frame = NSRect(x: 16, y: 4, width: 248, height: 20)
        slider.isContinuous = true
        if fusebox { slider.trackFillColor = NSColor(theme.accent) }
        view.addSubview(slider)
        let mi = NSMenuItem()
        mi.view = view
        return (mi, slider, pct)
    }

    // MARK: Voor Instellingen › Helderheid

    struct Info: Identifiable { let id: String; let name: String; let method: String; let external: Bool; let forced: Bool }

    var info: [Info] {
        let forced = d.dictionary(forKey: "brightMethod") as? [String: String] ?? [:]
        return screens.map { s in
            Info(id: s.key, name: s.kind == .builtin ? "MacBook" : s.name, method: Self.method(s.kind), external: s.kind != .builtin, forced: forced[s.key] == "overlay")
        }
    }

    func force(_ key: String, overlay: Bool) {
        var all = d.dictionary(forKey: "brightMethod") as? [String: String] ?? [:]
        all[key] = overlay ? "overlay" : nil
        d.set(all, forKey: "brightMethod")
        rebuild()
    }

    static func method(_ k: Kind) -> String {
        switch k { case .builtin: L("backlight"); case .ddc: "DDC"; case .overlay: L("dimming") }
    }

    // MARK: Hulpjes

    static func activeDisplays() -> [CGDirectDisplayID] {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16), n: UInt32 = 0
        CGGetActiveDisplayList(16, &ids, &n)
        return Array(ids.prefix(Int(n)))
    }

    /// Vaste sleutel per scherm (id's wisselen tussen sessies): fabrikant-model-serienummer.
    static func key(_ id: CGDirectDisplayID) -> String {
        CGDisplayIsBuiltin(id) != 0 ? "builtin" : "\(CGDisplayVendorNumber(id))-\(CGDisplayModelNumber(id))-\(CGDisplaySerialNumber(id))"
    }

    static func screen(_ id: CGDirectDisplayID) -> NSScreen? {
        NSScreen.screens.first { ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == id }
    }

    static func name(_ id: CGDirectDisplayID) -> String { screen(id)?.localizedName ?? L("Screen") }

    private typealias SetFn = @convention(c) (UInt32, Float) -> Int32
    private static let setFn: SetFn? = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_LAZY)
        .flatMap { dlsym($0, "DisplayServicesSetBrightness") }.map { unsafeBitCast($0, to: SetFn.self) }
    static func setBuiltin(_ id: CGDirectDisplayID, _ v: Int) { _ = setFn?(id, Float(min(max(v, 1), 100)) / 100) }

    /// Zwart, half-doorzichtig venster over het hele scherm: klikken gaan erdoorheen, boven alles van macOS (ook menu's en Bedieningspaneel).
    /// Helderheid 0–100 → donkerte van de laag: hooguit 80% donker.
    static func darkness(_ v: Int) -> CGFloat { 0.8 * (1 - CGFloat(min(max(v, 0), 100)) / 100) }

    static func overlayWindow(_ id: CGDirectDisplayID, alpha: CGFloat) -> NSWindow? {
        guard let screen = screen(id) else { return nil }
        // Een NSPanel telt niet mee als "laatste venster": Fusebox stopt dan nog gewoon met "Keep measuring" uit
        let w = NSPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        w.hidesOnDeactivate = false
        w.canHide = false   // Fusebox verbergen (sneltoets, ⌘H) mag het scherm niet ineens fel maken
        w.setFrame(screen.frame, display: false)
        w.backgroundColor = .black
        w.isOpaque = false
        w.hasShadow = false
        w.ignoresMouseEvents = true
        w.isReleasedWhenClosed = false
        w.level = NSWindow.Level(rawValue: Int(CGShieldingWindowLevel()))   // menu's liggen op 101, het volumebeeld van macOS op 2005: die bleven anders fel
        w.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        w.sharingType = .none   // niet in schermopnames van Fusebox zelf
        w.alphaValue = alpha
        w.orderFrontRegardless()
        return w
    }
}

// MARK: - Menu open: de echte stand tonen (helderheidstoetsen, automatische helderheid, knop op de monitor)

extension BrightnessMenu: NSMenuDelegate {
    func menuWillOpen(_ menu: NSMenu) {
        menuOpen = true
        if let i = screens.firstIndex(where: { $0.kind == .builtin }), let v = Brightness.readBuiltin() { sync([i: Int(v.rounded())]) }
        let ask = screens.compactMap { s in s.kind == .ddc ? s.port.map { (key: s.key, port: $0) } : nil }, started = edits
        guard !ask.isEmpty else { return }
        ddcQueue.async {
            var read: [String: Int] = [:]
            for a in ask { read[a.key] = DDC.read(a.port).map { DDC.percent($0.current, max: $0.max) } }
            let result = read
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard self.edits == started else { return }   // intussen zelf geschoven: niet overschrijven
                    self.sync(Dictionary(uniqueKeysWithValues: self.screens.indices.compactMap { i in
                        self.screens[i].kind == .ddc ? result[self.screens[i].key].map { (i, $0) } : nil
                    }))
                }
            }
        }
    }

    func menuDidClose(_ menu: NSMenu) {
        menuOpen = false
        // Een slag later: de actie van het gekozen menu-item komt pas na het sluiten
        DispatchQueue.main.async { MainActor.assumeIsolated { if self.menuStale, !self.menuOpen { self.menuStale = false; self.menu() } } }
    }
}
