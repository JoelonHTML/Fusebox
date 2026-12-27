import SwiftUI
import CoreBluetooth

// MARK: - Docked-pagina: bovenaan wat de Mac binnenkrijgt, daaronder per poort een korte lijst poort → kabel → lader/dock → apparaten
//
// Schermen: DisplayLink-schermen onder het DisplayLink-apparaat, eigen (DisplayPort/HDMI) onder de poort met video, de rest apart.
// Per regel één getal rechts; hubs en de Billboard van een dock alleen met "Show hubs & internals".
// Klik op een regel voor de details. Gegevens: PoortenData.swift; alleen bijgewerkt zolang deze pagina open is.

struct PortsView: View {
    @StateObject private var watcher = PortWatcher()
    @StateObject private var wireless = WirelessWatcher()
    @AppStorage("dockedWireless") private var showWireless = true
    @Environment(\.windowVisible) private var visible
    var body: some View {
        let wl = showWireless ? WirelessTree.build(bt: wireless.bt, uplink: wireless.uplink, down: wireless.down, up: wireless.up) : ([], [])
        ScrollView {
            PortsContent(snap: watcher.snap, loaded: watcher.loaded, wireless: wl, btCount: showWireless ? wireless.bt?.connected.count ?? 0 : 0)
                .padding(.horizontal, 12).padding(.bottom, 12)
        }
        .clipped()   // niet onder de doorzichtige werkbalk doorschuiven
        .onAppear { watcher.start(); if showWireless { wireless.start() } }
        .onDisappear { watcher.stop(); wireless.stop() }
        .onChange(of: showWireless) { _, on in if on && visible { wireless.start() } else { wireless.stop() } }
        // Venster bedekt of geminimaliseerd: niets lezen. Terug in beeld: start() leest meteen opnieuw.
        .onChange(of: visible) { _, on in
            if on { watcher.start(); if showWireless { wireless.start() } } else { watcher.stop(); wireless.stop() }
        }
    }
}

private struct WindowVisibleKey: EnvironmentKey { static let defaultValue = true }
extension EnvironmentValues {
    /// Is het hoofdvenster te zien? Anders dan `onScreen` ook waar bij low impact (daar staan alleen de animaties uit).
    var windowVisible: Bool { get { self[WindowVisibleKey.self] } set { self[WindowVisibleKey.self] = newValue } }
}

struct PortsContent: View {
    let snap: PortsSnapshot, loaded: Bool
    var wireless: (groups: [TNode], paired: [TNode]) = ([], [])
    var btCount = 0
    @AppStorage("dockedInternals") private var internals = false   // keuze onthouden
    @AppStorage("dockedEmpty") private var showEmpty = true         // lege poorten als één regel onderaan
    @AppStorage("dockedDisplays") private var showDisplays = true
    @Environment(\.theme) private var theme

    var body: some View {
        let sums = PortSum.all(snap), displays = showDisplays ? snap.displays : []
        VStack(alignment: .leading, spacing: 14) {
            let jack = snap.jack
            let groups = PortTree.build(sums, internals: internals, displays: displays) + (jack.plugged ? [Self.jackNode(jack)] : [])
            IntoMac(snap: snap, loaded: loaded, sums: sums, displays: displays, bt: btCount,
                    words: PortTree.build(sums, internals: false, displays: displays).filter { !$0.children.isEmpty }.map(PortTree.describe)).padding(.top, 2)
            // Bovenaan (onder de kop): hubs en interne onderdelen van een dock tonen/verbergen
            HStack(spacing: 14) {
                Spacer(minLength: 0)
                Button { withAnimation(.snappy(duration: 0.25)) { internals.toggle() } } label: {
                    Label(internals ? "Hide hubs & internals" : "Show hubs & internals", systemImage: "point.3.filled.connected.trianglepath.dotted")
                        .font(theme.label(11)).foregroundStyle(theme.onRow(true)).contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
            if loaded && snap.ports.isEmpty {
                Text("No USB-C or MagSafe ports found on this Mac.").font(theme.label(12)).foregroundStyle(theme.secondary).padding(.vertical, 20)
            }
            DockedList(groups: groups,
                       empty: showEmpty ? sums.filter { !$0.port.connected && !$0.port.liquid } : [], emptyExtra: showEmpty && !jack.plugged ? [L("Headphone jack")] : [], sums: sums,
                       wireless: wireless.groups, paired: wireless.paired)
            otherDevices
        }
    }

    /// De koptelefoonaansluiting als eigen "poort", met wat erin zit eronder.
    static func jackNode(_ j: AudioJack) -> TNode {
        var dev = TNode(id: "jack:dev", kind: .device, icon: j.mic ? "headset" : "headphones", title: j.mic ? L("Headset") : L("Headphones or speakers"))
        dev.facts = [j.inUse ? L("sound plays here") : L("not used for sound")]
        dev.info = j.inUse ? nil : L("Plugged in, but your Mac sends sound elsewhere. Choose it in Control Center › Sound.")
        var port = TNode(id: "jack", kind: .port, icon: "headphones", title: L("Headphone jack"))
        port.facts = ["3.5 mm", j.rateKHz.map { "\(trim($0)) kHz" }].compactMap { $0 }
        port.pairs = [RawLine(key: j.mic ? L("Headset with microphone") : L("Headphones or speakers"), value: L("connected")),
                      RawLine(key: L("Sound output"), value: j.inUse ? L("this jack") : L("elsewhere"))] + (j.rateKHz.map { [RawLine(key: L("Sample rate"), value: "\(trim($0)) kHz")] } ?? [])
        port.children = [dev]
        return port
    }

    @ViewBuilder private var otherDevices: some View {
        let claimed = Set(snap.ports.flatMap(\.usbRoots))
        let other = snap.usb.filter { !claimed.contains($0.id) }
        let sockets = Set(snap.ports.filter { !$0.isMagSafe }.map { String($0.number) })
        let otherTB = snap.tb.filter { $0.socket.map { !sockets.contains($0) } ?? true }
        if !other.isEmpty || !otherTB.isEmpty {
            Disclosure(title: L("Other devices"), count: Ports.devices(other).count + otherTB.count) {
                Text("Not linked to a specific port (built in, or behind a Thunderbolt dock).").font(theme.label(10)).foregroundStyle(theme.onRow(true))
                DeviceTree(roots: other, tb: otherTB)
            }
        }
    }
}

// MARK: - Kop: wat er nu de Mac in gaat

private struct IntoMac: View {
    let snap: PortsSnapshot, loaded: Bool, sums: [PortSum], displays: [DisplayInfo]
    var bt = 0
    var words: [String] = []   // per poort één zin in gewone woorden (altijd zonder hubs, ook als die zichtbaar zijn)
    @Environment(\.theme) private var theme

    var body: some View {
        let n = snap.power
        let screens = displays.filter { $0.link != .builtIn }.count
        let input = Ports.powerIn(n, loaded: loaded)
        let charger = sums.compactMap(\.port.charger).max { $0.maxW < $1.maxW }
        let fastest = sums.filter { $0.port.links.contains { $0.type != "DisplayPort" } }.compactMap(\.dataBps).max()
        let devices = sums.map(\.deviceCount).reduce(0, +)
        VStack(alignment: .leading, spacing: 10) {
            if Power.hasBattery {   // een Mac zonder batterij meldt niet wat er binnenkomt
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    VStack(alignment: .leading, spacing: 0) {
                        BigNum(value: input.value, unit: "W", size: 34)
                        Text(input.caption).font(theme.label(10)).foregroundStyle(theme.onRow(true))
                    }
                    Spacer(minLength: 8)
                    if let n, let pc = n.percent {
                        VStack(alignment: .trailing, spacing: 0) {
                            BigNum(value: "\(Int(pc.rounded()))", unit: "%", size: 24)
                            Text(batteryText(n)).font(theme.label(10)).foregroundStyle(theme.onRow(true)).lineLimit(1)
                        }
                    }
                }
            }
            NetFlow(spacing: 6) {
                if let c = charger { stat("bolt.fill", "\(trim(c.maxW)) W", L("charger")) }
                if let f = fastest { stat("arrow.left.arrow.right", speedParts(f).0 + " " + speedParts(f).1, L("link")) }
                if devices > 0 { stat("point.3.connected.trianglepath.dotted", "\(devices)", devices == 1 ? L("device") : L("devices")) }
                if bt > 0 { stat("antenna.radiowaves.left.and.right", "\(bt)", "Bluetooth") }
                if screens > 0 { stat("display.2", "\(screens)", screens == 1 ? L("display") : L("displays")).help(displays.map(Displays.line).joined(separator: "\n")) }
            }
            if !words.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(words, id: \.self) { Text($0) }
                }
                .font(theme.label(11)).foregroundStyle(theme.onRow(true)).fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .themedRow(theme)
    }

    private func batteryText(_ n: PowerNow) -> String {
        if n.full { return L("battery full") }
        if n.charging { return L("charging") + (n.minutes.map { L(" · full in \(duration($0))") } ?? "") }
        return n.external ? L("not charging") : (n.minutes.map { L("\(duration($0)) left") } ?? L("on battery"))
    }

    private func stat(_ icon: String, _ value: String, _ label: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon).font(.system(size: 9 * theme.scale)).foregroundStyle(theme.onRow(true))
            Text(value).font(theme.number(11)).foregroundStyle(theme.onRow())
            Text(label).font(theme.label(10)).foregroundStyle(theme.onRow(true))
        }
        .padding(.horizontal, 7).padding(.vertical, 3)
        .background(theme.tile, in: .capsule)
    }
}

// MARK: - Lijst per poort

/// Wat er nu loopt naast wat maximaal kan (data in bit/s, stroom in W). `slow` = loopt duidelijk onder wat kan.
struct LinkLoad { var now: Double?, max: Double?, power = false, slow = false, unit: String? = nil, icon: String? = nil }   // slow + icon: icoon en getal in waarschuwingskleur

struct TNode: Identifiable {
    enum Kind { case port, cable, source, hub, device, tb, display }
    let id: String, kind: Kind, icon: String, title: String
    var main: LinkLoad? = nil       // het ene getal rechts
    var facts: [String] = []        // hooguit 4 korte feiten
    var warn: String? = nil         // één gewone zin onder de regel
    var info: String? = nil         // ⓘ met uitleg bij aanwijzen
    var dim = false
    var feeds = false               // lader die de Mac nu echt voedt (maar één tegelijk)
    var children: [TNode] = []
    var portID: String? = nil
    var usb: USBDev? = nil
    var display: DisplayInfo? = nil
    var pairs: [RawLine] = []       // details als "naam  waarde" (draadloos)
    var raw: [RawLine] = []
}

enum PortTree {
    /// Per aangesloten poort (of poort met vocht) één groep. `internals`: ook hubs (ook die in een dock) en de Billboard tonen.
    static func build(_ sums: [PortSum], internals: Bool, displays: [DisplayInfo] = []) -> [TNode] {
        var groups = sums.filter { $0.port.connected || $0.port.liquid }.map { port($0, internals: internals) }
        var left = displays.filter { $0.link != .builtIn }
        // DisplayLink: onder het DisplayLink-apparaat; zit dat als enige apparaat in de poort, dan is dat de bronregel
        let vid = Displays.displayLinkVID
        var dlRows = Set<String>()
        for s in sums {
            for d in s.roots.flatMap({ [$0] + $0.leaves }) where d.vid == vid { dlRows.insert("usb:\(d.id)") }
            if !internals, s.roots.count == 1, s.roots[0].vid == vid { dlRows.insert("src:" + s.id) }
        }
        // ponytail: twee DisplayLink-apparaten → alle DisplayLink-schermen onder het eerste
        if attach(left.filter { $0.link == .displayLink }, to: dlRows, in: &groups, displayLink: true) { left.removeAll { $0.link == .displayLink } }
        // Eigen aansluiting: onder de enige poort met video.
        // ponytail: met video op meerdere poorten is niet te zien welk scherm waar zit; dan in "Displays" (de crossbar kan dat later koppelen)
        let video = sums.filter { $0.port.connected && $0.port.links.contains { $0.type == "DisplayPort" } }
        if video.count == 1, attach(left.filter { $0.link == .native }, to: ["src:" + video[0].id], in: &groups, displayLink: false) {
            left.removeAll { $0.link == .native }
        }
        if !left.isEmpty {
            groups.append(TNode(id: "displays", kind: .port, icon: "display.2", title: L("Displays"), facts: [L("not linked to a port")],
                                children: left.map { display($0, portID: nil) }))
        }
        return groups
    }

    /// Hangt schermen onder de eerste regel met een van deze ids; true als dat lukte.
    private static func attach(_ ds: [DisplayInfo], to ids: Set<String>, in groups: inout [TNode], displayLink: Bool) -> Bool {
        guard !ds.isEmpty else { return false }
        func walk(_ n: inout TNode, _ port: String?) -> Bool {
            if ids.contains(n.id) {
                n.children += ds.map { display($0, portID: port) }
                if displayLink {
                    n.facts.insert(ds.count == 1 ? L("1 display via DisplayLink") : L("\(ds.count) displays via DisplayLink"), at: 0)
                    n.info = [n.info, Displays.displayLinkInfo].compactMap { $0 }.joined(separator: "\n\n")
                }
                return true
            }
            for i in n.children.indices where walk(&n.children[i], port) { return true }
            return false
        }
        for i in groups.indices {
            let port = groups[i].portID
            if walk(&groups[i], port) { return true }
        }
        return false
    }

    /// Scherm: verversing rechts (met "/ max" als het lager loopt dan kan), pixels · inch · "looks like" eronder.
    private static func display(_ d: DisplayInfo, portID: String?) -> TNode {
        let below = d.maxHz > d.hz + 1
        return TNode(id: "disp:\(d.id)", kind: .display, icon: "display", title: d.name,
                     main: d.hz > 0 ? LinkLoad(now: d.hz, max: below ? d.maxHz : nil, slow: below, unit: "Hz") : nil,
                     facts: Displays.facts(d), warn: Displays.warning(d), portID: portID, display: d)
    }

    /// Bij welke regel een oordeel hoort.
    private static func notes(_ p: PortSum, _ topics: Set<PortNote.Topic>) -> (warn: String?, info: String?) {
        let ns = p.notes.filter { topics.contains($0.topic) }
        let info = ns.filter { $0.level == .info }.map(\.text)
        return (ns.first { $0.level == .warn }?.text, info.isEmpty ? nil : info.joined(separator: "\n\n"))
    }

    /// Hoogste snelheid van wat erachter zit, als die vaststaat (USB 2- of 3.0-hub/apparaat).
    private static func sourceMax(_ p: PortSum) -> Double? {
        let all = p.roots.map { $0.bcd.flatMap(Ports.usbMax) }
        return all.isEmpty || all.contains(nil) ? nil : all.compactMap { $0 }.max()   // één onzekere = geen uitspraak
    }

    private static func port(_ p: PortSum, internals: Bool) -> TNode {
        let pmax = Ports.portMax(p.port.supported)
        // Trager dan poort, kabel en apparaat samen toelaten? Dan zit er ergens een rem op.
        let allowed = [pmax, p.cableBps, sourceMax(p)].compactMap { $0 }.min()
        let slow = p.dataBps.map { now in allowed.map { now < $0 * 0.9 } ?? false } ?? false
        let types = Set(p.port.links.map(\.type))
        let kind = types.contains("CIO") ? "Thunderbolt" : types.contains("USB3") ? "USB 3" : types.contains("USB2") ? "USB 2"
            : types.contains("DisplayPort") ? L("video") : nil
        let n = notes(p, [.port, .data])
        var node = TNode(id: "port:" + p.id, kind: .port, icon: p.port.isMagSafe ? "bolt.horizontal.fill" : "cable.connector",
                         title: p.port.title,
                         main: p.port.isMagSafe || p.dataBps == nil ? p.nowW.map { LinkLoad(now: $0, max: nil, power: true) } : LinkLoad(now: p.dataBps, max: pmax, slow: slow),
                         facts: [kind, p.port.isMagSafe ? nil : p.nowW.map { L("\(trim($0)) W in") }].compactMap { $0 },
                         warn: n.warn ?? (slow ? L("Runs slower than the port, cable and device allow. Try another cable.") : nil), info: n.info, portID: p.id)
        guard p.port.connected else { return node }   // leeg, maar met vocht: alleen de waarschuwing
        let src = source(p, internals: internals)
        node.children = p.port.isMagSafe ? [src] : [cable(p, src)]
        return node
    }

    private static func cable(_ p: PortSum, _ src: TNode) -> TNode {
        let c = p.port.cable
        var facts = [c == nil ? L("no e-marker") : p.cableKind, "\(p.cableMaxW) W"]
        if let l = c?.latency, (1...8).contains(l) { facts.append(l == 8 ? L("over 7 m") : "~\(l) m") }
        let data = !p.port.links.isEmpty && p.cableBps != nil
        let n = notes(p, [.cable])
        return TNode(id: "cable:" + p.id, kind: .cable, icon: "cable.connector.horizontal", title: L("Cable"),
                     main: data ? LinkLoad(now: p.dataBps, max: p.cableBps) : LinkLoad(now: nil, max: Double(p.cableMaxW), power: true),
                     facts: data ? facts : [facts[0]] + facts.dropFirst(2), warn: n.warn, info: n.info, children: [src], portID: p.id)
    }

    private static func source(_ p: PortSum, internals: Bool) -> TNode {
        var facts: [String] = []
        if let now = p.nowW, p.port.charger != nil { facts.append(L("\(trim(now)) W to Mac")) }
        if let w = p.port.charger?.winning { facts.append("\(volt(w.mV)) × \(amp(w.mA))") }
        if p.port.charger == nil, let r = p.roots.first, !r.hub { facts.append(r.maker) }
        var kids: [TNode]
        if internals { kids = p.roots.compactMap { usb($0, via: 0) } }
        else { kids = p.devices.map { device($0) } }
        kids += p.tb.map { TNode(id: "tb:\($0.id)", kind: .tb, icon: "bolt.horizontal.fill", title: $0.name, facts: [$0.vendor, "Thunderbolt"].filter { !$0.isEmpty }, portID: p.id) }
        if !internals, p.roots.count == 1, !p.roots[0].hub { kids = [] }   // één los apparaat: dat is deze regel zelf
        let n = notes(p, [.power, .devices])
        return TNode(id: "src:" + p.id, kind: .source, icon: p.what.icon, title: p.what.name,
                     main: p.port.charger.map { LinkLoad(now: $0.maxW, max: nil, power: true) } ?? p.dataBps.map { LinkLoad(now: $0, max: nil) },
                     facts: facts, warn: n.warn, info: n.info, feeds: p.now != nil, children: kids, portID: p.id)
    }

    /// Apparaat in de gewone weergave: naam, snelheid, maker en USB-soort.
    private static func device(_ d: USBDev) -> TNode {
        // Een USB 3-schijf op USB 2-snelheid meldt zich als versie 2.1. Sommige echte USB 2-sticks ook, dus een weetje en geen waarschuwing
        let slow = d.disk && d.bcd == 0x210 && d.bps == 480e6
        let power = Ports.powerNote(d)   // vroeg meer stroom dan de poort geeft, of krijgt duidelijk minder dan het kan
        let net = d.ether?.note()        // netwerkadapter: kabel loopt onder wat de adapter kan
        let infos = [slow ? L("Runs at USB 2 speed. If this drive supports USB 3, try another cable or port.") : nil, power?.serious == false ? power?.text : nil, net?.serious == false ? net?.text : nil].compactMap { $0 }
        return TNode(id: "usb:\(d.id)", kind: .device, icon: deviceIcon(d), title: d.name, main: LinkLoad(now: d.bps, max: nil),
                     facts: [d.maker, d.bps.map(shortSpeed)].compactMap { $0 },
                     warn: net?.serious == true ? L("Network cable: ") + (net?.text ?? "") : power?.serious == true ? power?.text : nil,
                     info: infos.isEmpty ? nil : infos.joined(separator: "\n\n"), usb: d)
    }

    /// Met "internals": de echte USB-boom. Hubs zonder iets erachter vallen weg; een hub met alleen één hub eronder wordt één regel.
    private static func usb(_ d: USBDev, via: Int) -> TNode? {
        guard d.hub else {
            var n = device(d)
            if d.billboard { n.facts = [L("mode info from the dock")]; n.dim = true; n.info = L("Billboard: the dock tells the Mac which extra modes (such as video over USB-C) are not active.") }
            return n
        }
        if d.leaves.isEmpty { return nil }
        if d.children.count == 1, d.children[0].hub { return usb(d.children[0], via: via + 1) }
        return TNode(id: "usb:\(d.id)", kind: .hub, icon: deviceIcon(d), title: d.name, main: LinkLoad(now: d.bps, max: nil),
                     facts: [d.maker, via > 0 ? L("\(via + 1) hubs") : nil].compactMap { $0 },
                     warn: Ports.budget(d.children, supplyMA: d.poolMA)?.over == true ? L("Its devices ask for more power than this hub can supply.") : nil, dim: true,
                     children: d.children.compactMap { usb($0, via: 0) }, usb: d)
    }

    static func shortSpeed(_ b: Double) -> String {
        switch b { case ..<100e6: "USB 1"; case ..<1e9: "USB 2"; default: "USB 3" }
    }

    /// Eén regel gewone tekst per poort, in gewone woorden i.p.v. merknamen:
    /// "USB-C links: kabel naar dock. Laadt de Mac op. Daaraan: 2 monitoren, internetkabel, toetsenbord."
    static func describe(_ g: TNode) -> String {
        // Hubs zijn tussenstations, een adapter met schermen erachter telt als die schermen; grijze binnenkant (Billboard) weg.
        func things(_ ns: [TNode]) -> [TNode] {
            ns.flatMap { n -> [TNode] in n.kind == .hub || !n.children.isEmpty ? things(n.children) : n.dim ? [] : [n] }
        }
        func list(_ ns: [TNode]) -> String {
            var order: [String] = [], count: [String: (Int, String)] = [:]
            for n in things(ns) {
                let w = word(n)
                if count[w.one] == nil { order.append(w.one) }
                count[w.one] = ((count[w.one]?.0 ?? 0) + 1, w.many)
            }
            return order.map { let (k, many) = count[$0]!; return k == 1 ? $0 : "\(k) \(many)" }.joined(separator: ", ")
        }
        let cable = g.children.first { $0.kind == .cable }
        guard let src = cable?.children.first ?? g.children.first(where: { $0.kind == .source }) else {
            return "\(g.title): \(list(g.children))."
        }
        let what = word(src).one
        var out = cable == nil ? "\(g.title): \(what)." : L("\(g.title): cable to \(what).")
        if src.feeds { out += " " + L("It charges the Mac.") }
        let on = list(src.children)
        if !on.isEmpty { out += " " + L("Connected to it: \(on).") }
        return out
    }

    /// Gewoon woord (enkel, meervoud) voor een regel, op soort en icoon.
    static func word(_ n: TNode) -> (one: String, many: String) {
        if n.kind == .display { return (L("monitor"), L("monitors")) }
        if n.usb?.ether != nil { return (L("internet cable"), L("internet cables")) }
        switch n.icon {
        case "display": return (L("monitor"), L("monitors"))
        case "network": return (L("internet cable"), L("internet cables"))
        case "keyboard": return (L("keyboard"), L("keyboards"))
        case "computermouse": return (L("mouse"), L("mice"))
        case "rectangle.and.hand.point.up.left": return (L("trackpad"), L("trackpads"))
        case "hifispeaker": return (L("speaker or sound card"), L("speakers or sound cards"))
        case "headphones", "headset": return (L("headset"), L("headsets"))
        case "sdcard": return (L("card reader"), L("card readers"))
        case "externaldrive": return (L("external drive"), L("external drives"))
        case "web.camera": return (L("webcam"), L("webcams"))
        case "iphone": return (L("phone"), L("phones"))
        case "dock.rectangle": return n.title == L("Hub") ? (L("hub"), L("hubs")) : (L("dock"), L("docks"))
        case "powerplug.fill": return (L("charger"), L("chargers"))
        case "bolt.horizontal.fill": return (L("Thunderbolt device"), L("Thunderbolt devices"))
        default: return (L("USB device"), L("USB devices"))
        }
    }

    static func describeSelfTest() {
        var dock = TNode(id: "src", kind: .source, icon: "dock.rectangle", title: "Dock", main: LinkLoad(now: 90, max: nil, power: true), feeds: true)
        var hub = TNode(id: "h", kind: .hub, icon: "", title: "Hub")
        hub.children = [TNode(id: "k", kind: .device, icon: "keyboard", title: "Logi K120"), TNode(id: "b", kind: .device, icon: "info.circle", title: "Billboard", dim: true),
                        TNode(id: "e", kind: .device, icon: "network", title: "AX88179")]
        var dl = TNode(id: "dl", kind: .device, icon: "cable.connector.horizontal", title: "DisplayLink")
        dl.children = [TNode(id: "d", kind: .display, icon: "", title: "LG"), TNode(id: "d2", kind: .display, icon: "", title: "AOC")]
        dock.children = [dl, hub]
        var cable = TNode(id: "c", kind: .cable, icon: "", title: "Cable"); cable.children = [dock]
        var port = TNode(id: "p", kind: .port, icon: "", title: "USB-C"); port.children = [cable]
        precondition(describe(port) == "USB-C: cable to dock. It charges the Mac. Connected to it: 2 monitors, keyboard, internet cable.", "docked tekst \(describe(port))")
        // Tweede lader die de Mac niet voedt; poort met vocht en niets erin; schijf op USB 2-snelheid achter een hub
        func sum(_ p: PortInfo, _ roots: [USBDev] = [], now: PowerNow? = nil) -> PortSum { PortSum(port: p, roots: roots, tb: [], tbLink: nil, notes: Ports.notes(p, roots: roots, tb: nil), now: now) }
        let ch = Charger(options: [PDO(mV: 20000, mA: 3000, mW: 60000)], winning: PDO(mV: 20000, mA: 3000, mW: 60000))
        let two = build([sum(PortInfo(id: "a", kind: "USB-C", number: 1, connected: true, charger: ch)),
                         sum(PortInfo(id: "b", kind: "MagSafe 3", connected: true, charger: ch), now: PowerNow(external: true))], internals: false).map(describe)
        precondition(two == ["USB-C port 1: cable to charger.", "MagSafe 3: charger. It charges the Mac."], "twee laders \(two)")
        let wet = build([sum(PortInfo(id: "w", kind: "USB-C", number: 2, liquid: true)), sum(PortInfo(id: "e", kind: "USB-C", number: 3))], internals: false)
        precondition(wet.count == 1 && wet[0].warn?.hasPrefix("Liquid") == true && wet[0].children.isEmpty, "vocht in lege poort")
        let disks = [0x210, 0x200].enumerated().map { USBDev(id: UInt64($0 + 1), bps: 480e6, disk: true, bcd: $1) }
        let behind = build([sum(PortInfo(id: "h", kind: "USB-C", number: 1, connected: true), [USBDev(id: 9, bps: 5e9, hub: true, children: disks)])], internals: false)
        precondition(find("usb:1", in: behind)?.info?.hasPrefix("Runs at USB 2 speed.") == true && find("usb:2", in: behind).map { $0.info == nil && $0.warn == nil } == true, "schijf op USB 2")
    }

    static func find(_ id: String, in nodes: [TNode]) -> TNode? {
        for n in nodes { if n.id == id { return n }; if let f = find(id, in: n.children) { return f } }
        return nil
    }
}

/// "10 / 40 Gbit/s", "480 Mbit/s of 10 Gbit/s", "max 100 W" of alleen "5 Gbit/s"; oranje met pijltje als het trager loopt dan kan.
private struct LoadView: View {
    let m: LinkLoad
    var size: CGFloat = 16
    @Environment(\.theme) private var theme
    var body: some View {
        let f: (Double) -> (String, String) = { x in m.unit.map { (trim(x), $0) } ?? (m.power ? (trim(x), "W") : speedParts(x)) }
        let small = theme.label(max(size * 0.5, 9))
        HStack(alignment: .firstTextBaseline, spacing: 3) {
            if let i = m.icon { Image(systemName: i).font(.system(size: size * 0.7)).foregroundStyle(m.slow ? theme.level(.warn) : theme.onRow(true)) }
            if let n = m.now {
                Text(f(n).0).font(theme.number(size)).foregroundStyle(m.slow ? theme.level(.warn) : theme.onRow())
                if let x = m.max {
                    let a = f(n), b = f(x)
                    Text(a.1 == b.1 ? "/ \(b.0) \(b.1)" : "\(a.1) of \(b.0) \(b.1)").font(small).foregroundStyle(theme.onRow(true))
                } else {
                    Text(f(n).1).font(small).foregroundStyle(theme.onRow(true))
                }
            } else if let x = m.max {
                Text("max").font(small).foregroundStyle(theme.onRow(true))
                Text(f(x).0).font(theme.number(size)).foregroundStyle(theme.onRow())
                Text(f(x).1).font(small).foregroundStyle(theme.onRow(true))
            }
            if m.slow && m.icon == nil { Image(systemName: "arrow.down.circle.fill").font(.system(size: size * 0.55)).foregroundStyle(theme.level(.warn)) }
        }
        .lineLimit(1)
    }
}

/// Details van de aangeklikte regel.
private struct NodeDetails: View {
    let node: TNode, sums: [PortSum]
    @Environment(\.theme) private var theme
    var body: some View {
        let p = node.portID.flatMap { id in sums.first { $0.id == id } }
        VStack(alignment: .leading, spacing: 8) {
            if let d = node.display { DisplayCard(d: d, sum: p) }
            else if let d = node.usb { DeviceCard(dev: d) }
            else if !node.pairs.isEmpty {
                Label(node.title, systemImage: node.icon).font(theme.label(14).weight(.semibold))
                if let m = node.main { LoadView(m: m, size: 22) }
                if let w = node.warn { NoteBox(note: PortNote(text: w, level: .warn)) }
                VStack(alignment: .leading, spacing: 3) { ForEach(node.pairs, id: \.self) { PortFact($0.key, $0.value) } }
                if !node.raw.isEmpty { Disclosure(title: L("All values")) { RawList(lines: node.raw) } }
            }
            else if let p {
                Label(node.kind == .cable ? L("Cable in \(p.port.title)") : node.title, systemImage: node.icon)
                    .font(theme.label(13).weight(.semibold))
                PortDetails(sum: p, topics: node.kind == .cable ? [.cable] : node.kind == .port ? [.port] : [.power, .data])
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Breed: lijst links (niet breder dan nodig), details rechts. Smal: details onder de aangeklikte regel.
private struct DockedList: View {
    let groups: [TNode], empty: [PortSum]
    var emptyExtra: [String] = []   // lege aansluitingen die geen USB-C/MagSafe zijn (koptelefoon)
    let sums: [PortSum]
    var wireless: [TNode] = [], paired: [TNode] = []
    @State private var sel: String?
    @Environment(\.theme) private var theme
    var body: some View {
        let picked = sel.flatMap { PortTree.find($0, in: groups + wireless + paired) }
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 16) {
                list(inline: false).frame(maxWidth: 560)
                Group {
                    if let picked { NodeDetails(node: picked, sums: sums) }
                    else { Text("Click a row for its details.").font(theme.label(11)).foregroundStyle(theme.onRow(true)) }
                }
                .frame(maxWidth: .infinity, alignment: .leading).clipped().themedRow(theme)
            }
            .frame(minWidth: 900)
            list(inline: true).frame(maxWidth: 600, alignment: .leading)   // getallen niet ver van de namen
        }
    }

    private func list(inline: Bool) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(Array(groups.enumerated()), id: \.element.id) { i, g in
                PortGroupList(root: g, sums: sums, sel: $sel, inline: inline).themedRow(theme, index: i)
            }
            if !empty.isEmpty || !emptyExtra.isEmpty {
                Label((empty.map(\.port.title) + emptyExtra).joined(separator: " · ") + L(" · empty"), systemImage: "circle.dashed")
                    .font(theme.label(11)).foregroundStyle(theme.onRow(true).opacity(0.75)).padding(.leading, 4)
            }
            // Draadloos: hotspot/modem en Bluetooth; gekoppelde maar niet verbonden apparaten ingeklapt
            if !wireless.isEmpty || !paired.isEmpty {
                Label("WIRELESS", systemImage: "wave.3.right").font(theme.label(10)).foregroundStyle(theme.onRow(true)).padding(.top, 4)
                ForEach(Array(wireless.enumerated()), id: \.element.id) { i, g in
                    PortGroupList(root: g, sums: sums, sel: $sel, inline: inline).themedRow(theme, index: groups.count + i)
                }
                if !paired.isEmpty {
                    Disclosure(title: L("Bluetooth · paired, not connected"), count: paired.count) {
                        ForEach(paired) { PortGroupList(root: $0, sums: sums, sel: $sel, inline: inline) }
                    }
                    .padding(.leading, 4)
                }
                BLENearbyView().padding(.leading, 4)
            }
        }
    }
}

/// Eén poort met wat eraan hangt, met verbindingslijnen zoals in Finder.
private struct PortGroupList: View {
    let root: TNode, sums: [PortSum]
    @Binding var sel: String?
    let inline: Bool
    @Environment(\.theme) private var theme

    private struct Row { let node: TNode, last: [Bool] }   // last: per niveau of die regel de laatste is

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(rows, id: \.node.id) { row($0) }
        }
    }

    private var rows: [Row] {
        var out: [Row] = []
        func walk(_ n: TNode, _ last: [Bool]) {
            out.append(Row(node: n, last: last))
            for (i, c) in n.children.enumerated() { walk(c, last + [i == n.children.count - 1]) }
        }
        walk(root, [])
        return out
    }

    private func row(_ r: Row) -> some View {
        let n = r.node, on = sel == n.id
        return HStack(alignment: .top, spacing: 0) {
            ForEach(Array(r.last.enumerated()), id: \.offset) { i, isLast in
                Connector(kind: i == r.last.count - 1 ? (isLast ? .elbow : .tee) : (isLast ? .none : .pass))
                    .stroke(theme.onRow(true).opacity(0.4), lineWidth: 1.5)
                    .frame(width: 16).frame(maxHeight: .infinity)
            }
            VStack(alignment: .leading, spacing: 6) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .top, spacing: 7) {
                    Image(systemName: n.icon).font(.system(size: 11 * theme.scale)).foregroundStyle(theme.onRow(true)).frame(width: 16).padding(.top, 2)
                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 5) {
                            Text(n.title).font(theme.label(n.kind == .port ? 13 : 12).weight(.semibold)).lineLimit(1)
                                .foregroundStyle(theme.onRow(n.dim))
                            if let i = n.info {
                                Image(systemName: "info.circle").font(.system(size: 10 * theme.scale)).foregroundStyle(theme.onRow(true)).help(i)
                            }
                        }
                        if !n.facts.isEmpty {
                            Text(n.facts.prefix(4).joined(separator: " · ")).font(theme.label(10)).foregroundStyle(theme.onRow(true)).lineLimit(1)
                        }
                    }
                    Spacer(minLength: 6)
                    if let m = n.main { LoadView(m: m, size: n.kind == .port ? 16 : 14).fixedSize() }
                }
                if let w = n.warn {
                    Label(w, systemImage: "exclamationmark.triangle.fill").font(theme.label(10)).foregroundStyle(theme.level(.warn))
                        .fixedSize(horizontal: false, vertical: true).padding(.leading, 23)
                }
            }
            .padding(.vertical, 5).padding(.horizontal, 6)
            .background(on ? theme.accent.opacity(0.12) : .clear, in: .rect(cornerRadius: 7))
            .contentShape(.rect)
            .onTapGesture { withAnimation(.snappy(duration: 0.2)) { sel = on ? nil : n.id } }
            // Smal venster: details onder de regel, binnen dezelfde lijnen
            if on && inline { NodeDetails(node: n, sums: sums).padding(.leading, 29).padding(.bottom, 8).transition(.opacity) }
            }
            .clipped()   // dichtklappen: details verdwijnen achter de rand in plaats van door de regels eronder te schuiven
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// Verbindingslijn in een kolom van 16 pt: ├ (tee), └ (elbow), │ (pass) of niets.
private struct Connector: Shape {
    enum Kind { case tee, elbow, pass, none }
    let kind: Kind
    var y: CGFloat = 15   // hoogte van de naamregel
    func path(in r: CGRect) -> Path {
        var p = Path()
        let x = r.midX - 2
        switch kind {
        case .none: break
        case .pass: p.move(to: CGPoint(x: x, y: r.minY)); p.addLine(to: CGPoint(x: x, y: r.maxY))
        case .tee, .elbow:
            p.move(to: CGPoint(x: x, y: r.minY)); p.addLine(to: CGPoint(x: x, y: kind == .tee ? r.maxY : r.minY + y - 4))
            if kind == .elbow { p.addQuadCurve(to: CGPoint(x: x + 4, y: r.minY + y), control: CGPoint(x: x, y: r.minY + y)) }
            else { p.move(to: CGPoint(x: x, y: r.minY + y)) }
            p.addLine(to: CGPoint(x: r.maxX + 2, y: r.minY + y))
        }
        return p
    }
}

// MARK: - Samenvatting per poort (gedeeld door kop en lijst)

struct PortSum: Identifiable {
    let port: PortInfo, roots: [USBDev], tb: [TBDev], tbLink: TBLink?, notes: [PortNote], now: PowerNow?
    var id: String { port.id }

    static func all(_ s: PortsSnapshot) -> [PortSum] {
        let live = Ports.livePort(s.ports, s.power)
        return s.ports.map { p in
            let roots = s.usb.filter { p.usbRoots.contains($0.id) }
            let sock = String(p.number)
            let tb = p.isMagSafe ? [] : s.tb.filter { $0.socket == sock }
            let link = p.isMagSafe || !p.links.contains(where: { $0.type == "CIO" }) ? nil
                : s.tbLinks.filter { $0.socket == sock }.max { $0.width < $1.width }
            return PortSum(port: p, roots: roots, tb: tb, tbLink: link, notes: Ports.notes(p, roots: roots, tb: link), now: p.id == live ? s.power : nil)
        }
    }

    var devices: [USBDev] { Ports.devices(roots).filter { !$0.billboard } }
    var deviceCount: Int { devices.count + tb.count }
    /// Ernstigste oordeel over deze onderwerpen (leeg = alle).
    func level(_ topics: PortNote.Topic...) -> PortNote.Level? {
        let ls = notes.filter { topics.isEmpty || topics.contains($0.topic) }.map(\.level)
        return ls.contains(.warn) ? .warn : ls.contains(.info) ? .info : ls.isEmpty ? nil : .good
    }
    var status: (text: String, level: PortNote.Level)? {
        guard port.connected else { return nil }
        if let w = notes.first(where: { $0.level == .warn }) { return (L("Check \(w.topic.noun)"), .warn) }
        return (L("Good"), .good)
    }
    var short: String { port.isMagSafe ? "MagSafe" : L("Port \(port.number)") }
    var chargerW: Double? { port.charger?.winning?.watts }
    var nowW: Double? { now?.mW.flatMap { $0 > 0 ? Double($0) / 1000 : nil } }
    var dataBps: Double? {
        if let g = tbLink?.gbps { return Double(g) * 1e9 }
        if let b = roots.compactMap(\.bps).max() { return b }
        for l in port.links where l.type != "DisplayPort" {   // anders wat de poort meldt ("10 Gbps")
            if let r = l.rate, let v = Double(r.prefix { $0.isNumber || $0 == "." }) { return v * (r.contains("G") ? 1e9 : 1e6) }
        }
        return nil
    }
    var dataName: String {
        let t = Set(port.links.map(\.type))
        if t.contains("CIO") { return "Thunderbolt / USB4" }
        if t.contains("USB3") { return (dataBps ?? 0) >= 15e9 ? "USB 3.2 Gen 2×2" : (dataBps ?? 0) >= 6e9 ? "USB 3.2 Gen 2" : "USB 3.2 Gen 1" }
        if t.contains("USB2") { return "USB 2" }
        return t.contains("DisplayPort") ? L("Video only") : L("Power only")
    }
    /// Wat erin zit, in één of twee woorden, met icoon.
    var what: (name: String, icon: String) {
        if let t = tb.first { return (t.name, "bolt.horizontal.fill") }
        if roots.contains(where: \.hub) { return (port.charger != nil ? L("Dock") : L("Hub"), "dock.rectangle") }
        if let r = roots.first { return (r.name, deviceIcon(r)) }
        if port.links.contains(where: { $0.type == "DisplayPort" }) { return (L("Display"), "display") }
        if port.charger != nil { return (port.isMagSafe ? L("MagSafe charger") : L("Charger"), "powerplug.fill") }
        return (port.partnerKind?.capitalized ?? L("Device"), "cable.connector.horizontal")
    }
    var cableW: Int? { port.cable?.watts }
    /// Wat de kabel aankan: volgens zijn e-marker, anders 60 W of wat er al over is afgesproken.
    var cableMaxW: Int { cableW ?? max(60, Int((chargerW ?? 0).rounded())) }
    /// E-marker, of de gemeten Thunderbolt-snelheid als die hoger is.
    var cableBps: Double? {
        port.cable?.speed.map { max(Ports.cableMax($0, thunderbolt: tbLink != nil), Double(tbLink?.gbps ?? 0) * 1e9) }
    }
    var cableKind: String {
        guard let c = port.cable else { return L("no e-marker") }
        return port.optical ? L("optical") : (c.active || port.activeCable) ? L("active") : L("passive")
    }
}

extension PortNote.Topic {
    var noun: String {
        switch self { case .port: L("port"); case .power: L("charger"); case .cable: L("cable"); case .data: L("speed"); case .devices: L("devices") }
    }
}

/// Icoon bij een USB-apparaat, op naam (grof, alleen voor de herkenbaarheid).
func deviceIcon(_ d: USBDev) -> String {
    let n = d.name.lowercased()
    if d.hub { return "point.3.filled.connected.trianglepath.dotted" }
    if d.billboard { return "info.circle" }
    for (k, i) in [("keyboard", "keyboard"), ("mouse", "computermouse"), ("trackpad", "rectangle.and.hand.point.up.left"),
                   ("ethernet", "network"), ("lan", "network"), ("audio", "hifispeaker"), ("headset", "headphones"),
                   ("card", "sdcard"), ("reader", "sdcard"), ("ssd", "externaldrive"), ("disk", "externaldrive"), ("drive", "externaldrive"),
                   ("camera", "web.camera"), ("display", "display"), ("hdmi", "display"), ("phone", "iphone")] where n.contains(k) { return i }
    return "cable.connector.horizontal"
}

/// "10 Gbit/s" als getal + eenheid; of in bytes ("1.3 GB/s") met Instellingen › Docked › Link speed.
func speedParts(_ bps: Double) -> (String, String) {
    if UserDefaults.standard.bool(forKey: "dockedBytes") { let b = bps / 8; return b >= 1e9 ? (trim(b / 1e9), "GB/s") : (trim(b / 1e6), "MB/s") }
    return bps >= 1e9 ? (trim(bps / 1e9), "Gbit/s") : (trim(bps / 1e6), "Mbit/s")
}

extension Theme {
    func level(_ l: PortNote.Level?) -> Color {
        if rowStyle == .blocks { return .white }
        switch l { case .warn: return warn; case .info: return accent; case .good: return good; case nil: return onRow(true) }
    }
    /// Zachte vlakvulling voor tegels en knopen.
    var tile: Color { rowStyle == .blocks ? .white.opacity(0.14) : onRow().opacity(0.06) }
}

// MARK: - Bouwstenen

/// Groot getal met kleine eenheid: "90" "W".
private struct BigNum: View {
    let value: String, unit: String
    var size: CGFloat = 26
    @Environment(\.theme) private var theme
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 3) {
            Text(value).font(theme.number(size)).foregroundStyle(theme.onRow())
            if !unit.isEmpty { Text(unit).font(theme.label(size * 0.42)).foregroundStyle(theme.onRow(true)) }
        }
        .lineLimit(1).minimumScaleFactor(0.6)
    }
}

private struct Badge: View {
    let level: PortNote.Level?
    @Environment(\.theme) private var theme
    var body: some View {
        if let l = level, l != .good {
            Image(systemName: l == .warn ? "exclamationmark.triangle.fill" : "info.circle.fill")
                .font(.system(size: 10 * theme.scale)).foregroundStyle(theme.level(l))
        }
    }
}

/// Inklapbaar blok met een chevron.
private struct Disclosure<Content: View>: View {
    let title: String
    var count: Int? = nil
    @ViewBuilder let content: Content
    @State private var open = false
    @Environment(\.theme) private var theme
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { withAnimation(.snappy(duration: 0.25)) { open.toggle() } } label: {
                HStack(spacing: 5) {
                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold)).rotationEffect(.degrees(open ? 90 : 0))
                    Text(title)
                    if let count { Text("\(count)").font(theme.number(10)).foregroundStyle(theme.onRow(true)) }
                    Spacer(minLength: 0)
                }
                .font(theme.label(11)).foregroundStyle(theme.onRow(true)).contentShape(.rect)
            }
            .buttonStyle(.plain)
            if open { content.transition(.opacity) }
        }
        .clipped()
    }
}

// MARK: - Bluetooth in de buurt (alleen na een klik)

/// Luistert 8 s naar Bluetooth LE-uitzendingen in de buurt: hoeveel apparaten, hoe dichtbij, en een naam als ze die zelf uitzenden.
/// De manager pas maken bij de klik, want dan vraagt macOS één keer om Bluetooth-toestemming. Niets wordt opgeslagen.
@MainActor
final class BLENearby: NSObject, ObservableObject, CBCentralManagerDelegate {
    struct Seen: Identifiable { let id: UUID; var name: String?; var rssi: Int }
    @Published private(set) var seen: [Seen]?
    @Published private(set) var busy = false
    @Published private(set) var denied = false
    @Published private(set) var off = false   // Bluetooth staat uit (of ontbreekt): dan is er niet geluisterd
    private var central: CBCentralManager?
    private var found: [UUID: Seen] = [:]

    func scan() {
        guard !busy else { return }
        busy = true; found = [:]
        guard let central else { central = CBCentralManager(delegate: self, queue: .main); return }   // start volgt in didUpdateState
        if central.state == .poweredOn { start(central) } else { centralManagerDidUpdateState(central) ; busy = false }
    }

    private func start(_ c: CBCentralManager) {
        c.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in
            guard let self, self.busy, c.state == .poweredOn else { return }   // Bluetooth ging tussendoor uit
            c.stopScan()
            self.seen = self.found.values.sorted { $0.rssi > $1.rssi }
            self.busy = false
        }
    }

    nonisolated func centralManagerDidUpdateState(_ c: CBCentralManager) {
        MainActor.assumeIsolated {
            switch c.state {
            case .poweredOn: off = false; denied = false; if busy { start(c) }
            case .unauthorized: denied = true; busy = false
            case .poweredOff, .unsupported: off = true; busy = false; seen = nil
            default: break
            }
        }
    }

    nonisolated func centralManager(_ c: CBCentralManager, didDiscover p: CBPeripheral, advertisementData a: [String: Any], rssi: NSNumber) {
        let r = rssi.intValue, name = (a[CBAdvertisementDataLocalNameKey] as? String) ?? p.name, id = p.identifier
        MainActor.assumeIsolated {
            guard r < 0, r > -100 else { return }   // 127 = onbekend
            var s = found[id] ?? Seen(id: id, rssi: r)
            s.rssi = max(s.rssi, r)
            if let name, !name.isEmpty { s.name = String(name.prefix(40)) }
            found[id] = s
        }
    }
}

/// Ingeklapte regel onder WIRELESS: "Bluetooth nearby", met een knop om te luisteren.
private struct BLENearbyView: View {
    @StateObject private var ble = BLENearby()
    @Environment(\.theme) private var theme

    var body: some View {
        Disclosure(title: L("Bluetooth · nearby"), count: ble.seen?.count) {
            VStack(alignment: .leading, spacing: 4) {
                if ble.denied {
                    Text("Fusebox may not use Bluetooth. Allow it under Privacy & Security › Bluetooth.").foregroundStyle(theme.warn)
                } else if ble.off {
                    Text("Bluetooth is off. Turn it on to listen.").foregroundStyle(theme.onRow())
                } else if let seen = ble.seen {
                    let close = seen.filter { $0.rssi >= -60 }.count
                    Text(seen.isEmpty ? "Nothing nearby is sending Bluetooth signals" : "\(seen.count) devices nearby, \(close) of them close (within a few metres)")
                        .foregroundStyle(theme.onRow())
                    ForEach(seen.prefix(12)) { d in
                        HStack(spacing: 6) {
                            SignalBars(rssi: d.rssi + 10, color: theme.onRow(true))   // BLE is zwakker dan Wi-Fi: iets ruimer schalen
                            Text(d.name ?? L("Unnamed device")).foregroundStyle(d.name == nil ? theme.onRow(true) : theme.onRow()).lineLimit(1)
                            Spacer(minLength: 4)
                            Text(verbatim: "\(d.rssi) dBm").font(theme.number(10)).foregroundStyle(theme.onRow(true))
                        }
                    }
                    if seen.count > 12 { Text("and \(seen.count - 12) more").foregroundStyle(theme.onRow(true)) }
                }
                HStack(spacing: 6) {
                    Button { ble.scan() } label: { NetPill(title: ble.seen == nil ? L("Listen") : L("Listen again"), icon: "antenna.radiowaves.left.and.right") }
                        .buttonStyle(.plain).disabled(ble.busy)
                        .help("Listens for 8 s to Bluetooth devices around you: phones, watches, headphones, trackers. Nothing is saved.")
                    if ble.busy { ProgressView().controlSize(.small) }
                }
                .padding(.top, 2)
            }
            .font(theme.label(11)).padding(.leading, 14)
        }
    }
}

/// Eén USB-apparaat: snelheid groot, de rest klein, ruwe waarden ingeklapt.
private struct DeviceCard: View {
    let dev: USBDev
    @Environment(\.theme) private var theme
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(dev.name, systemImage: deviceIcon(dev)).font(theme.label(14).weight(.semibold))
            if let b = dev.bps { let x = speedParts(b); BigNum(value: x.0, unit: x.1, size: 22) }
            Text([dev.maker, dev.bps.map(Ports.usbSpeedName), String(format: "ID %04X:%04X", dev.vid, dev.pid)]
                    .compactMap { $0 }.joined(separator: " · "))
                .font(theme.label(11)).foregroundStyle(theme.onRow(true)).fixedSize(horizontal: false, vertical: true)
            if let n = Ports.powerNote(dev) { NoteBox(note: n) }
            if let n = dev.ether?.note() { NoteBox(note: PortNote(text: n.text, level: n.serious ? .warn : .info)) }
            USBPowerFacts(dev: dev)
            if let e = dev.ether, e.linked || e.maxMbit != nil {
                PortGroup(L("Network cable"), icon: "network") {
                    PortFact(NetTerm.linkSpeed.title, e.linked ? e.activeMbit.map(EtherMedia.speed) ?? "–" : L("no cable connected"), help: NetTerm.linkSpeed.text)
                    if let top = e.maxMbit { PortFact(L("Maximum"), EtherMedia.speed(top), help: NetTerm.adapterMax.text) }
                    if e.linked, let d = e.duplex { PortFact(NetTerm.duplex.title, d, help: NetTerm.duplex.text) }
                }
            }
            Disclosure(title: L("All values")) { RawList(lines: dev.raw) }
        }
    }
}

/// USB-stroom van één apparaat of hub: toegewezen, wat het kan opnemen, wat de poort geeft. Niets als de Mac het niet meldt.
private struct USBPowerFacts: View {
    let dev: USBDev
    var body: some View {
        let shared = dev.hub ? Ports.budget(dev.children, supplyMA: dev.poolMA) : nil
        if dev.powerMA != nil || dev.canSinkMA != nil || dev.failedMA != nil || shared != nil {
            PortGroup(L("USB power"), icon: "bolt.fill") {
                if let a = dev.powerMA { PortFact(L("Allocated"), Ports.powerText(a), help: L("The power this device may draw from the port (USB runs at 5 V). Most devices use less than this.")) }
                if let c = dev.canSinkMA { PortFact(L("Can take"), Ports.powerText(c), help: L("The most this device can draw. Only Apple devices such as an iPhone or iPad report this. If it gets less, it charges slower.")) }
                if let f = dev.failedMA, f > 1 { PortFact(L("Asked for"), Ports.powerText(f), help: L("What the device asked for but did not get, because the port or hub couldn't supply it.")) }
                if let p = dev.portMA { PortFact(L("Port gives"), L("up to \(Ports.powerText(p))"), help: L("The most the port this device is plugged into can supply. A hub without its own power adapter has to share what it gets from the Mac.")) }
                if let b = shared { PortFact(L("Shared out"), b.text, help: L("What this hub has allocated to the devices plugged into it, and (if the hub reports it) how much it has to share.")) }
            }
        }
    }
}

/// Eén scherm: verversing groot, beeld en aansluiting eronder. Geen serienummers.
private struct DisplayCard: View {
    let d: DisplayInfo, sum: PortSum?
    @Environment(\.theme) private var theme
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(d.name, systemImage: "display").font(theme.label(14).weight(.semibold))
            if d.hz > 0 { BigNum(value: trim(d.hz), unit: "Hz", size: 22) }
            if let w = Displays.warning(d) { NoteBox(note: PortNote(text: w, level: .warn)) }
            if d.link == .displayLink { NoteBox(note: PortNote(text: Displays.displayLinkInfo, level: .info)) }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 14, alignment: .top)], alignment: .leading, spacing: 12) {
                PortGroup(L("Picture"), icon: "display") {
                    PortFact(L("Resolution"), Displays.res(d.w, d.h) + (d.maxW == 0 ? "" : (d.maxW, d.maxH) == (d.w, d.h) ? L(" (native)") : L(" (native \(Displays.res(d.maxW, d.maxH)))")))
                    if d.lw > 0 && (d.lw, d.lh) != (d.w, d.h) { PortFact(L("Looks like"), Displays.res(d.lw, d.lh),
                        help: L("The size macOS draws everything at. A smaller size here makes text and windows bigger; the display still uses all its pixels.")) }
                    if d.hz > 0 { PortFact(L("Refresh"), Displays.hz(d.hz) + (d.maxHz > d.hz + 1 ? L(" (can do \(Displays.hz(d.maxHz)))") : "")) }
                    PortFact(L("Scale"), d.scale >= 2 ? "\(trim(d.scale))× (Retina)" : L("1× (not Retina)"))
                    if let i = d.inches { PortFact(L("Size"), "\(trim(i))″ (\(Int(d.mmW)) × \(Int(d.mmH)) mm)") }
                    PortFact(L("HDR"), d.edr > 1 ? L("Up to \(trim(d.edr))× SDR brightness (EDR)") : L("No"))
                    if let b = d.bits { PortFact(L("Color"), L("\(b) bits per channel")) }
                }
                PortGroup(L("Connection"), icon: "cable.connector.horizontal") {
                    PortFact(L("Type"), Displays.linkText(d))
                    if let s = sum {
                        PortFact(L("Port"), s.port.title)
                        if d.link == .native { ForEach(s.port.links.filter { $0.type == "DisplayPort" }, id: \.self) { PortFact(L("Link"), Ports.linkText($0, tb: nil)) } }
                    }
                    PortFact(L("Role"), [d.main ? L("main display (menu bar)") : L("extended desktop"), d.mirrored ? L("mirrored") : nil].compactMap { $0 }.joined(separator: ", "))
                    if d.rotation != 0 { PortFact(L("Rotation"), "\(d.rotation)°") }
                    PortFact(L("IDs"), String(format: "vendor %04X · model %04X", d.vendor, d.model))
                }
            }
        }
    }
}

// MARK: - Details (gedeeld): oordelen, kabel, lader, verbinding, aansluiting, apparaten, ruwe waarden

private struct PortDetails: View {
    let sum: PortSum
    var topics: Set<PortNote.Topic> = [.port, .power, .cable, .data, .devices]
    var openRaw = false
    @Environment(\.theme) private var theme
    private var port: PortInfo { sum.port }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            let notes = sum.notes.filter { topics.contains($0.topic) }
            if !notes.isEmpty { VStack(alignment: .leading, spacing: 4) { ForEach(notes, id: \.self) { NoteBox(note: $0) } } }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 14, alignment: .top)], alignment: .leading, spacing: 12) {
                if topics.contains(.cable) && !port.isMagSafe && port.connected { cableSection }
                if topics.contains(.power) && (!port.sources.isEmpty || port.charger != nil) { chargerSection }
                if topics.contains(.data) && port.connected { linkSection }
                if topics.contains(.power) && (Ports.portBudget(sum.roots) != nil || sum.devices.contains { $0.powerMA != nil }) { usbPowerSection }
                if topics.contains(.port) { factsSection }
            }
            if topics.contains(.devices) && (!sum.roots.isEmpty || !sum.tb.isEmpty) {
                PortGroup(L("Devices behind this port"), icon: "point.3.connected.trianglepath.dotted") { DeviceTree(roots: sum.roots, tb: sum.tb) }
            }
            if topics.contains(.port) {
                Disclosure(title: L("All IOKit values")) {
                    ForEach(port.raw, id: \.self) { g in
                        Text(g.title).font(theme.label(10).weight(.semibold)).padding(.top, 4)
                        RawList(lines: g.lines)
                    }
                }
            }
        }
        .foregroundStyle(theme.onRow())
    }

    private var cableSection: some View {
        PortGroup(L("Cable"), icon: "cable.connector.horizontal") {
            if let c = port.cable {
                PortFact(L("Type"), port.optical ? L("Optical (active)") : (c.active || port.activeCable) ? L("Active (has electronics)") : L("Passive (no signal electronics)"))
                if let s = c.speed { PortFact(L("Data"), Ports.cableSpeedText(s)) }
                if let a = c.mA {
                    PortFact(L("Power"), "\(amp(a))" + (c.mV.map { L(" at up to \(volt($0))") } ?? "") + (c.watts.map { " ≈ \($0) W" } ?? "") + (c.epr ? " (EPR)" : ""))
                }
                if let l = c.latency, (1...8).contains(l) {
                    PortFact(L("Length"), l == 8 ? L("longer than about 7 m (from signal delay)") : L("about \(l) m (from signal delay)"))
                }
                PortFact(L("E-marker ID"), String(format: "%04X:%04X", c.vid, c.pid) + (c.pd.map { " · " + Ports.pdText($0) } ?? ""))
            } else {
                Text("No e-marker found. A plain USB-C cable carries up to 3 A (60 W); its data speed can't be read.")
                    .font(theme.label(11)).foregroundStyle(theme.onRow(true)).fixedSize(horizontal: false, vertical: true)
                if port.activeCable { PortFact(L("Type"), L("Active (has electronics)")) }
            }
        }
    }

    private var chargerSection: some View {
        PortGroup(port.isMagSafe ? L("MagSafe charger") : L("Charger"), icon: "bolt.fill") {
            if let c = port.charger, let w = c.winning {
                PortFact(L("Agreed"), "\(w.text) = \(trim(w.watts)) W")
                PortFact(L("Maximum"), "\(trim(c.maxW)) W")
                if let n = sum.now?.adapterName { PortFact(L("Reported as"), n) }
                if let p = sum.now, let t = Ports.nowText(p) { PortFact(L("Now"), t.replacingOccurrences(of: "Drawing ", with: "")) }
            }
            ForEach(Array(port.sources.enumerated()), id: \.offset) { _, src in
                if src.options.count > 1 || src.winning != nil {
                    Text(src.source == "USB-PD" ? L("Offered profiles") : src.source).font(theme.label(10)).foregroundStyle(theme.onRow(true)).padding(.top, 2)
                    ForEach(src.options, id: \.self) { o in
                        let on = o == src.winning
                        HStack(spacing: 6) {
                            Image(systemName: on ? "checkmark.circle.fill" : "circle").font(.system(size: 9))
                                .foregroundStyle(on ? theme.level(.good) : theme.onRow(true))
                            Text("\(volt(o.mV))  ·  \(amp(o.mA))  ·  \(trim(o.watts)) W").font(theme.number(11))
                            if on { Text("in use").font(theme.label(9)).foregroundStyle(theme.onRow(true)) }
                        }
                    }
                } else if let o = src.options.first {
                    PortFact(src.source == "TypeC" ? L("Type-C current") : src.source, "\(volt(o.mV)) · \(amp(o.mA)) (\(trim(o.watts)) W)")
                }
            }
        }
    }

    /// Wat de apparaten in deze poort samen aan stroom toegewezen kregen, en per apparaat.
    private var usbPowerSection: some View {
        PortGroup(L("USB power"), icon: "bolt.fill") {
            if let b = Ports.portBudget(sum.roots) {
                PortFact(L("Allocated"), b.text, help: L("What the Mac has allocated to what's plugged into this port, and the most the port can supply (USB runs at 5 V). Devices usually use less than their allocation."))
            }
            ForEach(sum.devices.filter { $0.powerMA != nil }) { d in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(d.name).foregroundStyle(theme.onRow(true)).lineLimit(1).truncationMode(.tail)
                    Spacer(minLength: 4)
                    Text(Ports.powerText(d.powerMA ?? 0)).foregroundStyle(theme.onRow()).lineLimit(1).layoutPriority(1)
                }
                .font(theme.label(11))
            }
        }
    }

    private var linkSection: some View {
        PortGroup(L("Measured by the Mac"), icon: "gauge.with.needle") {
            ForEach(port.links, id: \.self) { l in
                PortFact(Ports.transportName(l.type), Ports.linkText(l, tb: sum.tbLink))
                if let p = l.product { PortFact(L("  Device"), [p, l.maker].compactMap { $0 }.joined(separator: " · ")) }
                if let r = l.role { PortFact(L("  Mac is"), r.lowercased()) }
            }
            if port.links.isEmpty { PortFact(L("Data"), L("No data link (power only or not set up)")) }
            if let k = port.partnerKind { PortFact(L("Device type"), k + (port.partnerModal ? L(" (can switch modes)") : "")) }
            if let v = port.partnerVID { PortFact(L("Device ID"), String(format: "%04X", v) + (port.partnerPID.map { String(format: ":%04X", $0) } ?? "")) }
            if let pd = port.partnerPD { PortFact(L("Talks"), Ports.pdText(pd)) }
            if let s = port.links.first?.security { PortFact(L("Accessory"), s) }
        }
    }

    private var factsSection: some View {
        PortGroup(L("Connection"), icon: "info.circle") {
            if port.connected {
                PortFact(L("SuperSpeed"), port.superSpeed ? L("Yes") : L("No"))
                if !port.isMagSafe { PortFact(L("Cable"), port.optical ? L("Optical") : port.activeCable ? L("Active") : L("Passive")) }
                if port.orientation > 0 { PortFact(L("Plug side"), port.orientation == 1 ? L("A (normal)") : L("B (flipped)")) }
            }
            if let n = port.plugEvents { PortFact(L("Plug events"), "\(n)") }
            if let s = Ports.supportedText(port.supported) { PortFact(L("Can do"), String(s.dropFirst(9))) }
            if port.connected {
                PortFact(L("Active"), port.active.map(Ports.transportName).joined(separator: ", ").nonEmpty ?? "–")
            }
            if port.liquid { PortFact(L("Liquid"), L("Detected")) }
        }
    }
}

private extension String { var nonEmpty: String? { isEmpty ? nil : self } }

/// Groep met kopje (icoon + naam in kleine letters).
private struct PortGroup<Content: View>: View {
    let title: String, icon: String
    @ViewBuilder let content: Content
    @Environment(\.theme) private var theme
    init(_ title: String, icon: String, @ViewBuilder content: () -> Content) { self.title = title; self.icon = icon; self.content = content() }
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(title.uppercased(), systemImage: icon).font(theme.label(10)).foregroundStyle(theme.onRow(true))
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// "Naam   waarde", de waarde loopt door op de volgende regel als het smal wordt.
private struct PortFact: View {
    let key: String, value: String
    var help: String? = nil   // uitleg bij aanwijzen (stippellijn als hint, zoals TermLabel)
    @State private var hover = false
    @Environment(\.theme) private var theme
    init(_ key: String, _ value: String, help: String? = nil) { self.key = key; self.value = value; self.help = help }
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(key).underline(hover && help != nil, pattern: .dot, color: theme.onRow(true).opacity(0.7))
                .foregroundStyle(theme.onRow(true)).frame(width: 84, alignment: .leading)
                .onHover { hover = $0 }.help(help ?? "")
            Text(value).foregroundStyle(theme.onRow()).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        }
        .font(theme.label(11))
    }
}

/// Oordeel: groen (in orde), oranje (let op) of accent (weetje).
private struct NoteBox: View {
    let note: PortNote
    @Environment(\.theme) private var theme
    var body: some View {
        let c = theme.level(note.level)
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: note.level == .good ? "checkmark.seal.fill" : note.level == .warn ? "exclamationmark.triangle.fill" : "info.circle.fill")
                .foregroundStyle(c)
            Text(note.text).foregroundStyle(theme.onRow()).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .font(theme.label(11))
        .padding(.horizontal, 8).padding(.vertical, 5)
        .background(c.opacity(0.14), in: .rect(cornerRadius: 7))
    }
}

/// Ruwe sleutel/waarde-regels, selecteerbaar.
private struct RawList: View {
    let lines: [RawLine]
    @Environment(\.theme) private var theme
    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            ForEach(lines, id: \.self) { l in
                Text("\(Text(l.key).foregroundStyle(theme.onRow(true)))  \(Text(l.value).foregroundStyle(theme.onRow()))")
                    .font(.system(size: 10 * theme.scale, design: .monospaced))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .textSelection(.enabled)
    }
}

/// USB-boom (hubs in-/uitklapbaar, per apparaat snelheid; klik = alle waarden) plus Thunderbolt-apparaten.
private struct DeviceTree: View {
    let roots: [USBDev], tb: [TBDev]
    @State private var collapsed: Set<UInt64> = []
    @State private var open: Set<UInt64> = []
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(rows, id: \.dev.id) { USBRow(dev: $0.dev, depth: $0.depth, hubs: $0.hubs, collapsed: $collapsed, open: $open) }
            ForEach(tb) { TBRow(dev: $0, open: $open) }
        }
    }
    private var rows: [(dev: USBDev, depth: Int, hubs: Int)] {
        var out: [(USBDev, Int, Int)] = []
        func walk(_ d: USBDev, _ depth: Int, _ hubs: Int) {
            out.append((d, depth, hubs))
            guard !collapsed.contains(d.id) else { return }
            for c in d.children { walk(c, depth + 1, hubs + (d.hub ? 1 : 0)) }
        }
        roots.forEach { walk($0, 0, 0) }
        return out
    }
}

private struct USBRow: View {
    let dev: USBDev, depth: Int, hubs: Int
    @Binding var collapsed: Set<UInt64>
    @Binding var open: Set<UInt64>
    @Environment(\.theme) private var theme
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .top, spacing: 6) {
                if dev.hub && !dev.children.isEmpty {
                    Button { withAnimation(.snappy(duration: 0.2)) { toggle(&collapsed, dev.id) } } label: {
                        Image(systemName: "chevron.right").font(.system(size: 8, weight: .bold))
                            .rotationEffect(.degrees(collapsed.contains(dev.id) ? 0 : 90)).frame(width: 12, height: 14).contentShape(.rect)
                    }
                    .buttonStyle(.plain).help(collapsed.contains(dev.id) ? "Show devices on this hub" : "Hide devices on this hub")
                } else {
                    Color.clear.frame(width: 12, height: 1)
                }
                Image(systemName: deviceIcon(dev)).font(.system(size: 11)).frame(width: 16).foregroundStyle(theme.onRow(true))
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Text(dev.name).font(theme.label(12)).lineLimit(1).truncationMode(.tail)
                        Spacer(minLength: 4)
                        if let b = dev.bps { Text(speedParts(b).0 + " " + speedParts(b).1).font(theme.number(11)) }
                    }
                    Text(detail).font(theme.label(10)).foregroundStyle(theme.onRow(true)).fixedSize(horizontal: false, vertical: true)
                }
            }
            .contentShape(.rect)
            .onTapGesture { withAnimation(.snappy(duration: 0.2)) { toggle(&open, dev.id) } }
            .help("Click for all values")
            if open.contains(dev.id) { RawList(lines: dev.raw).padding(.leading, 34).transition(.opacity) }
        }
        .clipped()
        .padding(.leading, CGFloat(min(depth, 6)) * 14)
    }
    private var detail: String {
        var parts = [dev.maker]
        if let b = dev.bps { parts.append(Ports.usbSpeedName(b)) }
        if dev.hub { parts.append(dev.children.count == 1 ? L("1 device on it") : L("\(dev.children.count) devices on it")) }
        if hubs > 0 { parts.append(hubs == 1 ? L("via 1 hub") : L("via \(hubs) hubs")) }
        if let p = dev.powerMA { parts.append(Ports.powerText(p)) }
        if dev.billboard { parts.append(L("billboard (mode info)")) }
        parts.append(String(format: "ID %04X:%04X", dev.vid, dev.pid))
        return parts.joined(separator: " · ")
    }
}

private struct TBRow: View {
    let dev: TBDev
    @Binding var open: Set<UInt64>
    @Environment(\.theme) private var theme
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Image(systemName: "bolt.horizontal.fill").font(.system(size: 11)).frame(width: 16).foregroundStyle(theme.onRow(true))
                Text(dev.name).font(theme.label(12)).lineLimit(1)
                Text([dev.vendor, "Thunderbolt", dev.depth > 1 ? (dev.depth == 2 ? L("1 device in between") : L("\(dev.depth - 1) devices in between")) : nil]
                        .compactMap { $0?.nonEmpty }.joined(separator: " · "))
                    .font(theme.label(10)).foregroundStyle(theme.onRow(true)).lineLimit(1)
                Spacer(minLength: 0)
            }
            .contentShape(.rect)
            .onTapGesture { withAnimation(.snappy(duration: 0.2)) { toggle(&open, dev.id) } }
            if open.contains(dev.id) { RawList(lines: dev.raw).padding(.leading, 22).transition(.opacity) }
        }
        .clipped()
    }
}

private func toggle(_ s: inout Set<UInt64>, _ id: UInt64) { if s.contains(id) { s.remove(id) } else { s.insert(id) } }
