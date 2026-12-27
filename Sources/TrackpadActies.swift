import AppKit
import CoreAudio
import SwiftUI

// MARK: - Trackpad: uitvoeren wat PadReader ziet. Beeld op het scherm: TrackpadBeeld.swift.
// Volume via CoreAudio, muziek en video via MediaRemote, Mission Control via het Dock: allemaal zonder toestemming.
// Alleen het volumebeeld van Apple zelf (keuze in Instellingen) vraagt Toegankelijkheid: macOS toont dat uitsluitend bij een echte toets.

/// Alleen de nieuwste waarde uitvoeren, buiten de hoofdthread. Bluetooth-geluid zetten duurt 15–20 ms en het trackpad geeft
/// elke 8 ms een nieuwe stand: alles achter elkaar uitvoeren liep zo ver achter dat er pas na het loslaten iets veranderde.
final class LatestOnly<T: Sendable>: @unchecked Sendable {
    private let queue: DispatchQueue, work: @Sendable (T) -> Void
    private let lock = NSLock()
    private var next: T?, busy = false
    init(_ name: String, _ work: @escaping @Sendable (T) -> Void) { queue = DispatchQueue(label: name, qos: .userInteractive); self.work = work }

    func put(_ v: T) {
        let start = lock.withLock { next = v; defer { busy = true }; return !busy }
        guard start else { return }
        queue.async { while let v = self.take() { self.work(v) } }
    }
    private func take() -> T? {
        lock.withLock {
            defer { next = nil }
            if next == nil { busy = false }
            return next
        }
    }
}

/// Volume van het gekozen apparaat, zoals de volumetoetsen het zien. nil = dit apparaat laat zich niet regelen (HDMI).
struct Volume: Sendable {
    static let sound = Volume(input: false), mic = Volume(input: true)
    let input: Bool
    private static let level: AudioObjectPropertySelector = 0x766D_7663   // 'vmvc': hoofdvolume, ook als links en rechts apart zijn

    private func address(_ s: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: s, mScope: input ? kAudioDevicePropertyScopeInput : kAudioDevicePropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
    }
    private var device: AudioDeviceID? {
        var a = AudioObjectPropertyAddress(mSelector: input ? kAudioHardwarePropertyDefaultInputDevice : kAudioHardwarePropertyDefaultOutputDevice,
                                           mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var id = AudioDeviceID(0), size = UInt32(MemoryLayout<AudioDeviceID>.size)
        return AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &size, &id) == noErr && id != 0 ? id : nil
    }

    var now: Double? {
        guard let device else { return nil }
        var a = address(Self.level), v = Float32(0), size = UInt32(MemoryLayout<Float32>.size), can = DarwinBoolean(false)
        guard AudioObjectHasProperty(device, &a), AudioObjectIsPropertySettable(device, &a, &can) == noErr, can.boolValue,
              AudioObjectGetPropertyData(device, &a, 0, nil, &size, &v) == noErr, v.isFinite else { return nil }
        return Double(v) * 100
    }

    func set(_ percent: Double) {
        guard let device else { return }
        var a = address(Self.level), v = Float32(min(max(percent, 0), 100)) / 100
        AudioObjectSetPropertyData(device, &a, 0, nil, UInt32(MemoryLayout<Float32>.size), &v)
        if muted == (percent > 0) { mute(percent <= 0) }   // harder zetten haalt "stil" weg, net als de toetsen
    }

    var muted: Bool? {
        guard let device else { return nil }
        var a = address(kAudioDevicePropertyMute), v = UInt32(0), size = UInt32(4)
        guard AudioObjectHasProperty(device, &a), AudioObjectGetPropertyData(device, &a, 0, nil, &size, &v) == noErr else { return nil }
        return v != 0
    }

    func mute(_ on: Bool) {
        guard let device else { return }
        var a = address(kAudioDevicePropertyMute), v: UInt32 = on ? 1 : 0
        AudioObjectSetPropertyData(device, &a, 0, nil, 4, &v)
    }

    private struct Job: Sendable { let volume: Volume, percent: Double, keys: Bool, final: Bool }
    private static let writer = LatestOnly<Job>("fusebox.volume") { j in
        guard j.keys else { j.volume.set(j.percent); return }
        // Eén kwartstapje ernaast zetten en de toets de rest laten doen: dan toont macOS zijn eigen beeld met de juiste stand
        if !j.final {
            let step = 100.0 / 64
            j.volume.set(j.percent <= 0 ? step : j.percent - step)
            AppleKeys.tap(j.percent <= 0 ? .volumeDown : .volumeUp)
            usleep(60_000)
        } else { usleep(120_000); j.volume.set(j.percent) }   // tot slot precies wat je koos
    }
    func slide(_ percent: Double, keys: Bool, final: Bool) { Self.writer.put(Job(volume: self, percent: percent, keys: keys, final: final)) }
}

/// Volume- en helderheidstoetsen nadoen, in kwartstapjes (⇧⌥). Vraagt Toegankelijkheid; zonder die toestemming gebeurt er niets.
enum AppleKeys {
    enum Key: Int { case volumeUp = 0, volumeDown = 1, brighter = 2, darker = 3 }
    static var allowed: Bool { AXIsProcessTrusted() || CGPreflightPostEventAccess() }
    /// Zet Fusebox in de lijst bij Toegankelijkheid. macOS vraagt het zelf maar één keer; daarna helpt alleen de lijst zelf openen.
    static func ask(open: Bool) {
        _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
        if open, let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") { NSWorkspace.shared.open(u) }
    }
    static func tap(_ k: Key) {
        for (state, flags) in [(0xA, UInt(0xA00)), (0xB, 0xB00)] {
            NSEvent.otherEvent(with: .systemDefined, location: .zero, modifierFlags: .init(rawValue: flags | NSEvent.ModifierFlags([.shift, .option]).rawValue),
                               timestamp: 0, windowNumber: 0, context: nil, subtype: 8, data1: k.rawValue << 16 | state << 8, data2: -1)?
                .cgEvent?.post(tap: .cghidEventTap)
        }
    }
}

/// Toetsenbordverlichting (privé CoreBrightness); nil = geen verlicht toetsenbord.
@MainActor enum KeyLight {
    private static let client: NSObject? = {
        dlopen("/System/Library/PrivateFrameworks/CoreBrightness.framework/CoreBrightness", RTLD_LAZY)
        let c = (NSClassFromString("KeyboardBrightnessClient") as? NSObject.Type)?.init()
        return c?.responds(to: read) == true && c?.responds(to: write) == true && c?.responds(to: list) == true ? c : nil
    }()
    private static let list = NSSelectorFromString("copyKeyboardBacklightIDs"), read = NSSelectorFromString("brightnessForKeyboard:")
    private static let write = NSSelectorFromString("setBrightness:forKeyboard:")
    private static var id: UInt64? { (client?.perform(list)?.takeRetainedValue() as? [NSNumber])?.first?.uint64Value }

    static var now: Double? {
        guard let client, let id else { return nil }
        let v = unsafeBitCast(client.method(for: read), to: (@convention(c) (AnyObject, Selector, UInt64) -> Float).self)(client, read, id)
        return v.isFinite ? Double(min(max(v, 0), 1)) * 100 : nil
    }
    static func set(_ percent: Double) {
        guard let client, let id else { return }
        _ = unsafeBitCast(client.method(for: write), to: (@convention(c) (AnyObject, Selector, Float, UInt64) -> Bool).self)(client, write, Float(percent / 100), id)
    }
}

/// Wat schuiven langs een rand doet. Opgeslagen als vaste id.
enum PadSlide: String, CaseIterable {
    case off, volume, mic, brightness, screens, keyboard, scrub
    var title: String {
        switch self {
        case .off: L("Nothing"); case .volume: L("Volume"); case .mic: L("Microphone level"); case .brightness: L("Brightness")
        case .screens: L("Brightness of all screens"); case .keyboard: L("Keyboard light"); case .scrub: L("Scrub video or music")
        }
    }
    /// macOS heeft hier een eigen beeld voor (helderheid: alleen van het ingebouwde scherm).
    var hasApple: Bool { self == .volume || self == .brightness }
    /// Wat je op het scherm ziet: "apple", "own", "both" of "off".
    var showKey: String { "padShow." + rawValue }
    var show: String { UserDefaults.standard.string(forKey: showKey) ?? "own" }
    var icon: String {
        switch self {
        case .off: "circle.slash"; case .volume: "speaker.wave.2.fill"; case .mic: "mic.fill"; case .brightness: "sun.max.fill"
        case .screens: "display.2"; case .keyboard: "light.max"; case .scrub: "timeline.selection"
        }
    }
    func icon(at v: Int) -> String {
        switch self { case .volume where v == 0: "speaker.slash.fill"; case .mic where v == 0: "mic.slash.fill"; default: icon }
    }
    /// Waarom het nu niet kan.
    var missing: String {
        switch self {
        case .volume: L("This sound device has no volume control")
        case .mic: L("This microphone has no level control")
        case .keyboard: L("No keyboard light found")
        default: L("Turn on Brightness in the menu bar for this screen")
        }
    }
}

extension PadZone {
    var key: String { "pad" + rawValue.capitalized }
    var modeKey: String { "padMode." + rawValue }     // "relative" | "absolute"
    var speedKey: String { "padSpeed." + rawValue }
    var flipKey: String { "padFlip." + rawValue }
    var freeKey: String { "padFree." + rawValue }     // ook zonder toets
}

/// Eén schuifbeweging, los van macOS (en dus te testen).
struct PadTravel {
    var absolute = false, flip = false, speed = 1.0
    var low = 0.0, high = 100.0, step = 1.0
    /// Hoeveel de hele rand is bij relatief schuiven op snelheid 1.
    var span = 115.0   // iets meer dan alles: de laatste millimeters van de rand haal je niet
    private(set) var value: Double

    init(_ value: Double) { self.value = value }
    /// De buitenste 6% telt als helemaal laag of hoog.
    mutating func jump(_ at: Double) { guard absolute else { return }; value = low + share(at) * (high - low) }
    /// `boost`: zoveel keer zo grote stappen, bij indrukken tijdens het schuiven.
    mutating func move(_ d: Double, at: Double, boost: Double = 1) {
        coarse = boost > 1
        if absolute { jump(at) } else { value = min(high, max(low, value + d * (flip ? -1 : 1) * speed * boost * span)) }
    }
    private var coarse = false
    private func share(_ at: Double) -> Double { let s = min(1, max(0, (at - 0.06) / 0.88)); return flip ? 1 - s : s }
    /// Afgerond op de gekozen stap; helemaal onder- en bovenaan altijd bereikbaar.
    /// Absoluut is de plek de stand; ingedrukt gaat het daar in tienen.
    var shown: Double {
        let s = absolute && coarse ? max(step, 10) : step
        return value <= low ? low : value >= high ? high : min(high, max(low, (value / s).rounded() * s))
    }
}

/// Wat een vorm kan doen. Opgeslagen als vaste id; een app als "app:<bundle-id>".
enum PadAction: Equatable {
    case off, mission, windows, desktop, lock, fusebox, play, mute, app(String)
    static let fixed: [PadAction] = [.off, .mission, .windows, .desktop, .lock, .fusebox, .play, .mute]

    init(_ id: String) {
        if id.hasPrefix("app:") { self = .app(String(id.dropFirst(4))) } else { self = Self.fixed.first { $0.id == id } ?? .off }
    }
    var id: String {
        switch self {
        case .off: "off"; case .mission: "mission"; case .windows: "windows"; case .desktop: "desktop"; case .lock: "lock"
        case .fusebox: "fusebox"; case .play: "play"; case .mute: "mute"; case .app(let b): "app:" + b
        }
    }
    private static func url(_ bundle: String) -> URL? { NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) }
    var title: String {
        switch self {
        case .off: L("Nothing")
        case .mission: L("Mission Control")
        case .windows: L("Windows of this app")
        case .desktop: L("Show the desktop")
        case .lock: L("Lock the screen")
        case .fusebox: L("Show or hide Fusebox")
        case .play: L("Play or pause")
        case .mute: L("Sound on or off")
        case .app(let b): Self.url(b).map { FileManager.default.displayName(atPath: $0.path) } ?? L("App not found")
        }
    }
    var icon: String {
        switch self {
        case .off: "circle.slash"; case .mission: "rectangle.3.group"; case .windows: "macwindow.on.rectangle"; case .desktop: "menubar.dock.rectangle"
        case .lock: "lock"; case .fusebox: "chart.bar"; case .play: "playpause"; case .mute: "speaker.slash"; case .app: "app"
        }
    }

    private static func symbol<T>(_ path: String, _ name: String, _ type: T.Type) -> T? {
        dlopen(path, RTLD_LAZY).flatMap { dlsym($0, name) }.map { unsafeBitCast($0, to: type) }
    }
    private static let dock = symbol("/System/Library/Frameworks/ApplicationServices.framework/ApplicationServices", "CoreDockSendNotification",
                                     (@convention(c) (CFString, Int32) -> Int32).self)
    private static let media = symbol("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", "MRMediaRemoteSendCommand",
                                      (@convention(c) (Int32, CFDictionary?) -> Bool).self)
    private static let lockNow = symbol("/System/Library/PrivateFrameworks/login.framework/Versions/Current/login", "SACLockScreenImmediate",
                                        (@convention(c) () -> Int32).self)

    enum Media: Int32 { case toggle = 2, next = 4, previous = 5 }
    static func send(_ m: Media) { _ = media?(m.rawValue, nil) }

    @MainActor func run() {
        switch self {
        case .off: break
        case .mission: _ = Self.dock?("com.apple.expose.awake" as CFString, 0)
        case .windows: _ = Self.dock?("com.apple.expose.front.awake" as CFString, 0)
        case .desktop: _ = Self.dock?("com.apple.showdesktop.awake" as CFString, 0)
        case .lock: _ = Self.lockNow?()
        case .fusebox: Hotkey.toggle()
        case .play: Self.send(.toggle)
        case .mute: Volume.sound.mute(!(Volume.sound.muted ?? false))
        case .app(let b): if let u = Self.url(b) { NSWorkspace.shared.openApplication(at: u, configuration: .init()) }
        }
    }
}

extension PadShape {
    var key: String { "padShape." + rawValue }
    var action: PadAction { PadAction(UserDefaults.standard.string(forKey: key) ?? "off") }
    var title: String {
        switch self {
        case .circle: L("Circle"); case .tick: L("Tick"); case .roof: L("Roof"); case .zed: "Z"
        case .ess: "S"; case .ell: "L"; case .em: "M"; case .wave: "W"; case .before: "<"; case .after: ">"
        case .toRight: L("Line to the right"); case .toLeft: L("Line to the left"); case .up: L("Line up"); case .down: L("Line down")
        case .own1: L("My drawing \(1)"); case .own2: L("My drawing \(2)"); case .own3: L("My drawing \(3)")
        }
    }
    var examples: [[CGPoint]] { Self.unpack(UserDefaults.standard.string(forKey: ownKey) ?? "") }
}

// MARK: - Video en muziek verschuiven

/// De plek in de speler lezen mag alleen een programma van Apple zelf (sinds macOS 15.4), dus dat doet `osascript`, één keer per beweging.
/// De plek zetten kan Fusebox zelf. Werkt met alles wat in het mediabeeld van macOS staat, ook YouTube in een browser.
@MainActor final class PadScrub {
    private(set) var travel: PadTravel?
    private(set) var length = 0.0, from = 0.0
    private var waiting: [(Double, Double)] = [], released = false, loading = true, left = Date.distantPast
    var continues: Bool { loading || travel != nil && Date().timeIntervalSince(left) < 2 }
    func again() { released = false; if let v = travel?.value { from = v } }
    private var sent = Date.distantPast, timer: Timer?
    private let changed: (PadScrub, Bool) -> Void   // (_, gevonden)

    private static let seek = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_LAZY)
        .flatMap { dlsym($0, "MRMediaRemoteSetElapsedTime") }.map { unsafeBitCast($0, to: (@convention(c) (Double) -> Void).self) }
    private nonisolated static let script = """
    ObjC.import('Foundation');
    $.NSBundle.bundleWithPath('/System/Library/PrivateFrameworks/MediaRemote.framework/').load;
    const R = $.NSClassFromString('MRNowPlayingRequest'), i = R.localNowPlayingItem.nowPlayingInfo;
    const g = k => ObjC.unwrap(i.valueForKey('kMRMediaRemoteNowPlayingInfo' + k)), t = g('Timestamp');
    const c = R.localSupportedCommands, n = c.isNil() ? 0 : c.count;
    let ok = n == 0;
    for (let k = 0; k < n; k++) if (c.objectAtIndex(k).command == 24 && c.objectAtIndex(k).isEnabled) ok = true;
    JSON.stringify([g('Duration') || 0, g('ElapsedTime') || 0, t ? t.getTime() / 1000 : 0, g('PlaybackRate') || 0, ok ? 1 : 0]);
    """

    init(span: Double, absolute: Bool, flip: Bool, changed: @escaping (PadScrub, Bool) -> Void) {
        self.changed = changed
        Task {   // houdt zichzelf vast tot het antwoord er is (hooguit 2 s), ook als de vinger al weg is
            let found = await Self.read()
            loading = false
            guard let (at, length) = found else { self.changed(self, false); return }
            self.length = length; from = at
            var t = PadTravel(at)
            t.absolute = absolute; t.flip = flip; t.high = length; t.span = span > 0 ? min(span, length) : length
            travel = t
            let moves = waiting
            waiting = []
            guard !moves.isEmpty else { return }
            moves.forEach { self.move($0.0, at: $0.1) }
            if released { finish() }
        }
    }

    func move(_ d: Double, at: Double, boost: Double = 1) {
        guard travel != nil else { waiting.append((d * boost, at)); return }
        travel?.move(d, at: at, boost: boost)
        changed(self, true)
        // Spelers springen niet vaker dan een paar keer per seconde; de laatste stand komt altijd aan
        let wait = 0.15 - Date().timeIntervalSince(sent)
        if wait <= 0 { send() } else if timer == nil {
            timer = Timer.scheduledTimer(withTimeInterval: wait, repeats: false) { [weak self] _ in MainActor.assumeIsolated { self?.send() } }
        }
    }
    func finish() { released = true; left = Date(); if timer != nil { send() } }
    private func send() {
        timer?.invalidate(); timer = nil
        guard let v = travel?.value else { return }
        sent = Date()
        Self.seek?(min(v, max(0, length - 1)))   // niet voorbij het eind: dan begint de volgende video
    }

    /// (plek nu, lengte) in seconden; nil = er speelt niets of de speler laat zich niet verschuiven (livestream).
    private nonisolated static func read() async -> (Double, Double)? {
        await withCheckedContinuation { (done: CheckedContinuation<(Double, Double)?, Never>) in
            DispatchQueue.global(qos: .userInitiated).async {
                let p = Process(), out = Pipe()
                p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
                p.arguments = ["-l", "JavaScript", "-e", script]
                p.standardOutput = out; p.standardError = FileHandle.nullDevice
                guard (try? p.run()) != nil else { done.resume(returning: nil); return }
                DispatchQueue.global().asyncAfter(deadline: .now() + 2) { if p.isRunning { p.terminate() } }
                let data = out.fileHandleForReading.readDataToEndOfFile()
                p.waitUntilExit()
                done.resume(returning: parse(data, now: Date().timeIntervalSince1970))
            }
        }
    }
    nonisolated static func parse(_ data: Data, now: Double) -> (Double, Double)? {
        guard let v = try? JSONSerialization.jsonObject(with: data) as? [Double], v.count == 5, v.allSatisfy(\.isFinite), v[0] > 1, v[4] == 1 else { return nil }
        let since = v[2] > 0 ? max(0, now - v[2]) * v[3] : 0   // macOS onthoudt alleen de stand van de laatste melding
        return (min(v[0], max(0, v[1] + since)), v[0])
    }
}

// MARK: - Besturing

@MainActor
final class PadControl {
    static let shared = PadControl()
    static let buttons = [(PadAction.Media.previous, "backward.fill"), (.toggle, "playpause.fill"), (.next, "forward.fill")]

    private var on = false, zone: PadZone?, frozen: CGPoint?, watch: Timer?
    private var shield: NSPanel?
    private var layers: [PadLayer] = [], layer = 0
    private var kind = PadSlide.off, travel: PadTravel?, scrub: PadScrub?
    private var lastScrub: (zone: PadZone, scrub: PadScrub)?
    private var shownLevel = 0, changed = false, keys = false, sliding = false, display = CGMainDisplayID(), tapped = Date.distantPast
    private var ports: [IONotificationPortRef] = []
    private var restarts = 0
    private var d: UserDefaults { .standard }

    private func kind(_ z: PadZone, _ l: PadLayer?) -> PadSlide { PadSlide(rawValue: l?.own[z] ?? d.string(forKey: z.key) ?? "") ?? .off }
    private func parts(_ l: PadLayer) -> PadGesture.Parts {
        .init(left: kind(.left, l) != .off, right: kind(.right, l) != .off, top: kind(.top, l) != .off, bottom: kind(.bottom, l) != .off,
              taps: d.bool(forKey: "padButtons"), shapes: PadHud.shared.teaching != nil || PadShape.allCases.contains { $0.action != .off },
              width: Self.width(d.double(forKey: "padWidth")))
    }
    /// Randen die ook zonder toets werken. Tikken en tekenen niet: dat is dan gewoon klikken en de muis bewegen.
    private var free: PadGesture.Parts? {
        func on(_ z: PadZone) -> Bool { d.bool(forKey: z.freeKey) && kind(z, nil) != .off }
        let p = PadGesture.Parts(left: on(.left), right: on(.right), top: on(.top), bottom: on(.bottom), taps: false, shapes: false,
                                 width: Self.width(d.double(forKey: "padFreeWidth")))
        return p.left || p.right || p.top || p.bottom ? p : nil
    }
    private static func width(_ percent: Double) -> Double { min(25, max(2, percent)) / 100 }
    private var reading: [PadReader.Layer] { layers.map { ($0.key, parts($0)) } }

    func start() {
        PadReader.shared.onEvent = { out, id, layer in PadControl.shared.handle(out, pad: id, layer: layer) }
        NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { PadControl.shared.apply() }
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { PadControl.shared.restart(after: 2) }
        }
        apply()
    }

    func apply() {
        let want = d.bool(forKey: "trackpad")
        layers = PadLayer.list(d.string(forKey: "padKeys") ?? "")
        PadHotkeys.apply(want ? layers.map(\.key) : [])
        if want, on { PadReader.shared.update(reading, free: free); return }
        guard want != on else { return }
        on = want
        if on { PadReader.shared.start(reading, free: free); listen() } else { PadReader.shared.stop(); PadHud.shared.close() }
    }

    /// Na slaap of een trackpad erbij of eraf: opnieuw beginnen. Meer meldingen kort na elkaar worden er één.
    private func restart(after wait: Double) {
        guard on else { return }
        restarts += 1
        let mine = restarts
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) {
            MainActor.assumeIsolated { if self.on, self.restarts == mine { PadReader.shared.start(self.reading, free: self.free) } }
        }
    }

    /// macOS meldt zelf dat er een trackpad bij komt of weg gaat: geen timer nodig.
    private func listen() {
        guard ports.isEmpty, let port = IONotificationPortCreate(kIOMainPortDefault) else { return }
        ports = [port]
        CFRunLoopAddSource(CFRunLoopGetMain(), IONotificationPortGetRunLoopSource(port).takeUnretainedValue(), .commonModes)
        let changed: IOServiceMatchingCallback = { _, it in
            while case let s = IOIteratorNext(it), s != 0 { IOObjectRelease(s) }
            MainActor.assumeIsolated { PadControl.shared.restart(after: 1) }
        }
        for kind in [kIOFirstMatchNotification, kIOTerminatedNotification] {
            var it: io_iterator_t = 0
            guard IOServiceAddMatchingNotification(port, kind, IOServiceMatching("AppleMultitouchDevice"), changed, nil, &it) == KERN_SUCCESS else { continue }
            while case let s = IOIteratorNext(it), s != 0 { IOObjectRelease(s) }   // leeglezen zet de melding aan
        }
    }

    // MARK: Gebeurtenissen

    private func handle(_ out: PadGesture.Out, pad: UInt64, layer: Int) {
        switch out {
        case .begin(let z, let at): self.layer = layer; begin(z, at)
        case .slide(let by, let at): slide(by, at, pad: pad)
        case .trace(let p): raiseShield(); PadHud.shared.trace(p)
        case .press(let i):
            guard Self.buttons.indices.contains(i) else { return }
            lastScrub = nil   // misschien een ander nummer: plek opnieuw lezen
            PadAction.send(Self.buttons[i].0); tick(pad)
        case .shape(let points): shape(points, pad: pad)
        case .end: end()
        }
    }

    private func shape(_ points: [CGPoint], pad: UInt64) {
        let hud = PadHud.shared
        guard PadShape.bigEnough(points) else { return }   // een veegje, geen vorm
        if hud.teaching != nil { hud.learn(points); tick(pad); return }
        guard let s = PadShape.match(points, own: PadShape.allCases.flatMap { s in s.examples.map { (s, $0) } }) else {
            hud.last = L("Not recognised")
            hud.note("questionmark", L("Shape not recognised"))
            return
        }
        hud.last = s.title
        let action = s.action
        guard action != .off else { return }
        if d.bool(forKey: "padHudAction") { hud.note(action.icon, action.title) }
        tick(pad)
        // Tijdens het uitproberen verdwijnt anders het venster waar je in kijkt
        if action == .fusebox, hud.practising { return }
        lastScrub = nil
        action.run()
    }

    private func begin(_ z: PadZone, _ at: Double) {
        guard on else { return }
        zone = z
        PadHud.shared.touched = z
        // De muisaanwijzer blijft staan zolang je het paneel gebruikt
        frozen = CGEvent(source: nil)?.location
        CGAssociateMouseAndMouseCursorPosition(0)
        watch?.invalidate()
        watch = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in PadReader.shared.dropIfSilent() }
        let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main
        display = (screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? CGMainDisplayID()
        PadHud.shared.screen = screen
        sliding = false; changed = false; travel = nil; scrub = nil; kind = .off
        // Ook indrukken en slepen hoort bij het paneel; met ⌘ blijft een gewone ⌘-klik werken tot je echt tekent
        if z != .middle || !(layers.indices.contains(layer) && layers[layer].key.usesCommand) { raiseShield() }
        switch z {
        case .middle: PadHud.shared.draw()
        case .top where d.bool(forKey: "padButtons") && layer != PadReader.freeLayer: if d.bool(forKey: "padHudMusic") { PadHud.shared.buttons(PadGesture.button(at)) }
        default: startSlide(z, at)
        }
    }

    private func startSlide(_ z: PadZone, _ at: Double) {
        sliding = true
        kind = kind(z, layers.indices.contains(layer) ? layers[layer] : nil)
        let absolute = d.string(forKey: z.modeKey) == "absolute", flip = d.bool(forKey: z.flipKey)
        guard kind != .off else { return }
        if kind == .scrub {
            // Meteen nog een veeg: verder vanaf waar de vorige bleef. Opnieuw vragen geeft de oude plek, want spelers melden traag.
            if let l = lastScrub, l.zone == z, l.scrub.continues { l.scrub.again(); scrub = l.scrub; return }
            let s = PadScrub(span: Double(d.integer(forKey: "padSpan")) * 60, absolute: absolute, flip: flip) { [weak self] s, found in
                guard let self, lastScrub?.scrub === s, zone == nil || scrub === s else { return }
                guard found, let t = s.travel else { PadHud.shared.note("play.slash", L("Nothing playing that can be scrubbed")); if zone == nil { PadHud.shared.closeSoon() }; return }
                if PadSlide.scrub.show != "off" { PadHud.shared.scrub(t.value, s.length, t.value - s.from) }
                if zone == nil { PadHud.shared.closeSoon() }
            }
            scrub = s; lastScrub = (z, s)
            return
        }
        let bright = kind == .brightness || kind == .screens
        let now: Double? = switch kind {
        case .volume: Volume.sound.now.map { Volume.sound.muted == true ? 0 : $0 }
        case .mic: Volume.mic.now
        case .brightness: BrightnessMenu.shared.padLevel(display)
        case .screens: BrightnessMenu.shared.padAll
        case .keyboard: KeyLight.now
        case .off, .scrub: nil
        }
        guard let now else { PadHud.shared.note("exclamationmark.triangle", kind.missing); return }
        var t = PadTravel(now)
        t.absolute = absolute; t.flip = flip
        t.speed = d.double(forKey: z.speedKey) > 0 ? d.double(forKey: z.speedKey) : 1
        t.step = Double(max(1, d.integer(forKey: "padStep")))
        t.low = bright ? Double(BrightnessMenu.shared.lowest) : 0
        // Apple's eigen beeld bestaat alleen voor volume en het ingebouwde scherm
        let wants = d.bool(forKey: "padHud") && ["apple", "both"].contains(kind.show) && (kind == .volume || kind == .brightness && CGDisplayIsBuiltin(display) != 0)
        keys = wants && AppleKeys.allowed
        if wants, !keys, !d.bool(forKey: "padAsked") { d.set(true, forKey: "padAsked"); AppleKeys.ask(open: false) }
        shownLevel = Int(now.rounded())
        travel = t
        PadHud.shared.level(kind, shownLevel, apple: keys)
        if absolute { slide(0, at, pad: 0) }
    }

    private func slide(_ by: Double, _ at: Double, pad: UInt64) {
        guard let zone else { return }
        if !sliding { startSlide(zone, at) }
        let boost = PadReader.buttonDown ? Double(max(1, d.integer(forKey: "padPress"))) : 1
        if let scrub { scrub.move(by, at: at, boost: boost); return }
        guard var t = travel else { return }
        t.move(by, at: at, boost: boost)
        travel = t
        let v = Int(t.shown.rounded())
        guard v != shownLevel else { return }
        if v / 5 != shownLevel / 5 || v == 100 || v == Int(t.low) { tick(pad) }
        shownLevel = v; changed = true
        write(final: false)
        PadHud.shared.level(kind, v, apple: keys)
    }

    private func write(final: Bool) {
        let v = Double(shownLevel)
        switch kind {
        case .volume: Volume.sound.slide(v, keys: keys, final: final)
        case .mic: Volume.mic.slide(v, keys: false, final: final)
        case .brightness:
            // Kwartstapje ernaast en de toets de rest laten doen, hooguit een paar keer per seconde (zie Volume.writer)
            if keys, !final, Date().timeIntervalSince(tapped) > 0.08 {
                tapped = Date()
                BrightnessMenu.setBuiltin(display, max(shownLevel - 2, BrightnessMenu.shared.lowest))
                AppleKeys.tap(.brighter)
            } else if keys, final {   // de laatste toets eerst laten landen, dan precies wat je koos
                let (screen, level) = (display, shownLevel)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                    MainActor.assumeIsolated { if self.zone == nil { BrightnessMenu.shared.padSet(screen, level, final: true) } }
                }
            } else if !keys { BrightnessMenu.shared.padSet(display, shownLevel, final: final) }
        case .screens: BrightnessMenu.shared.padSetAll(shownLevel, final: final)
        case .keyboard: KeyLight.set(v)
        case .off, .scrub: break
        }
    }

    private func end() {
        guard zone != nil else { return }
        if travel != nil, changed { write(final: true) }   // alleen aangeraakt: niets terugschrijven
        scrub?.finish()
        zone = nil
        watch?.invalidate(); watch = nil
        if let p = frozen, let now = CGEvent(source: nil)?.location, hypot(p.x - now.x, p.y - now.y) > 0.5 { CGWarpMouseCursorPosition(p) }
        CGAssociateMouseAndMouseCursorPosition(1)
        frozen = nil
        PadHud.shared.touched = nil
        PadHud.shared.closeSoon()
        // "Tik om te klikken" klikt pas ná het loslaten
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { MainActor.assumeIsolated { if self.zone == nil { self.shield?.orderOut(nil) } } }
    }

    private func tick(_ pad: UInt64) { if d.bool(forKey: "padHaptic") { PadReader.shared.tick(pad) } }

    /// Bijna onzichtbaar vensterje onder de aanwijzer: vangt de klik op die een tik op een knop of rand anders in je app geeft.
    private func raiseShield() {
        let w = shield ?? {
            let w = PadHud.panel(NSSize(width: 60, height: 60))
            w.backgroundColor = NSColor(white: 0.5, alpha: 0.01)
            w.ignoresMouseEvents = false
            shield = w
            return w
        }()
        let m = NSEvent.mouseLocation
        w.setFrameOrigin(NSPoint(x: m.x - 30, y: m.y - 30))
        w.orderFrontRegardless()
    }
}

extension PadSlide {
    static func selfTest() {
        var t = PadTravel(50)
        t.move(0.1, at: 0.9)
        precondition(abs(t.value - 61.5) < 0.001 && t.shown == 62, "relatief: de plek maakt niet uit")
        t.speed = 0.5; t.flip = true; t.move(0.1, at: 0)
        precondition(abs(t.value - 55.75) < 0.001, "halve snelheid, omgekeerd")
        t.speed = 1; t.flip = false; t.move(0.02, at: 0, boost: 3); precondition(abs(t.value - 62.65) < 0.001, "ingedrukt: drie keer zo groot")
        t.flip = false; t.speed = 2; t.move(1, at: 0); precondition(t.shown == 100, "niet boven 100"); t.move(-1, at: 0); precondition(t.shown == 0, "niet onder 0")
        t = PadTravel(37); t.absolute = true; t.low = 5
        t.jump(0.5); precondition(abs(t.value - 52.5) < 0.001, "absoluut: halverwege is de helft")
        t.move(0, at: 0.52, boost: 3); precondition(t.shown == 50 || t.shown == 60, "absoluut ingedrukt: in tienen"); t.move(0, at: 0.5)
        t.jump(0.99); precondition(t.shown == 100, "bovenaan"); t.jump(0.01); precondition(t.shown == 5, "onderaan is de ondergrens")
        t.flip = true; t.jump(0.99); precondition(t.shown == 5, "omgekeerd")
        t = PadTravel(12); t.step = 10; precondition(t.shown == 10, "stap van 10"); t.move(-1, at: 0); precondition(t.shown == 0, "0 blijft bereikbaar")
        func info(_ s: String, now: Double = 1000) -> (Double, Double)? { PadScrub.parse(Data(s.utf8), now: now) }
        precondition(info("[600,100,990,1,1]")! == (110, 600) && info("[600,100,990,0,1]")! == (100, 600) && info("[600,595,900,1,1]")! == (600, 600), "plek in de video")
        precondition(info("[0,100,990,1,1]") == nil && info("[600,100,990,1,0]") == nil && info("") == nil, "livestream of niet te verschuiven")
        let box = NSMutableArray(), done = DispatchSemaphore(value: 0)
        nonisolated(unsafe) let seen = box
        let w = LatestOnly<Int>("test") { v in usleep(3000); seen.add(v); if v == 200 { done.signal() } }
        for i in 1...200 { w.put(i) }
        precondition(done.wait(timeout: .now() + 2) == .success && box.count < 100, "alleen de nieuwste stand, en de laatste altijd")
    }
}
