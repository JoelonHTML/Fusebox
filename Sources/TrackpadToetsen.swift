import AppKit
import Carbon.HIToolbox
import SwiftUI

// MARK: - Trackpad: welke toets of combinatie je vasthoudt. Meer dan één mag, elk met een eigen indeling van de randen.
// Alleen modifiers (rechter ⌘, fn, ⌃+⌥): bekeken zodra er een vinger ligt, links en rechts apart.
// Met een gewone toets erbij (⌃⌥K, F13): aangemeld als sneltoets, dan typt hij niets in je app. Zonder toestemming van macOS.

struct PadKey: Equatable, Sendable {
    /// Alleen modifiers: de apparaatbits hieronder. Met een toets: Carbon-modifiers.
    var mods: Int
    var code: Int?
    var name = ""   // naam van de toets zoals bij het opnemen; alleen met `code`

    static let start = PadKey(mods: 0x10)

    /// (bit in de ruwe modifiers, toetscode); macOS geeft niet altijd allebei.
    static let sides: [(bit: Int, code: CGKeyCode)] = [
        (0x01, 59), (0x2000, 62), (0x20, 58), (0x40, 61), (0x02, 56), (0x04, 60), (0x08, 55), (0x10, 54), (0x80_0000, 63),
    ]
    private static func sideName(_ bit: Int) -> String {
        switch bit {
        case 0x01: L("Left ⌃"); case 0x2000: L("Right ⌃"); case 0x20: L("Left ⌥"); case 0x40: L("Right ⌥"); case 0x02: L("Left ⇧")
        case 0x04: L("Right ⇧"); case 0x08: L("Left ⌘"); case 0x10: L("Right ⌘"); default: "fn"
        }
    }
    var title: String {
        guard code != nil else { return Self.sides.filter { mods & $0.bit != 0 }.map { Self.sideName($0.bit) }.joined(separator: " + ") }
        return (mods & controlKey != 0 ? "⌃" : "") + (mods & optionKey != 0 ? "⌥" : "") + (mods & shiftKey != 0 ? "⇧" : "") + (mods & cmdKey != 0 ? "⌘" : "") + name
    }
    var valid: Bool {
        guard let code else { return mods != 0 && mods & ~Self.sides.reduce(0) { $0 | $1.bit } == 0 }
        return (0...127).contains(code) && Hotkey.storable(code: code, mods: mods) && !name.isEmpty && name.count < 12
    }
    /// ⌘-klikken in het midden blijft van je app zolang je niet tekent.
    var usesCommand: Bool { code == nil ? mods & 0x18 != 0 : mods & cmdKey != 0 }

    /// Losse toetsen waarmee je typt: die mogen niet als sneltoets, anders kun je ze nergens meer typen.
    private static let typing: Set<Int> = Set(0...50).union([kVK_ISO_Section, kVK_JIS_Yen, kVK_JIS_Underscore, kVK_LeftArrow, kVK_RightArrow, kVK_UpArrow, kVK_DownArrow,
                                                          kVK_ForwardDelete]).union(kVK_ANSI_KeypadDecimal...kVK_ANSI_Keypad9)
    var typesToo: Bool { code.map { mods & ~shiftKey == 0 && Self.typing.contains($0) } ?? false }

    /// Links en rechts van dezelfde toets.
    private static let pairs = [0x2001, 0x60, 0x06, 0x18, 0x80_0000]
    /// Zegt `flags` al welke kant het is, dan telt alleen dat, net als bij het opnemen. De losse toetsstand kan bij de rechtertoets
    /// ook de linker melden; samen lijkt dat op allebei en past rechter ⌘ nooit. Die stand is er dus alleen voor als de kant ontbreekt.
    static func modifiers(flags: Int, isDown: (CGKeyCode) -> Bool) -> Int {
        pairs.reduce(0) { sum, pair in
            let known = flags & pair
            return sum | (known != 0 ? known : sides.reduce(0) { $0 | ($1.bit & pair != 0 && isDown($1.code) ? $1.bit : 0) })
        }
    }
    private static func modifiersDown(_ source: CGEventSourceStateID) -> Int {
        modifiers(flags: Int(truncatingIfNeeded: CGEventSource.flagsState(source).rawValue)) { CGEventSource.keyState(source, key: $0) }
    }
    /// Eerst het toetsenbord zelf, dan wat apps ervan zien: een programma dat toetsen omzet verandert alleen dat laatste, en daar kijkt het opnemen naar.
    private static let sources: [CGEventSourceStateID] = [.hidSystemState, .combinedSessionState]
    private static func carbon(_ down: Int) -> Int {
        (down & 0x18 != 0 ? cmdKey : 0) | (down & 0x60 != 0 ? optionKey : 0) | (down & 0x2001 != 0 ? controlKey : 0) | (down & 0x06 != 0 ? shiftKey : 0)
    }
    /// `down` = modifiers nu. Precies deze, niet meer: ⌃⌥ is een andere combinatie dan ⌃.
    func matches(_ down: Int, pressed: (Int) -> Bool) -> Bool {
        guard let code else { return mods != 0 && down == mods }
        return Self.carbon(down) & mods == mods && pressed(code)
    }
    private func pressed(_ code: Int) -> Bool {
        typesToo ? CGEventSource.keyState(.hidSystemState, key: CGKeyCode(code)) : PadHotkeys.isDown(self)
    }
    var held: Bool { Self.sources.contains { matches(Self.modifiersDown($0), pressed: pressed) } }
    static func held(_ keys: [PadKey]) -> Int? {
        for source in sources {
            let down = modifiersDown(source)
            // Met een toets erbij gaat voor: ⌃⌥K houdt ook ⌃⌥ vast
            if let i = keys.firstIndex(where: { $0.code != nil && $0.matches(down, pressed: $0.pressed) })
                ?? keys.firstIndex(where: { $0.code == nil && $0.matches(down) { _ in false } }) { return i }
        }
        return nil
    }
}

/// Eén toets(combinatie) met per rand een eigen functie; "" = zoals ingesteld bij "Randen".
struct PadLayer: Equatable {
    var key: PadKey
    var own: [PadZone: String] = [:]
    static let zones: [PadZone] = [.left, .right, .top, .bottom], most = 5

    /// "<modifiers> <toetscode> <links,rechts,boven,onder> <naam>"
    var raw: String { "\(key.mods) \(key.code ?? -1) \(Self.zones.map { own[$0] ?? "" }.joined(separator: ",")) \(key.name)" }

    init(key: PadKey) { self.key = key }
    init?(raw: String) {
        let p = raw.split(separator: " ", maxSplits: 3, omittingEmptySubsequences: false).map(String.init)
        guard p.count == 4, let mods = Int(p[0]), let code = Int(p[1]) else { return nil }
        key = PadKey(mods: mods, code: code < 0 ? nil : code, name: code < 0 ? "" : p[3])
        guard key.valid else { return nil }
        for (z, v) in zip(Self.zones, p[2].split(separator: ",", omittingEmptySubsequences: false)) where PadSlide(rawValue: String(v)) != nil { own[z] = String(v) }
    }
    /// Nooit leeg: zonder toets zou het trackpad onbruikbaar of het paneel onbereikbaar zijn.
    static func list(_ raw: String) -> [PadLayer] {
        let l = raw.split(separator: "\n").compactMap { PadLayer(raw: String($0)) }.prefix(most)
        return l.isEmpty ? [PadLayer(key: .start)] : Array(l)
    }
    static func raw(_ l: [PadLayer]) -> String { l.map(\.raw).joined(separator: "\n") }
}

/// Combinaties met een gewone toets: macOS meldt indrukken en loslaten, en je app krijgt de toets niet.
enum PadHotkeys {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var keys: [PadKey] = []
    nonisolated(unsafe) private static var down: Set<UInt32> = []
    @MainActor private static var refs: [EventHotKeyRef] = []
    @MainActor private static var handler: EventHandlerRef?
    /// Tijdens het opnemen staat alles uit, anders is een bestaande combinatie niet opnieuw op te nemen.
    @MainActor static var suspended = false { didSet { PadControl.shared.apply() } }

    static func isDown(_ k: PadKey) -> Bool {
        lock.withLock { keys.firstIndex(of: k).map { down.contains(100 + UInt32($0)) } ?? false }
    }

    @MainActor static func apply(_ all: [PadKey]) {
        let want = suspended ? [] : all.filter { $0.code != nil && !$0.typesToo }
        guard want != lock.withLock({ keys }) else { return }
        refs.forEach { UnregisterEventHotKey($0) }
        refs = []
        lock.withLock { keys = want; down = [] }
        guard !want.isEmpty else { return }
        if handler == nil {
            var specs = [kEventHotKeyPressed, kEventHotKeyReleased].map { EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32($0)) }
            InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
                let id = Hotkey.id(of: event)
                guard id >= 100 else { return OSStatus(eventNotHandledErr) }   // de sneltoets van Fusebox zelf (Sneltoets.swift)
                PadHotkeys.mark(id, GetEventKind(event) == UInt32(kEventHotKeyPressed))
                return noErr
            }, 2, &specs, nil, &handler)
        }
        for (i, k) in want.enumerated() {
            var ref: EventHotKeyRef?
            RegisterEventHotKey(UInt32(k.code ?? 0), UInt32(k.mods), EventHotKeyID(signature: 0x4642_4F58, id: 100 + UInt32(i)), GetApplicationEventTarget(), 0, &ref)
            if let ref { refs.append(ref) }
        }
    }
    private static func mark(_ id: UInt32, _ on: Bool) { lock.withLock { if on { down.insert(id) } else { down.remove(id) } } }
}

// MARK: - Opnemen

/// Knop die een toets of combinatie opneemt. Alleen modifiers: telt zodra je alles loslaat. Esc stopt zonder te wijzigen.
struct PadKeyRecorder: View {
    let title: String
    let taken: [PadKey]
    let save: (PadKey) -> Void
    @State private var recording = false
    @State private var monitor: Any?
    @State private var held = 0
    @State private var spoiled = false   // er zat een geweigerde toets bij: wachten tot alles los is
    @MainActor private static var active: (() -> Void)?   // één opname tegelijk
    @State private var note: String?

    var body: some View {
        VStack(alignment: .trailing, spacing: 3) {
            Button { recording ? stop() : start() } label: {
                HStack(spacing: 6) {
                    if recording { Image(systemName: "record.circle").foregroundStyle(.red) }
                    Text(!recording ? title : held == 0 ? L("Press keys… (Esc stops)") : PadKey(mods: held).title)
                }
            }
            if let note { Text(note).font(.caption).foregroundStyle(.orange) }
        }
        .onDisappear { if recording { stop() } }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in if recording { stop() } }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in if recording { stop() } }   // ander venster van Fusebox
    }

    private func start() {
        Self.active?()
        Self.active = { stop() }
        recording = true; held = 0; spoiled = false; note = nil
        PadHotkeys.suspended = true
        Hotkey.suspended = true; Hotkey.apply()
        if let m = monitor { NSEvent.removeMonitor(m) }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { e in
            if e.type == .flagsChanged { modifiers(Int(e.modifierFlags.rawValue)) } else if !e.isARepeat { key(e) }
            return nil   // toets niet doorgeven
        }
    }

    private func modifiers(_ flags: Int) {
        let now = PadKey.sides.reduce(0) { $0 | (flags & $1.bit) }
        if now != 0 { if !spoiled { held |= now }; return }
        let all = held, bad = spoiled
        held = 0; spoiled = false
        if all != 0, !bad { finish(PadKey(mods: all)) }
    }

    private func key(_ e: NSEvent) {
        let code = Int(e.keyCode), f = e.modifierFlags.intersection([.command, .option, .control, .shift])
        if code == kVK_Escape { stop(); return }
        spoiled = true
        // fn + F-toets of pijl zet fn erbij; die hoort bij de toets zelf
        guard let name = Self.names[code] ?? Hotkey.keyName(keyCode: code, chars: e.charactersIgnoringModifiers) else { NSSound.beep(); return }
        let k = PadKey(mods: Hotkey.carbon(f), code: code, name: name)
        let d = UserDefaults.standard
        if k.typesToo { finish(k); return }
        if d.integer(forKey: "hotkeyCode") == code, d.integer(forKey: "hotkeyMods") == k.mods { refuse(L("Fusebox already uses this shortcut.")); return }
        switch Hotkey.conflicts(code: code, mods: k.mods, system: Hotkey.systemKeys(), menu: Hotkey.menuKeys(for: e)) {
        case .macOS: refuse(L("macOS already uses this shortcut."))
        case .fusebox: refuse(L("Fusebox already uses this shortcut."))
        case nil: finish(k)
        }
    }
    private static let names = [kVK_Delete: "⌫", kVK_ForwardDelete: "⌦", kVK_Help: "Help", kVK_ANSI_KeypadEnter: "⌤", kVK_ANSI_KeypadClear: "⌧"]

    private func refuse(_ why: String) { note = why; held = 0; NSSound.beep() }   // blijven luisteren

    private func finish(_ k: PadKey) {
        guard k.valid, !taken.contains(k) else { refuse(L("You already have this one.")); return }
        stop(); save(k)
    }

    private func stop() {
        recording = false; held = 0; Self.active = nil
        if let m = monitor { NSEvent.removeMonitor(m); monitor = nil }
        Hotkey.suspended = false; Hotkey.apply()
        PadHotkeys.suspended = false
    }
}

extension PadKey {
    static func selfTest() {
        let none: (Int) -> Bool = { _ in false }, all: (Int) -> Bool = { _ in true }
        precondition(PadKey(mods: 0x10).matches(0x10, pressed: none) && !PadKey(mods: 0x10).matches(0x18, pressed: none) && !PadKey(mods: 0x10).matches(0, pressed: none), "rechter ⌘, precies")
        precondition(modifiers(flags: 0x10_0010) { [54, 55].contains($0) } == 0x10, "rechter ⌘, ook als de toetsstand links erbij meldt")
        precondition(modifiers(flags: 0x10_0008) { $0 == 55 } == 0x08 && modifiers(flags: 0x10_0018) { _ in false } == 0x18, "linker ⌘, en echt allebei")
        precondition(modifiers(flags: 0x10_0000) { $0 == 54 } == 0x10 && modifiers(flags: 0x10_0010) { $0 == 58 } == 0x30 && modifiers(flags: 0) { _ in false } == 0, "kant uit de toetsstand")
        precondition(PadKey(mods: 0x21).matches(0x21, pressed: none) && !PadKey(mods: 0x21).matches(0x20, pressed: none), "twee modifiers")
        let combo = PadKey(mods: controlKey | optionKey, code: kVK_ANSI_K, name: "K")
        precondition(combo.matches(0x2020, pressed: all) && !combo.matches(0x2020, pressed: none) && !combo.matches(0x20, pressed: all), "⌃⌥K, links of rechts")
        precondition(combo.title == "⌃⌥K" && !combo.typesToo && PadKey(mods: 0, code: kVK_ANSI_K, name: "K").typesToo && !PadKey(mods: 0, code: kVK_F13, name: "F13").typesToo, "typt ook")
        precondition(!PadKey(mods: 0).valid && !PadKey(mods: 1 << 30).valid && !PadKey(mods: 0, code: 300, name: "x").valid && PadKey(mods: 0x80_0000).valid, "geldig")
        var a = PadLayer(key: combo); a.own = [.left: "mic", .top: "off"]
        var b = PadLayer(key: PadKey(mods: 0, code: kVK_Space, name: "Space")); b.own = [:]
        precondition(PadLayer.list(PadLayer.raw([a, b])) == [a, b], "heen en terug")
        precondition(PadLayer.list("").map(\.key) == [.start] && PadLayer.list("x\n-5 -1 ,,, \n16 -1 bogus,volume,, ").first?.own == [.right: "volume"], "onzin eruit")
        for z in PadLayer.zones { a.own[z] = "brightness" }
        precondition(PadLayer.raw(Array(repeating: a, count: PadLayer.most)).count <= Prefs.longest("padKeys"), "past in een gedeeld instellingenbestand")
    }
}
