import AppKit
import IOKit

// MARK: - Trackpad als bedieningspaneel: toets of combinatie vasthouden en met één vinger schuiven, tikken of tekenen.
// Vier randen = schuiven (volume, helderheid, video…) en tikken (twee of drie knoppen per rand), midden = een vorm tekenen.
// Instelling "trackpad", standaard uit. Vraagt geen toestemming: vingers komen uit Apple's eigen MultitouchSupport (privé, kan na
// een macOS-update veranderen) en de toets wordt alleen bekeken zolang er een vinger ligt. Er draait geen timer, er wordt niets bewaard.
// Vormen: TrackpadVormen.swift. Toetsen: TrackpadToetsen.swift. Uitvoeren: TrackpadActies.swift. Instellingen: TrackpadInstellingen.swift.

enum PadZone: String, Equatable, CaseIterable { case left, right, top, bottom, middle }

/// Wat er met de vingers gebeurt, los van macOS (en dus te testen).
struct PadGesture {
    struct Finger: Equatable { var id: Int32, x: Double, y: Double }   // 0–1 vanaf linksonder
    /// `taps`: hoeveel knoppen een rand heeft (2 of 3); schuiven begint daar dan pas na een klein stukje.
    struct Parts: Equatable {
        var left = true, right = true, top = true, bottom = false, taps: [PadZone: Int] = [.top: 3], shapes = true
        var width = 0.1   // breedte van de zijranden, deel van het trackpad
        /// Eigen maat per rand, als deel van de breedte (zijkant) of hoogte (boven, onder); anders volgt hij `width`.
        var depth: [PadZone: Double] = [:]
        /// Van wie de hoeken zijn: normaal van de zijkanten.
        var topCorners = false, bottomCorners = false
        func slides(_ z: PadZone) -> Bool { switch z { case .left: left; case .right: right; case .top: top; case .bottom: bottom; case .middle: shapes } }
        func has(_ z: PadZone) -> Bool { slides(z) || taps[z] != nil }
        func size(_ z: PadZone, aspect: Double) -> Double { depth[z] ?? (z == .left || z == .right ? width : PadGesture.height(width, aspect: aspect)) }
    }
    /// `slide`: stukje langs de rand en de plek op de rand (0–1). `press`: knop 0, 1 of 2, van links of van boven; bij twee knoppen 0 en 2.
    enum Out: Equatable { case begin(PadZone, Double), slide(Double, at: Double), trace(CGPoint), press(PadZone, Int), shape([CGPoint]), end }
    /// `waiting`: zonder toets op een rand neergekomen; pas bij duidelijk schuiven langs die rand doet het paneel mee.
    private enum State { case idle, blocked, waiting(PadZone, Finger), active(PadZone, start: Finger, last: Finger, sliding: Bool) }

    var parts = Parts()
    /// Randen die ook zonder toets werken; nil = geen.
    var free: Parts?
    private(set) var isFree = false
    /// Tijd van het beeld dat nu binnenkomt. Zonder toets is alleen kort en stil een tik: je vinger mag op de rand rusten.
    var now = 0.0
    private var landed = 0.0, still = false
    static let quick = 0.3
    var aspect = 1.6   // breedte / hoogte van het trackpad
    private var state = State.idle
    private var path: [CGPoint] = []
    var isActive: Bool { if case .active = state { true } else { false } }
    /// Alleen bij een net gelande vinger doet de toets ertoe.
    var isIdle: Bool { if case .idle = state { true } else { false } }
    var isWaiting: Bool { if case .waiting = state { true } else { false } }

    /// Hoogte van de boven- en onderrand bij een breedte van de zijranden: iets dikker, want een vinger ligt daar dwars op.
    static func height(_ width: Double, aspect: Double) -> Double { min(0.35, width * aspect * 1.2) }

    /// De hoeken zijn van de zijkanten, tenzij anders gekozen; een uitgezet deel hoort weer bij het midden.
    func zone(_ f: Finger, _ parts: Parts) -> PadZone? {
        let top = parts.has(.top) && f.y > 1 - parts.size(.top, aspect: aspect), bottom = parts.has(.bottom) && f.y < parts.size(.bottom, aspect: aspect)
        if top, parts.topCorners { return .top }
        if bottom, parts.bottomCorners { return .bottom }
        if f.x < parts.size(.left, aspect: aspect), parts.has(.left) { return .left }
        if f.x > 1 - parts.size(.right, aspect: aspect), parts.has(.right) { return .right }
        if top { return .top }
        if bottom { return .bottom }
        return parts.shapes ? .middle : nil
    }
    /// Welke knop van `count` op plek `at` (0–1 langs de rand, aan de zijkant van onder naar boven).
    static func button(_ z: PadZone, _ at: Double, of count: Int) -> Int {
        let i = min(count - 1, max(0, Int((z == .left || z == .right ? 1 - at : at) * Double(count))))
        return count == 2 ? i * 2 : i
    }
    private static func along(_ z: PadZone, _ f: Finger) -> Double { z == .top || z == .bottom ? f.x : f.y }

    /// `key` = toets vast. Los, of een andere toets getypt: meteen stoppen. Twee vingers zijn altijd van macOS.
    mutating func step(_ fingers: [Finger], key: Bool) -> [Out] {
        guard let f = fingers.first else {
            defer { state = .idle; path = [] }
            if case let .waiting(z, start) = state, still, now - landed < Self.quick, let n = free?.taps[z] { return [.press(z, Self.button(z, Self.along(z, start), of: n)), .end] }
            guard case let .active(zone, start, _, sliding) = state else { return [] }
            if let n = parts.taps[zone], !sliding { return [.press(zone, Self.button(zone, Self.along(zone, start), of: n)), .end] }
            return zone == .middle && path.count > 3 ? [.shape(path), .end] : [.end]
        }
        switch state {
        case .blocked: return []
        case .idle:
            isFree = false
            if fingers.count == 1, !key, let free, let z = zone(f, free), z != .middle { state = .waiting(z, f); landed = now; still = true; return [] }
            guard fingers.count == 1, key, let z = zone(f, parts) else { state = .blocked; return [] }
            state = .active(z, start: f, last: f, sliding: parts.taps[z] == nil)
            path = [CGPoint(x: f.x * aspect, y: f.y)]
            return [.begin(z, Self.along(z, f))]
        case let .waiting(z, start):
            guard fingers.count == 1, key, f.id == start.id else { state = .blocked; return [] }
            let dx = abs(f.x - start.x) * aspect, dy = abs(f.y - start.y), side = z == .left || z == .right
            if hypot(dx, dy) > 0.02 { still = false }   // een duwtje tegen de muis is geen tik
            guard hypot(dx, dy) > 0.04 else { return [] }
            // Van de rand af is gewoon de muis bewegen
            guard free?.slides(z) == true, side ? dy > 2 * dx : dx > 2 * dy else { state = .blocked; return [] }
            isFree = true
            state = .active(z, start: f, last: f, sliding: true)
            return [.begin(z, Self.along(z, f))]
        case let .active(z, start, last, sliding):
            guard fingers.count == 1, key, f.id == last.id else { state = .blocked; path = []; return [.end] }
            if z == .middle {
                let p = CGPoint(x: f.x * aspect, y: f.y)
                state = .active(z, start: start, last: f, sliding: true)
                guard let l = path.last, hypot(p.x - l.x, p.y - l.y) > 0.006, path.count < 2000 else { return [] }
                path.append(p)
                return [.trace(p)]
            }
            // Een tik glijdt altijd een beetje: pas schuiven na een paar millimeter langs de rand (of een centimeter eraf)
            let side = z == .left || z == .right
            if !sliding, abs(f.x - start.x) < (side ? 0.07 : 0.03), abs(f.y - start.y) < (side ? 0.05 : 0.12) { return [] }
            let d = Self.along(z, f) - Self.along(z, last)
            // Uitgezet als schuifrand (alleen knoppen): van de knop af geveegd doet niets
            guard parts.slides(z) || isFree else { state = .active(z, start: start, last: f, sliding: true); return [] }
            guard abs(d) > 0.002 else { return [] }   // trillen van een stilliggende vinger
            state = .active(z, start: start, last: f, sliding: true)
            return [.slide(d, at: Self.along(z, f))]
        }
    }

    /// Geen beelden meer (trackpad losgekoppeld, slaap): loslaten zonder iets uit te voeren.
    mutating func drop() -> [Out] { defer { state = .blocked; path = [] }; return isActive ? [.end] : [] }
}

/// Eigen maat per rand, zoals versleept in het plaatje: "links,rechts,boven,onder" in procenten van de breedte; 0 = de algemene maat.
enum PadSizes {
    static let zones: [PadZone] = [.left, .right, .top, .bottom], range = 2.0...30
    static func list(_ raw: String) -> [PadZone: Double] {
        let v = raw.split(separator: ",", omittingEmptySubsequences: false).map { Double($0) ?? 0 }
        guard v.count == zones.count else { return [:] }
        return Dictionary(uniqueKeysWithValues: zip(zones, v).filter { $0.1.isFinite && $0.1 > 0 }.map { ($0, min(range.upperBound, max(range.lowerBound, $1))) })
    }
    static func raw(_ l: [PadZone: Double]) -> String { zones.map { String(format: "%.1f", locale: nil, l[$0] ?? 0) }.joined(separator: ",") }
    /// Als deel van de breedte (zijkant) of hoogte (boven en onder): wat PadGesture nodig heeft. Nooit over de helft.
    static func depth(_ raw: String, aspect: Double) -> [PadZone: Double] {
        list(raw).reduce(into: [:]) { $0[$1.key] = min(0.45, $1.value / 100 * ($1.key == .top || $1.key == .bottom ? aspect : 1)) }
    }
    /// Eén rand op `percent` van de breedte. De andere randen houden de maat die ze hadden.
    static func setting(_ z: PadZone, _ percent: Double, common: Double, own: String, aspect: Double) -> String {
        var l = all(common: common, own: own, aspect: aspect)
        l[z] = min(range.upperBound, max(range.lowerBound, percent))
        return raw(l)
    }
    /// De maat van elke rand in procenten van de breedte, ook als hij de algemene maat volgt.
    static func all(common: Double, own: String, aspect: Double) -> [PadZone: Double] {
        let p = PadGesture.Parts(width: common / 100, depth: depth(own, aspect: aspect))
        return zones.reduce(into: [:]) { $0[$1] = p.size($1, aspect: aspect) * 100 / ($1 == .left || $1 == .right ? 1 : aspect) }
    }
    static func selfTest() {
        let before = all(common: 10, own: "", aspect: 1.6), after = list(setting(.top, 50, common: 10, own: "", aspect: 1.6))
        precondition(after[.top] == 30 && [.left, .right, .bottom].allSatisfy { abs(after[$0]! - before[$0]!) < 0.06 }, "één rand anders, de rest blijft")
        precondition(list("") == [:] && list("1,2,3") == [:] && list("nan,inf,-4,x") == [:], "onzin = algemene maat")
        precondition(list(raw([.left: 7.5, .top: 12])) == [.left: 7.5, .top: 12] && list("0,99,0,0") == [.right: 30], "heen en terug, binnen bereik")
        var g = PadGesture()
        g.parts.bottom = true; g.parts.depth = depth("20,5,10,30", aspect: 1.6)
        func at(_ x: Double, _ y: Double) -> PadZone? { g.zone(.init(id: 1, x: x, y: y), g.parts) }
        precondition(at(0.18, 0.6) == .left && at(0.93, 0.6) == .middle && at(0.5, 0.85) == .top && at(0.5, 0.83) == .middle && at(0.5, 0.44) == .bottom, "maat per rand")
        precondition(at(0.02, 0.98) == .left && at(0.98, 0.02) == .right, "hoeken van de zijkanten")
        g.parts.topCorners = true
        precondition(at(0.02, 0.98) == .top && at(0.98, 0.02) == .right, "alleen boven de hoeken")
        g.parts.bottomCorners = true
        precondition(at(0.98, 0.02) == .bottom && at(0.02, 0.6) == .left, "ook onder")
    }
}

// MARK: - Vingers uitlezen

/// Leest het trackpad. `handle` loopt op de draad van MultitouchSupport en keert zonder toets meteen terug.
final class PadReader: @unchecked Sendable {
    static let shared = PadReader()
    /// Loopt op de hoofddraad.
    /// Derde waarde: welke toets uit de lijst je vasthoudt.
    var onEvent: (@MainActor (PadGesture.Out, UInt64, Int) -> Void)?

    private typealias Device = UnsafeMutableRawPointer
    private typealias Frame = @convention(c) (Device?, UnsafeRawPointer?, Int32, Double, Int32) -> Int32
    private static let lib = dlopen("/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport", RTLD_LAZY)
    private static func fn<T>(_ name: String, _ type: T.Type) -> T? { dlsym(lib, name).map { unsafeBitCast($0, to: type) } }
    private let list = fn("MTDeviceCreateList", (@convention(c) () -> Unmanaged<CFArray>?).self)
    private let register = fn("MTRegisterContactFrameCallback", (@convention(c) (Device, Frame) -> Void).self)
    private let unregister = fn("MTUnregisterContactFrameCallback", (@convention(c) (Device, Frame) -> Void).self)
    private let begin = fn("MTDeviceStart", (@convention(c) (Device, Int32) -> Int32).self)
    private let halt = fn("MTDeviceStop", (@convention(c) (Device) -> Int32).self)
    private let ident = fn("MTDeviceGetDeviceID", (@convention(c) (Device, UnsafeMutablePointer<UInt64>) -> Int32).self)
    private let surface = fn("MTDeviceGetSensorSurfaceDimensions", (@convention(c) (Device, UnsafeMutablePointer<Int32>, UnsafeMutablePointer<Int32>) -> Int32).self)
    private let tapCreate = fn("MTActuatorCreateFromDeviceID", (@convention(c) (UInt64) -> Unmanaged<CFTypeRef>?).self)
    private let tapOpen = fn("MTActuatorOpen", (@convention(c) (CFTypeRef) -> Int32).self)
    private let tapPlay = fn("MTActuatorActuate", (@convention(c) (CFTypeRef, Int32, UInt32, Float, Float) -> Int32).self)
    private let tapClose = fn("MTActuatorClose", (@convention(c) (CFTypeRef) -> Int32).self)

    private struct Pad { var id: UInt64 = 0; var layer = 0; var gesture = PadGesture() }
    typealias Layer = (key: PadKey, parts: PadGesture.Parts)
    static let freeLayer = -1   // geen toets vast
    private typealias Event = (out: PadGesture.Out, pad: UInt64, layer: Int)
    private let lock = NSLock()
    // Onder `lock`:
    private var pads: [Device: Pad] = [:]
    private var layers: [Layer] = []
    private var free: PadGesture.Parts?
    private var typed: UInt32 = 0
    private var lastFrame = 0.0
    private var touches = 0
    private var spot: Spot?
    private var landing: CGPoint?
    private var surfaceSize = CGSize(width: 142.7, height: 85.1)   // mm; gewone maat tot het echte trackpad gevonden is
    // Alleen de hoofddraad:
    private var devices: CFArray?   // houdt de apparaten in leven zolang we luisteren
    private var tappers: [UInt64: CFTypeRef] = [:]

    // Terugkeerwaarde 0 is verplicht: anders kan macOS zijn eigen veeggebaren kwijtraken.
    private static let frame: Frame = { device, data, count, _, _ in
        if let device { PadReader.shared.handle(device, data, Int(count)) }
        return 0
    }

    /// Waar je vinger nu ligt (0–1) en of het paneel meedoet; alleen voor het plaatje in Instellingen, niets wordt bewaard.
    struct Spot: Equatable { var x: Double, y: Double, works: Bool }
    var finger: Spot? { lock.withLock { spot } }
    /// Waar de muisaanwijzer stond toen je vinger neerkwam: daar hoort hij te blijven.
    var landed: CGPoint? { lock.withLock { landing } }
    /// Maat van het trackpad in millimeters.
    var size: CGSize { lock.withLock { surfaceSize } }

    var count: Int { lock.withLock { pads.count } }
    /// Hoeveel keer er een vinger landde sinds het aanzetten (voor de controle in Instellingen).
    var seen: Int { lock.withLock { touches } }

    /// (Opnieuw) luisteren naar alle trackpads. Geeft terug hoeveel er zijn.
    @discardableResult func start(_ layers: [Layer], free: PadGesture.Parts?) -> Int {
        stop()
        guard let list, let register, let begin, let all = list()?.takeRetainedValue() else { return 0 }
        var found: [Device: Pad] = [:], size: CGSize?
        for i in 0..<CFArrayGetCount(all) {
            guard let raw = CFArrayGetValueAtIndex(all, i) else { continue }
            let d = Device(mutating: raw)
            var w: Int32 = 0, h: Int32 = 0   // honderdsten van een millimeter
            _ = surface?(d, &w, &h)
            // Touch Bar en Magic Mouse melden zich hier ook: een trackpad is minstens 3 cm hoog en breder dan hoog
            guard h > 3000, w > h else { continue }
            var pad = Pad()
            _ = ident?(d, &pad.id)
            pad.gesture.aspect = Double(w) / Double(h)
            found[d] = pad
            size = CGSize(width: Double(w) / 100, height: Double(h) / 100)
        }
        devices = all
        lock.withLock { self.layers = layers; self.free = free; pads = found; touches = 0; spot = nil; if let size { surfaceSize = size } }
        for (d, _) in found { register(d, Self.frame); _ = begin(d, 0) }
        return found.count
    }

    func stop() {
        let (old, out) = lock.withLock {
            let out = dropAll()
            defer { pads = [:]; spot = nil }
            return (Array(pads.keys), out)
        }
        send(out)
        for d in old { unregister?(d, Self.frame); _ = halt?(d) }
        // Een laatste beeld kan nog onderweg zijn: de apparaten nog even in leven houden
        if let keep = devices { DispatchQueue.main.asyncAfter(deadline: .now() + 1) { _ = keep } }
        devices = nil
        tappers.values.forEach { _ = tapClose?($0) }
        tappers = [:]
    }

    /// Toetsen of delen gewijzigd: overnemen zonder opnieuw te beginnen.
    func update(_ layers: [Layer], free: PadGesture.Parts?) { lock.withLock { self.layers = layers; self.free = free } }

    /// Alleen onder `lock`.
    private func dropAll() -> [Event] {
        pads.keys.flatMap { d in (pads[d]?.gesture.drop() ?? []).map { ($0, pads[d]?.id ?? 0, pads[d]?.layer ?? 0) } }
    }

    /// Bezig, maar al even geen beeld van het trackpad: loslaten (anders blijft de muisaanwijzer vast staan).
    func dropIfSilent() {
        send(lock.withLock {
            guard ProcessInfo.processInfo.systemUptime - lastFrame > 1.5 else { return [] }
            return dropAll()
        })
    }

    /// Licht tikje van het trackpad zelf.
    @MainActor func tick(_ id: UInt64) {
        if tappers[id] == nil, let t = tapCreate?(id)?.takeRetainedValue(), tapOpen?(t) == 0 { tappers[id] = t }
        if let t = tappers[id] { _ = tapPlay?(t, 3, 0, 0, 0) }
    }

    private func send(_ out: [Event]) {
        guard !out.isEmpty else { return }
        DispatchQueue.main.async { MainActor.assumeIsolated { out.forEach { self.onEvent?($0.out, $0.pad, $0.layer) } } }
    }

    private func handle(_ device: Device, _ data: UnsafeRawPointer?, _ count: Int) {
        lock.lock()
        guard var pad = pads[device] else { lock.unlock(); return }
        var fingers: [PadGesture.Finger] = []
        if let data, count > 0, count < 32 {
            for i in 0..<count {
                let p = data + i * 96, state = p.loadUnaligned(fromByteOffset: 20, as: Int32.self)
                guard state == 3 || state == 4 else { continue }   // raakt aan; niet zwevend of net los
                let x = p.loadUnaligned(fromByteOffset: 32, as: Float.self), y = p.loadUnaligned(fromByteOffset: 36, as: Float.self)
                // Buiten 0–1 (of geen getal) = Apple heeft de indeling veranderd: dan liever niets doen
                guard x.isFinite, y.isFinite, (-0.1...1.1).contains(x), (-0.1...1.1).contains(y) else { continue }
                fingers.append(.init(id: p.loadUnaligned(fromByteOffset: 16, as: Int32.self), x: Double(x), y: Double(y)))
            }
        }
        var held = false
        if !fingers.isEmpty {
            if pad.gesture.isIdle {
                touches += 1
                pad.gesture.free = nil
                if !layers.isEmpty || free != nil { landing = CGEvent(source: nil)?.location }
                if !pads.contains(where: { $0.key != device && $0.value.gesture.isActive }) {
                    typed = Self.keysTyped
                    if let i = PadKey.held(layers.map(\.key)) {
                        held = true
                        pad.layer = i
                        pad.gesture.parts = layers[i].parts
                    } else if let free, !Self.buttonDown, Self.sinceTyping > 0.6 {
                        pad.layer = Self.freeLayer
                        pad.gesture.free = free
                    }
                }
            } else if pad.gesture.isWaiting || pad.gesture.isFree {
                // Iets ingedrukt = klikken of slepen, getypt = een handpalm: dan is het trackpad gewoon van macOS.
                // Schuift het paneel eenmaal, dan hoort indrukken er juist bij (grotere stappen).
                held = (pad.gesture.isFree || !Self.buttonDown) && Self.keysTyped == typed
            } else if pad.gesture.isActive {
                // Een vastgehouden letter telt zelf door in het aantal aanslagen
                held = layers.indices.contains(pad.layer) && layers[pad.layer].key.held && (layers[pad.layer].key.code != nil || Self.keysTyped == typed)
            }
        }
        lastFrame = ProcessInfo.processInfo.systemUptime
        pad.gesture.now = lastFrame
        let out = pad.gesture.step(fingers, key: held)
        pads[device] = pad
        spot = fingers.first.map { Spot(x: $0.x, y: $0.y, works: pad.gesture.isActive || pad.gesture.isWaiting) }
        let id = pad.id, layer = pad.layer
        send(out.map { ($0, id, layer) })   // binnen het slot: anders kan "los" van stop() vóór dit begin aankomen en blijft de aanwijzer vast
        lock.unlock()
    }

    /// Alleen het aantal aanslagen, nooit welke toets.
    private static var sinceTyping: Double { CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: .keyDown) }
    /// Seconden sinds de laatste klik.
    static var sinceClick: Double { min(CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: .leftMouseDown), CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: .rightMouseDown)) }
    static var buttonDown: Bool { CGEventSource.buttonState(.hidSystemState, button: .left) || CGEventSource.buttonState(.hidSystemState, button: .right) }
    private static var keysTyped: UInt32 { CGEventSource.counterForEventType(.hidSystemState, eventType: .keyDown) }
}

// MARK: - Zelftest

extension PadGesture {
    static func selfTest() {
        func f(_ x: Double, _ y: Double, _ id: Int32 = 1) -> [Finger] { [Finger(id: id, x: x, y: y)] }
        func slid(_ o: [Out], _ d: Double, _ at: Double) -> Bool {
            guard o.count == 1, case let .slide(a, b) = o[0] else { return false }
            return abs(a - d) < 0.0001 && abs(b - at) < 0.0001
        }
        var g = PadGesture()
        precondition(g.step(f(0.95, 0.3), key: true) == [.begin(.right, 0.3)] && slid(g.step(f(0.95, 0.4), key: true), 0.1, 0.4), "rechterrand")
        precondition(g.step(f(0.95, 0.4005), key: true).isEmpty, "trillen telt niet")
        precondition(slid(g.step(f(0.95, 0.4025), key: true), 0.0025, 0.4025), "heel langzaam schuiven telt op")
        precondition(slid(g.step(f(0.6, 0.5), key: true), 0.0975, 0.5), "van de rand af geschoven blijft de rand")
        precondition(g.step(f(0.5, 0.5), key: false) == [.end] && g.step(f(0.5, 0.6), key: true).isEmpty && g.step([], key: false).isEmpty, "toets los = stop")
        precondition(g.step(f(0.5, 0.5), key: false).isEmpty && g.step(f(0.5, 0.6), key: true).isEmpty, "vinger lag er al vóór de toets")
        _ = g.step([], key: false)
        precondition(g.step(f(0.5, 0.95), key: true) == [.begin(.top, 0.5)] && g.step(f(0.515, 0.95), key: true).isEmpty
                     && g.step([], key: true) == [.press(.top, 1), .end], "tik op een knop")
        _ = g.step(f(0.2, 0.95), key: true)
        precondition(slid(g.step(f(0.3, 0.95), key: true), 0.1, 0.3) && slid(g.step(f(0.2, 0.95), key: true), -0.1, 0.2)
                     && g.step([], key: true) == [.end], "bovenaan slepen is geen tik, ook niet terug op dezelfde plek")
        _ = g.step(f(0.5, 0.5), key: true)
        precondition(g.step(f(0.5, 0.5) + f(0.6, 0.5, 2), key: true) == [.end] && g.step(f(0.5, 0.5), key: true).isEmpty, "twee vingers zijn van macOS")
        _ = g.step([], key: true); _ = g.step(f(0.5, 0.5), key: true)
        precondition(g.step([], key: true) == [.end], "tik in het midden doet niets")
        _ = g.step(f(0.02, 0.5), key: true)
        precondition(g.drop() == [.end] && g.drop().isEmpty, "trackpad weg")
        _ = g.step([], key: false)
        g.parts = Parts(left: false, right: true, top: false, bottom: true, taps: [:], shapes: false)
        func zone(_ x: Double, _ y: Double) -> PadZone? { g.zone(f(x, y)[0], g.parts) }
        precondition(zone(0.02, 0.5) == nil && zone(0.5, 0.95) == nil && zone(0.98, 0.95) == .right && zone(0.5, 0.05) == .bottom, "delen uit")
        g.parts = Parts(top: false)
        _ = g.step(f(0.2, 0.95), key: true)
        precondition(g.step(f(0.5, 0.95), key: true).isEmpty && g.step([], key: true) == [.end], "alleen knoppen: van de knop af geveegd")
        g.parts = Parts(taps: [:])
        _ = g.step(f(0.2, 0.95), key: true)
        precondition(slid(g.step(f(0.21, 0.95), key: true), 0.01, 0.21) && g.step([], key: true) == [.end], "zonder knoppen meteen schuiven")
        // Zonder toets
        g = PadGesture()
        precondition(g.step(f(0.02, 0.5), key: false).isEmpty && g.step(f(0.02, 0.6), key: true).isEmpty, "zonder toets staat standaard uit")
        _ = g.step([], key: true)
        g.free = Parts(taps: [:], shapes: false, width: 0.05)
        precondition(g.step(f(0.98, 0.5), key: false).isEmpty && g.isWaiting && g.step(f(0.98, 0.52), key: true).isEmpty, "eerst afwachten")
        precondition(g.step(f(0.98, 0.55), key: true) == [.begin(.right, 0.55)] && g.isFree && slid(g.step(f(0.98, 0.65), key: true), 0.1, 0.65)
                     && g.step([], key: true) == [.end], "langs de rand geschoven")
        _ = g.step(f(0.5, 0.5), key: false)
        precondition(g.step(f(0.98, 0.5), key: true).isEmpty && g.step(f(0.98, 0.7), key: true).isEmpty, "slepend bij de rand gekomen telt niet")
        _ = g.step([], key: true); _ = g.step(f(0.98, 0.5), key: false)
        precondition(g.step(f(0.9, 0.52), key: true).isEmpty && !g.isWaiting && g.step(f(0.98, 0.9), key: true).isEmpty, "van de rand af is de muis bewegen")
        _ = g.step([], key: true); _ = g.step(f(0.98, 0.5), key: false)
        precondition(g.step(f(0.98, 0.6), key: false).isEmpty && g.step(f(0.98, 0.7), key: true).isEmpty, "ingedrukt slepen of typen telt niet")
        _ = g.step([], key: true); _ = g.step(f(0.98, 0.5), key: false)
        precondition(g.step(f(0.98, 0.5) + f(0.5, 0.5, 2), key: true).isEmpty && g.step(f(0.98, 0.7), key: true).isEmpty, "duim op de rand, andere vinger erbij")
        _ = g.step([], key: true); _ = g.step(f(0.98, 0.5), key: false)
        precondition(g.step([], key: true).isEmpty && g.step(f(0.9, 0.5), key: false).isEmpty && !g.isWaiting, "tik op de rand; naast de smalle rand")
        // Knoppen op elke rand
        precondition([0.9, 0.5, 0.1].map { button(.left, $0, of: 3) } == [0, 1, 2] && [0.9, 0.1].map { button(.right, $0, of: 2) } == [0, 2]
                     && [0.1, 0.5, 1].map { button(.bottom, $0, of: 3) } == [0, 1, 2] && [0.49, 0.51].map { button(.top, $0, of: 2) } == [0, 2], "van boven of van links")
        g = PadGesture()
        g.parts = Parts(taps: [.left: 2, .right: 3])
        _ = g.step(f(0.02, 0.9), key: true)
        precondition(g.step(f(0.03, 0.88), key: true).isEmpty && g.step([], key: false) == [.press(.left, 0), .end], "tik linksboven")
        _ = g.step(f(0.98, 0.5), key: true)
        precondition(slid(g.step(f(0.98, 0.6), key: true), 0.1, 0.6) && g.step(f(0.98, 0.5), key: true).count == 1 && g.step([], key: true) == [.end], "schuiven blijft, en is geen tik")
        g.parts = Parts(left: false, taps: [.left: 3])
        _ = g.step(f(0.02, 0.1), key: true)
        precondition(g.step(f(0.02, 0.4), key: true).isEmpty && g.step([], key: true) == [.end], "alleen knoppen: eraf geveegd doet niets")
        _ = g.step(f(0.02, 0.1), key: true)
        precondition(g.step([], key: true) == [.press(.left, 2), .end], "alleen knoppen: linksonder")
        // Knoppen zonder toets
        g = PadGesture()
        g.free = Parts(left: false, right: true, top: false, taps: [.left: 2], shapes: false, width: 0.05)
        func tap(_ x: Double, _ y: Double, for s: Double, to: Double = 0, key: Bool = true) -> [Out] {
            g.now += 1
            let a = g.step(f(x, y), key: false)
            g.now += s
            let b = g.step(f(x, y + to), key: key)
            return a + b + g.step([], key: false)
        }
        precondition(tap(0.02, 0.2, for: 0.1) == [.press(.left, 2), .end], "korte tik")
        precondition(tap(0.02, 0.2, for: 0.5).isEmpty && tap(0.02, 0.2, for: 0.1, to: 0.03).isEmpty, "rusten of duwen is geen tik")
        precondition(tap(0.02, 0.2, for: 0.1, key: false).isEmpty, "ingedrukt (klikken) of getypt is geen tik")
        precondition(tap(0.02, 0.2, for: 0.1, to: 0.3).isEmpty && tap(0.98, 0.5, for: 0.1).isEmpty && tap(0.5, 0.5, for: 0.1).isEmpty, "links schuift niet, rechts en midden hebben geen knoppen")
        _ = g.step(f(0.02, 0.5), key: false)
        precondition(g.step(f(0.02, 0.5) + f(0.5, 0.5, 2), key: true).isEmpty && g.step([], key: false).isEmpty, "twee vingers zijn geen knop")
        PadTaps.selfTest()
        PadShape.selfTest()
        PadShot.selfTest()
        PadSizes.selfTest()
        PadKey.selfTest()
        PadSlide.selfTest()
        PadPlace.selfTest()
        print("trackpad ok")
    }
}
