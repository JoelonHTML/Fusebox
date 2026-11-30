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
        var own: Int
        var port: DDC.Port?
        var overlay: NSWindow?
        weak var slider: NSSlider?
        weak var valueLabel: NSTextField?
        init(id: CGDirectDisplayID, kind: Kind, key: String, name: String, own: Int, port: DDC.Port?) {
            self.id = id; self.kind = kind; self.key = key; self.name = name; self.own = own; self.port = port
        }
    }

    private var item: NSStatusItem?
    private var screens: [Screen] = []
    private var building = false, pending = false
    private var lastStyle = "", lastMin = 0
    private let ddcQueue = DispatchQueue(label: "fusebox.ddc", qos: .userInitiated)
    private var ddcWanted: [String: Int] = [:]   // laatste gevraagde DDC-stand per scherm (oudere opdrachten vervallen)

    private var d: UserDefaults { .standard }
    private var master: Int { get { d.object(forKey: "brightMaster") as? Int ?? 100 } set { d.set(newValue, forKey: "brightMaster") } }
    private var minLevel: Int { max(1, min(d.object(forKey: "brightMin") as? Int ?? 5, 50)) }
    private var style: String { d.string(forKey: "brightStyle") ?? "fusebox" }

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
            if let item { NSStatusBar.system.removeStatusItem(item); self.item = nil }
            screens.forEach { $0.overlay?.orderOut(nil) }   // dimmen weg: anders blijft een scherm donker zonder regelaar
            screens = []
            return
        }
        if item == nil {
            let i = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
            i.button?.image = NSImage(systemSymbolName: "sun.max", accessibilityDescription: L("Brightness"))
            item = i
            rebuild()
        } else if style != lastStyle || minLevel != lastMin {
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
        let keys = Dictionary(uniqueKeysWithValues: ids.map { ($0, Self.key($0)) })
        ddcQueue.async {
            let ports = DDC.ports(), externals = ids.filter { CGDisplayIsBuiltin($0) == 0 }
            var found: [CGDirectDisplayID: (port: DDC.Port, pct: Int)] = [:]
            for id in externals where forced[keys[id] ?? ""] != "overlay" {
                if let p = DDC.port(for: id, in: ports, externals: externals), let r = DDC.read(p) { found[id] = (p, r.current * 100 / max(r.max, 1)) }
            }
            let result = found
            DispatchQueue.main.async { MainActor.assumeIsolated { self.finish(ids, keys: keys, ddc: result, forced: forced) } }
        }
    }

    private func finish(_ ids: [CGDirectDisplayID], keys: [CGDirectDisplayID: String], ddc: [CGDirectDisplayID: (port: DDC.Port, pct: Int)], forced: [String: String]) {
        building = false
        defer { if pending { pending = false; rebuild() } }
        guard item != nil else { return }
        let saved = d.dictionary(forKey: "brightOwn") as? [String: Int] ?? [:]
        let previous = Dictionary(screens.map { ($0.key, $0.own) }, uniquingKeysWith: { a, _ in a })
        // Bestaande dimlagen hergebruiken: weghalen en opnieuw maken laat het scherm even fel oplichten (knipperen)
        var spare = Dictionary(screens.compactMap { s in s.overlay.map { (s.key, $0) } }, uniquingKeysWith: { a, _ in a })
        let m = max(master, 1)
        // Echte helderheid (MacBook, DDC) lezen we van het scherm zelf; de eigen stand is dat gedeeld door "alle schermen"
        func own(fromActual a: Int) -> Int { min(100, a * 100 / m) }
        screens = ids.map { id in
            let key = keys[id] ?? "\(id)", name = Self.name(id)
            if forced[key] != "overlay", CGDisplayIsBuiltin(id) != 0, let v = Brightness.builtin(now: Date.distantFuture) {   // vers lezen
                return Screen(id: id, kind: .builtin, key: key, name: name, own: previous[key] ?? own(fromActual: Int(v.rounded())), port: nil)
            }
            if let x = ddc[id] { return Screen(id: id, kind: .ddc, key: key, name: name, own: previous[key] ?? own(fromActual: x.pct), port: x.port) }
            let s = Screen(id: id, kind: .overlay, key: key, name: name, own: previous[key] ?? saved[key] ?? 100, port: nil)
            let dark = Self.darkness(s.own * m / 100)
            if let w = spare.removeValue(forKey: key), let frame = Self.screen(id)?.frame {
                w.setFrame(frame, display: false); w.alphaValue = dark; s.overlay = w
            } else {
                s.overlay = Self.overlayWindow(id, alpha: dark)   // meteen op de juiste donkerte, niet eerst doorzichtig
            }
            return s
        }
        spare.values.forEach { $0.orderOut(nil) }   // scherm weg (of nu DDC): die laag mag weg
        menu()
    }

    // MARK: Toepassen

    private func actual(_ s: Screen) -> Int { s.own * master / 100 }

    /// `final`: losgelaten (DDC pas dan: een opdracht duurt ~100 ms). MacBook en dimmen volgen ook tijdens het slepen.
    private func set(_ s: Screen, final: Bool) {
        let v = actual(s)
        switch s.kind {
        case .builtin: Self.setBuiltin(s.id, max(v, minLevel))
        case .overlay: s.overlay?.alphaValue = Self.darkness(v)
        case .ddc:
            guard final, let port = s.port else { return }
            let key = s.key, target = max(v, minLevel)
            ddcWanted[key] = target
            ddcQueue.async {
                let still = DispatchQueue.main.sync { MainActor.assumeIsolated { BrightnessMenu.shared.ddcWanted[key] == target } }
                if still { DDC.write(port, value: target) }
            }
        }
        s.valueLabel?.stringValue = "\(v)%"
    }

    private func save() {
        d.set(Dictionary(screens.filter { $0.kind == .overlay }.map { ($0.key, $0.own) }, uniquingKeysWith: { a, _ in a })
                .merging(d.dictionary(forKey: "brightOwn") as? [String: Int] ?? [:]) { new, _ in new }, forKey: "brightOwn")
    }

    @objc private func changed(_ slider: NSSlider) {
        let v = slider.integerValue, final = NSApp.currentEvent?.type != .leftMouseDragged
        if slider.tag == -1 {
            master = v
            screens.forEach { set($0, final: final); $0.slider?.integerValue = actual($0) }   // schermregelaars bewegen mee
        } else if screens.indices.contains(slider.tag) {
            let s = screens[slider.tag]
            if v <= master, master > 0 {
                s.own = v * 100 / master
            } else {
                // Hoger dan "Alle schermen": die gaat mee omhoog, de andere schermen houden hun echte helderheid
                for o in screens where o !== s { o.own = min(100, actual(o) * 100 / max(v, 1)) }
                master = v; s.own = 100
                masterSlider?.integerValue = v
            }
            set(s, final: final)
        }
        masterLabel?.stringValue = "\(master)%"
        if final { save() }
    }

    // MARK: Menu

    private weak var masterLabel: NSTextField?
    private weak var masterSlider: NSSlider?

    private func menu() {
        guard let item else { return }
        lastStyle = style; lastMin = minLevel
        actions = [:]
        let m = NSMenu()
        let (top, ms, label) = row(L("All screens"), value: master, tag: -1, bold: true, method: nil)
        masterLabel = label; masterSlider = ms
        m.addItem(top)
        m.addItem(.separator())
        for (i, s) in screens.enumerated() {
            let method = Self.method(s.kind)
            let (mi, slider, label) = row(s.kind == .builtin ? "MacBook" : s.name, value: actual(s), tag: i, bold: false, method: method)   // regelaar = echte helderheid
            s.slider = slider; s.valueLabel = label
            label.stringValue = "\(actual(s))%"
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
        m.addItem(action(L("More settings…")) {
            UserDefaults.standard.set("brightness", forKey: "settingsTab")
            NSApp.activate()
            NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
        })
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
    private func row(_ title: String, value: Int, tag: Int, bold: Bool, method: String?) -> (NSMenuItem, NSSlider, NSTextField) {
        let fusebox = style == "fusebox"
        let theme = Theme.resolved(d.string(forKey: "theme") ?? "instrument")
        let size = NSFont.systemFontSize
        func font(_ weight: NSFont.Weight, _ s: CGFloat) -> NSFont {
            let base = NSFont.systemFont(ofSize: s, weight: weight)
            guard fusebox else { return base }
            switch theme.design {
            case .monospaced: return .monospacedSystemFont(ofSize: s, weight: weight)
            case .rounded: return base.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: s) } ?? base
            case .serif: return base.fontDescriptor.withDesign(.serif).flatMap { NSFont(descriptor: $0, size: s) } ?? base
            default: return base
            }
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
        slider.tag = tag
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

    /// Zwart, half-doorzichtig venster over het hele scherm: klikken gaan erdoorheen, boven menubalk en Dock, onder menu's.
    /// Helderheid 0–100 → donkerte van de laag: hooguit 80% donker.
    static func darkness(_ v: Int) -> CGFloat { 0.8 * (1 - CGFloat(min(max(v, 0), 100)) / 100) }

    static func overlayWindow(_ id: CGDirectDisplayID, alpha: CGFloat) -> NSWindow? {
        guard let screen = screen(id) else { return nil }
        let w = NSWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        w.setFrame(screen.frame, display: false)
        w.backgroundColor = .black
        w.isOpaque = false
        w.hasShadow = false
        w.ignoresMouseEvents = true
        w.isReleasedWhenClosed = false
        w.level = NSWindow.Level(rawValue: NSWindow.Level.popUpMenu.rawValue - 1)
        w.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        w.sharingType = .none   // niet in schermopnames van Fusebox zelf
        w.alphaValue = alpha
        w.orderFrontRegardless()
        return w
    }
}
