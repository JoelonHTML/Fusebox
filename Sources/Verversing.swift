import AppKit

// MARK: - Hoogste verversing: externe monitor (opnieuw) aangesloten → meteen de hoogste verversing bij de resolutie die hij heeft.
// macOS valt na een tijdje los vaak terug op 60 Hz. Instelling "refreshMax" (Docked › Displays), standaard uit. Werkt bij het
// aanzetten, bij het starten van Fusebox en bij elk scherm dat erbij komt. Daartussen blijft een eigen keuze staan.
// Resolutie en schaal veranderen nooit; het ingebouwde scherm (ProMotion) en gespiegelde schermen blijven met rust.

@MainActor
enum RefreshMax {
    struct Mode: Equatable { var w = 0, h = 0, pw = 0, ph = 0; var hz = 0.0; var usable = true }

    /// Index van de modus met dezelfde resolutie en schaal en de hoogste verversing; nil = staat al goed. Bij gelijke stand de eerste.
    nonisolated static func pick(_ modes: [Mode], now: Mode) -> Int? {
        var best: Int?
        for (i, m) in modes.enumerated()
        where m.usable && m.w == now.w && m.h == now.h && m.pw == now.pw && m.ph == now.ph && m.hz > (best.map { modes[$0].hz } ?? now.hz) + 0.5 { best = i }
        return best
    }

    private static var on = false, listening = false
    private static var waiting: Set<CGDirectDisplayID> = []
    private static var lastSet: [String: Date] = [:]   // scherm → wanneer wij het omzetten

    static func start() {
        NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { RefreshMax.apply() }
        }
        apply()
    }

    /// Volgt de instelling; net aangezet (of net gestart) = ook de schermen die er al zijn.
    private static func apply() {
        let want = UserDefaults.standard.bool(forKey: "refreshMax")
        guard want != on else { return }
        on = want
        guard on else { waiting = []; return }
        if !listening {
            listening = true
            CGDisplayRegisterReconfigurationCallback({ id, flags, _ in
                guard flags.contains(.addFlag), !flags.contains(.beginConfigurationFlag) else { return }
                DispatchQueue.main.async { MainActor.assumeIsolated { RefreshMax.added([id]) } }
            }, nil)
        }
        var ids = [CGDirectDisplayID](repeating: 0, count: 16), n: UInt32 = 0
        if CGGetOnlineDisplayList(16, &ids, &n) == .success { added(Array(ids.prefix(Int(n)))) }
    }

    /// Een scherm meldt zich in stappen aan (en de modi soms later): even wachten, daarna nog twee keer kijken.
    private static func added(_ ids: [CGDirectDisplayID]) {
        guard on else { return }
        waiting.formUnion(ids)
        for wait in [1.5, 4, 8] {
            DispatchQueue.main.asyncAfter(deadline: .now() + wait) {
                MainActor.assumeIsolated {
                    guard on else { return }
                    for id in ids where waiting.contains(id) { if raise(id) { waiting.remove(id) } }
                    if wait == 8 { waiting.subtract(ids) }
                }
            }
        }
    }

    /// true = klaar met dit scherm (omgezet, of met rust laten). false = later nog eens kijken.
    private static func raise(_ id: CGDirectDisplayID) -> Bool {
        guard CGDisplayIsOnline(id) != 0, CGDisplayIsBuiltin(id) == 0, CGDisplayIsInMirrorSet(id) == 0 else { return true }
        guard let now = CGDisplayCopyDisplayMode(id),
              let all = CGDisplayCopyAllDisplayModes(id, [kCGDisplayShowDuplicateLowResolutionModes: true] as CFDictionary) as? [CGDisplayMode],
              let i = pick(all.map(mode), now: mode(now)) else { return false }
        // Valt het beeld weg door de hoge verversing (kabel te zwak), dan meldt het scherm zich opnieuw aan: niet blijven proberen
        let key = "\(CGDisplayVendorNumber(id))-\(CGDisplayModelNumber(id))-\(CGDisplaySerialNumber(id))"
        if let t = lastSet[key], Date().timeIntervalSince(t) < 30 { return true }
        lastSet[key] = Date()
        var config: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&config) == .success else { return false }
        guard CGConfigureDisplayWithDisplayMode(config, id, all[i], nil) == .success else { CGCancelDisplayConfiguration(config); return true }
        CGCompleteDisplayConfiguration(config, .permanently)   // macOS onthoudt het dan ook zelf
        return true
    }

    private static func mode(_ m: CGDisplayMode) -> Mode {
        Mode(w: m.width, h: m.height, pw: m.pixelWidth, ph: m.pixelHeight, hz: m.refreshRate, usable: m.isUsableForDesktopGUI())
    }

    nonisolated static func selfTest() {
        let now = Mode(w: 2560, h: 1440, pw: 5120, ph: 2880, hz: 60)
        var m144 = now; m144.hz = 144
        var m120 = now; m120.hz = 120
        var off = now; off.hz = 240; off.usable = false
        let low = Mode(w: 2560, h: 1440, pw: 2560, ph: 1440, hz: 165), small = Mode(w: 1920, h: 1080, pw: 3840, ph: 2160, hz: 240)
        precondition(pick([low, small, off, m120, m144, m144, now], now: now) == 4, "hoogste bij dezelfde resolutie en schaal")
        precondition(pick([m144, m120, now], now: m144) == nil && pick([], now: now) == nil, "al goed")
        var film = now; film.hz = 59.94
        precondition(pick([now, film], now: film) == nil, "59,94 en 60 zijn hetzelfde")
    }
}
