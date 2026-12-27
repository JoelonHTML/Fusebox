import SwiftUI
#if os(macOS)
import CoreWLAN
import SystemConfiguration
#endif
import Darwin
import Network
import os
import UniformTypeIdentifiers

// MARK: - Internet: verbinding, Wi-Fi, kwaliteit (pings), live grafiek, snelheidstest, publiek IP
//
// Draait alleen zolang het Netwerk-tabblad open is. Pings gaan naar de router en `pingHost` ("" = internetdeel uit).
// Cloudflare (snelheidstest, publiek IP) alleen na een klik.

struct NetConnection {
    let iface: String, kind: String
    let ipv4: String?, ipv6: [String], router: UInt32?, dns: [String], ipv6Internet: Bool
    var vpn = false   // VPN aan: als hoofdroute (kind "VPN") of naast Wi-Fi/kabel (alleen sommige verkeer)
    var name: String? = nil       // naam van macOS, bv. "USB 10/100/1000 LAN" of "Thunderbolt Ethernet"
    var linkMbit: Double? = nil   // kabelsnelheid naar switch/router (mediawoord, anders if_data), nil = onbekend

    #if os(macOS)   // iPhone-versie: ios/Fusebox/Platform.swift
    var media: EtherMedia? = nil  // kabel: wat de adapter kan en wat er is afgesproken (nil op Wi-Fi/VPN)
    static func current() -> NetConnection? {
        let v4 = SCDynamicStoreCopyValue(nil, "State:/Network/Global/IPv4" as CFString) as? [String: Any]
        let v6 = SCDynamicStoreCopyValue(nil, "State:/Network/Global/IPv6" as CFString) as? [String: Any]
        let dns = SCDynamicStoreCopyValue(nil, "State:/Network/Global/DNS" as CFString) as? [String: Any]
        guard let iface = v4?["PrimaryInterface"] as? String ?? v6?["PrimaryInterface"] as? String else { return nil }
        var ipv4: String?, ipv6: [String] = [], baud: UInt32 = 0
        var list: UnsafeMutablePointer<ifaddrs>?
        if getifaddrs(&list) == 0 {
            var p = list
            while let a = p?.pointee {
                defer { p = a.ifa_next }
                guard String(cString: a.ifa_name) == iface, let sa = a.ifa_addr else { continue }
                if sa.pointee.sa_family == UInt8(AF_LINK), let d = a.ifa_data {
                    baud = d.assumingMemoryBound(to: if_data.self).pointee.ifi_baudrate
                } else if sa.pointee.sa_family == UInt8(AF_INET) {
                    ipv4 = sa.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { ipString(UInt32(bigEndian: $0.pointee.sin_addr.s_addr)) }
                } else if sa.pointee.sa_family == UInt8(AF_INET6) {
                    var addr = sa.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { $0.pointee.sin6_addr }
                    let first = withUnsafeBytes(of: &addr) { $0[0] }
                    guard first & 0xE0 == 0x20 else { continue }   // alleen wereldwijde adressen (2000::/3)
                    var buf = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
                    if inet_ntop(AF_INET6, &addr, &buf, socklen_t(buf.count)) != nil { ipv6.append(String(cString: buf)) }
                }
            }
            freeifaddrs(list)
        }
        let wifi = CWWiFiClient.shared().interfaceNames()?.contains(iface) == true
        // Diensten met een adres (VPN-apps melden hun utun hier, ook als Wi-Fi de hoofdroute blijft)
        let services = (SCDynamicStoreCopyKeyList(nil, "State:/Network/Service/.*/IPv4" as CFString) as? [String] ?? [])
            .compactMap { (SCDynamicStoreCopyValue(nil, $0 as CFString) as? [String: Any])?["InterfaceName"] as? String }
        let name = (SCNetworkInterfaceCopyAll() as? [SCNetworkInterface])?
            .first { SCNetworkInterfaceGetBSDName($0) as String? == iface }.flatMap { SCNetworkInterfaceGetLocalizedDisplayName($0) as String? }
        let media = !wifi && iface.hasPrefix("en") ? EtherMedia.read(iface)?.capped(name: name) : nil
        // if_data.ifi_baudrate is 32 bits (loopt over boven 4 Gbit/s): de afgesproken snelheid uit het mediawoord gaat voor
        let link = media?.activeMbit.map(Double.init) ?? (baud > 0 ? Double(baud) / 1e6 : nil)
        return NetConnection(iface: iface, kind: isVPN(iface) ? "VPN" : wifi ? "Wi-Fi" : iface.hasPrefix("en") ? "Ethernet" : iface,
                             ipv4: ipv4, ipv6: ipv6, router: (v4?["Router"] as? String).flatMap(parseIP),
                             dns: dns?["ServerAddresses"] as? [String] ?? [],
                             ipv6Internet: !ipv6.isEmpty && v6?["Router"] != nil, vpn: vpnOn(primary: iface, services: services),
                             name: name, linkMbit: wifi ? nil : link, media: media)
    }
    #endif

    /// Tunnel-interfaces van VPN's (WireGuard/IKEv2-apps: utun, oude IPsec: ipsec, L2TP/PPTP: ppp). macOS heeft zelf ook
    /// altijd een paar utun's (iCloud, Continuïteit), maar die hebben geen dienst met een adres: daarom alleen hoofdroute of dienst.
    static func isVPN(_ iface: String) -> Bool { ["utun", "ipsec", "ppp"].contains { iface.hasPrefix($0) } }
    static func vpnOn(primary: String, services: [String]) -> Bool { isVPN(primary) || services.contains(where: isVPN) }

    /// Nog dezelfde verbinding? (interface, adres, router, VPN)
    func isSame(_ o: NetConnection?) -> Bool { o.map { iface == $0.iface && ipv4 == $0.ipv4 && router == $0.router && vpn == $0.vpn } ?? false }

    static func selfTest() {
        precondition(isVPN("utun4") && isVPN("ipsec0") && isVPN("ppp0") && !isVPN("en0") && !isVPN("bridge0"), "vpn-interface")
        precondition(vpnOn(primary: "utun4", services: []) && vpnOn(primary: "en0", services: ["en0", "utun6"]), "vpn aan")
        precondition(!vpnOn(primary: "en0", services: ["en0", "en7"]), "geen vpn")
        print("vpn herkennen: ok")
    }
}

#if os(macOS)
/// Wat een netwerkadapter met kabel kan en wat er nu is afgesproken: dezelfde gegevens als `ifconfig -m <interface>`
/// (ioctl SIOCGIFMEDIA, gewone gebruiker, geen subprocess). Velden die de adapter niet meldt blijven nil.
struct EtherMedia: Hashable {
    var activeMbit: Int?          // afgesproken snelheid
    var maxMbit: Int?             // hoogste snelheid in de lijst "supported media"
    var halfDuplex = false, fullDuplex = false
    var linked = false            // kabel erin en verbinding actief

    /// Mediawoord (net/if_media.h) → Mbit/s. Alleen ethernet (bits 5–7 = IFM_ETHER) met een vaste snelheid;
    /// "autoselect", "none" en de uitgebreide (glasvezel/backplane-)soorten geven nil.
    static func mbit(_ word: Int32) -> Int? {
        guard word & 0xE0 == 0x20, word & 0x000F_0000 == 0 else { return nil }
        return [3: 10, 12: 10, 13: 10, 6: 100, 7: 100, 8: 100, 10: 100, 11: 1000, 14: 1000, 15: 1000, 16: 1000,
                18: 10_000, 19: 10_000, 20: 10_000, 21: 10_000, 22: 2500, 23: 5000][Int(word & 0x1F)]
    }

    /// `active` = ifm_active, `status` = ifm_status (IFM_AVALID | IFM_ACTIVE), `supported` = ifm_ulist.
    static func parse(active: Int32, status: Int32, supported: [Int32]) -> EtherMedia {
        EtherMedia(activeMbit: mbit(active), maxMbit: supported.compactMap(mbit).max(),
                   halfDuplex: active & 0x0020_0000 != 0, fullDuplex: active & 0x0010_0000 != 0, linked: status & 3 == 3)
    }

    static func read(_ iface: String) -> EtherMedia? {
        let fd = socket(AF_INET, SOCK_DGRAM, 0)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var req = ifmediareq()
        withUnsafeMutableBytes(of: &req.ifm_name) { buf in
            for (i, b) in iface.utf8.prefix(buf.count - 1).enumerated() { buf[i] = b }
        }
        let cmd: UInt = 0xC02C_6938   // SIOCGIFMEDIA = _IOWR('i', 56, struct ifmediareq): 44 bytes (#pragma pack(4))
        guard ioctl(fd, cmd, &req) == 0 else { return nil }
        var list = [Int32](repeating: 0, count: Int(min(max(req.ifm_count, 0), 256)))
        if !list.isEmpty {
            req.ifm_count = Int32(list.count)
            let ok = list.withUnsafeMutableBufferPointer { p -> Bool in req.ifm_ulist = p.baseAddress; return ioctl(fd, cmd, &req) == 0 }
            list = ok ? Array(list.prefix(Int(max(req.ifm_count, 0)))) : []
        }
        return parse(active: req.ifm_active, status: req.ifm_status, supported: list)
    }

    /// Het standaardstuurprogramma van macOS noemt bij elke USB-adapter alles t/m 10 Gbit/s. Staat in de naam wat hij kan
    /// ("USB 10/100/1G/2.5G LAN"), dan telt dat, als het niet onder de afgesproken snelheid ligt.
    func capped(name: String?) -> EtherMedia {
        guard let name, let top = maxMbit else { return self }
        let named = name.matches(of: #/(?:^|[^0-9.])(10|5|2\.5|1)\s?G/#).compactMap { Double($0.1).map { Int($0 * 1000) } }.max()
        guard let named, named < top, named >= activeMbit ?? 0 else { return self }
        var m = self; m.maxMbit = named; return m
    }

    /// "100 Mbit/s", "1 Gbit/s", "2.5 Gbit/s"
    static func speed(_ mbit: Int) -> String {
        mbit < 1000 ? "\(mbit) Mbit/s" : (mbit % 1000 == 0 ? "\(mbit / 1000)" : String(format: "%.1f", Double(mbit) / 1000)) + " Gbit/s"
    }

    /// Alleen als de adapter het meldt.
    var duplex: String? { halfDuplex ? L("Half duplex") : fullDuplex ? L("Full duplex") : nil }

    /// Loopt de kabel duidelijk onder wat de adapter kan? `serious` = waarschuwing (onder 1 Gbit/s of half duplex);
    /// 1 Gbit/s op een snellere adapter is gewoon (de meeste routers hebben 1 Gbit/s-poorten): alleen een weetje.
    func note(linkMbit: Double? = nil) -> (text: String, serious: Bool)? {
        guard linked else { return nil }
        if halfDuplex {
            return (L("Half duplex: your Mac and the router or switch can't send at the same time, so the link is slow. Usually a bad cable or a very old hub. Try another cable or port."), true)
        }
        guard let now = activeMbit ?? linkMbit.map({ Int($0) }), let top = maxMbit, now < top else { return nil }
        if now < 1000 {
            return (L("Runs at \(Self.speed(now)), but this adapter can do \(Self.speed(top)). Usually a damaged cable, a cable with only four wires, or a slower port on the router or switch. Try another cable first."), true)
        }
        return (L("Runs at \(Self.speed(now)); this adapter can do \(Self.speed(top)). The port on the router or switch is probably slower, which is normal."), false)
    }

    static func selfTest() {
        precondition(MemoryLayout<ifmediareq>.size == 44, "ifmediareq \(MemoryLayout<ifmediareq>.size)")
        let fdx: Int32 = 0x0010_0000, hdx: Int32 = 0x0020_0000, eth: Int32 = 0x20
        precondition(mbit(eth | 16) == 1000 && mbit(eth | 6) == 100 && mbit(eth | 3 | hdx) == 10 && mbit(eth | 22 | fdx) == 2500 && mbit(eth | 21) == 10_000, "snelheden")
        precondition(mbit(eth) == nil && mbit(eth | 2) == nil && mbit(0x80 | 6) == nil && mbit(eth | 6 | 0x10000) == nil, "autoselect, none, wifi, uitgebreid")
        // Gigabit-adapter (zoals `ifconfig -m` van een USB 10/100/1000-adapter), link op 100 Mbit/s full duplex
        let gig: [Int32] = [eth, eth | 3 | hdx, eth | 3 | fdx, eth | 6 | hdx, eth | 6 | fdx, eth | 16 | fdx, eth | 2]
        let slow = parse(active: eth | 6 | fdx, status: 3, supported: gig)
        precondition(slow.activeMbit == 100 && slow.maxMbit == 1000 && slow.linked && slow.duplex == "Full duplex", "100 op gigabit")
        let ten = EtherMedia(activeMbit: 1000, maxMbit: 10_000, linked: true)
        precondition(ten.capped(name: "USB 10/100/1G/2.5G LAN").maxMbit == 2500 && ten.capped(name: "Thunderbolt 10G Ethernet").maxMbit == 10_000
                     && ten.capped(name: "USB 10/100/1000 LAN").maxMbit == 10_000 && ten.capped(name: nil).maxMbit == 10_000, "snelheid uit de naam")
        precondition(slow.note()?.serious == true && slow.note()?.text.hasPrefix("Runs at 100 Mbit/s, but this adapter can do 1 Gbit/s.") == true, "kabelwaarschuwing")
        precondition(parse(active: eth | 16 | fdx, status: 3, supported: gig).note() == nil, "gigabit op gigabit: goed")
        let half = parse(active: eth | 16 | hdx, status: 3, supported: gig)
        precondition(half.duplex == "Half duplex" && half.note()?.serious == true && half.note()?.text.hasPrefix("Half duplex") == true, "half duplex")
        // 2,5 Gbit/s-adapter aan een gigabit-switch: gewoon, alleen een weetje
        let multi = parse(active: eth | 16 | fdx, status: 3, supported: gig + [eth | 22 | fdx])
        precondition(multi.note()?.serious == false && multi.note()?.text.hasPrefix("Runs at 1 Gbit/s; this adapter can do 2.5 Gbit/s.") == true, "2,5G aan 1G")
        // Geen link, of een adapter die niets meldt: geen oordeel, niets tonen
        precondition(parse(active: eth | 6 | fdx, status: 1, supported: gig).note() == nil && parse(active: eth, status: 3, supported: [eth]).note() == nil, "geen link / autoselect")
        precondition(parse(active: eth, status: 3, supported: gig).note(linkMbit: 100)?.serious == true, "snelheid uit if_data als het mediawoord niets zegt")
        precondition(speed(100) == "100 Mbit/s" && speed(1000) == "1 Gbit/s" && speed(2500) == "2.5 Gbit/s" && speed(10_000) == "10 Gbit/s", "snelheidstekst")
        // Echte interfaces op deze Mac: de ioctl moet werken zonder rechten, een onbekende naam geeft nil
        precondition(read("fusebox-nope0") == nil, "onbekende interface")
        if let lo = read("en0") { precondition(lo.note() == nil || lo.maxMbit != nil, "en0") }
        print("netwerkkabel: ok")
    }
}
#endif

struct WifiDetail {
    let rssi: Int, noise: Int, rate: Double
    let channel: Int?, band: String?, width: String?, phy: String?
    var security: String? = nil   // "WPA3 Personal"; nil = onbekend (of iPhone)
    var snr: Int? { rssi < 0 && noise < 0 ? rssi - noise : nil }
    var word: String { rssi >= -60 ? L("good") : rssi >= -70 ? L("fair") : L("weak") }

    static func current(_ iface: String) -> WifiDetail? {
        #if os(macOS)
        guard let w = CWWiFiClient.shared().interface(withName: iface), w.rssiValue() != 0 else { return nil }
        let ch = w.wlanChannel()   // kan nil zijn zonder locatietoestemming: dan weglaten
        let band: String? = switch ch?.channelBand.rawValue { case 1: "2.4 GHz"; case 2: "5 GHz"; case 3: "6 GHz"; default: nil }
        let width: String? = switch ch?.channelWidth.rawValue { case 1: "20 MHz"; case 2: "40 MHz"; case 3: "80 MHz"; case 4: "160 MHz"; case 5: "320 MHz"; default: nil }
        let phy: String? = switch w.activePHYMode().rawValue {
        case 1: "802.11a"; case 2: "802.11b"; case 3: "802.11g"; case 4: "Wi-Fi 4 (802.11n)"
        case 5: "Wi-Fi 5 (802.11ac)"; case 6: "Wi-Fi 6 (802.11ax)"; case 7: "Wi-Fi 7 (802.11be)"; default: nil
        }
        return WifiDetail(rssi: w.rssiValue(), noise: w.noiseMeasurement(), rate: w.transmitRate(),
                          channel: ch.map(\.channelNumber), band: band, width: width, phy: phy, security: securityName(w.security().rawValue))
        #else
        return nil   // iOS geeft apps geen signaalsterkte, ruis, kanaal of snelheid
        #endif
    }

    #if os(macOS)
    /// CWSecurity (CoreWLANTypes.h) → naam zoals op de router. Onbekend = nil (dan tonen we niets).
    /// Leesbaar zonder locatietoestemming; de netwerknaam en het BSSID lezen we nergens.
    static func securityName(_ raw: Int) -> String? {
        switch raw {
        case 0: L("None (open network)")
        case 1: "WEP"
        case 2: "WPA Personal"
        case 3: "WPA/WPA2 Personal"
        case 4: "WPA2 Personal"
        case 5: "WPA Personal"
        case 6: "Dynamic WEP"
        case 7: "WPA Enterprise"
        case 8: "WPA/WPA2 Enterprise"
        case 9: "WPA2 Enterprise"
        case 10: "WPA Enterprise"
        case 11: "WPA3 Personal"
        case 12: "WPA3 Enterprise"
        case 13: "WPA2/WPA3 Personal"
        case 14, 15: "Enhanced Open (OWE)"
        default: nil
        }
    }
    #endif
}

/// Wi-Fi-netwerken in de buurt: alleen kanaal en signaal. Zonder locatietoestemming geeft macOS geen namen of BSSID,
/// en die willen we ook niet. Eén scan duurt ~6 s, dus alleen na een klik.
struct WifiNearby: Equatable {
    struct Net: Equatable { let channel: Int, band: Int, rssi: Int }   // band: 1 = 2.4, 2 = 5, 3 = 6 GHz
    let nets: [Net]

    /// Netwerken die met het eigen kanaal botsen. 2,4 GHz: kanalen binnen 4 van elkaar overlappen. Het eigen netwerk telt mee.
    func crowd(channel: Int, band: Int) -> Int {
        nets.filter { $0.band == band && (band == 1 ? abs($0.channel - channel) < 5 : $0.channel == channel) }.count
    }

    /// Per band: kanalen met hun aantal netwerken en het sterkste signaal, op kanaalvolgorde.
    func channels(band: Int) -> [(channel: Int, count: Int, best: Int)] {
        Dictionary(grouping: nets.filter { $0.band == band }, by: \.channel)
            .map { ($0.key, $0.value.count, $0.value.map(\.rssi).max() ?? 0) }.sorted { $0.0 < $1.0 }
    }

    /// 2,4 GHz: het rustigste van 1, 6 en 11 (minste netwerken eromheen, dan zwakste buren).
    /// Met `own` (eigen kanaal) telt het eigen netwerk niet als buur, en alleen een echt rustiger kanaal wint; anders blijft het `own`.
    func quietest24(own: Int? = nil) -> Int? {
        guard nets.contains(where: { $0.band == 1 }) else { return nil }
        func others(_ c: Int) -> Int { max(0, crowd(channel: c, band: 1) - (own.map { abs($0 - c) < 5 } == true ? 1 : 0)) }
        guard let best = [1, 6, 11].min(by: { (others($0), $0) < (others($1), $1) }) else { return nil }
        if let own, others(best) >= others(own) { return own }
        return best
    }

    #if os(macOS)
    static func scan(_ iface: String) -> WifiNearby? {
        guard let w = CWWiFiClient.shared().interface(withName: iface), let found = try? w.scanForNetworks(withSSID: nil) else { return nil }
        return WifiNearby(nets: found.compactMap { n in
            n.wlanChannel.map { Net(channel: $0.channelNumber, band: $0.channelBand.rawValue, rssi: n.rssiValue) }
        })
    }
    #endif

    static func selfTest() {
        let n = WifiNearby(nets: [Net(channel: 1, band: 1, rssi: -40), Net(channel: 3, band: 1, rssi: -80), Net(channel: 6, band: 1, rssi: -70),
                                  Net(channel: 40, band: 2, rssi: -47), Net(channel: 40, band: 2, rssi: -75), Net(channel: 44, band: 2, rssi: -60)])
        precondition(n.crowd(channel: 1, band: 1) == 2 && n.crowd(channel: 6, band: 1) == 2 && n.crowd(channel: 40, band: 2) == 2, "drukte")
        precondition(n.quietest24() == 11, "rustigste 2,4 GHz-kanaal")
        let alone = WifiNearby(nets: [Net(channel: 6, band: 1, rssi: -40)])
        precondition(alone.quietest24(own: 6) == 6 && n.quietest24(own: 1) == 11, "eigen netwerk is geen buur")
        precondition(n.channels(band: 2).map(\.channel) == [40, 44] && n.channels(band: 2)[0].count == 2 && n.channels(band: 2)[0].best == -47, "per kanaal")
        precondition(WifiNearby(nets: []).quietest24() == nil, "geen 2,4 GHz")
    }
}

/// Snel of Volledig. Oude metingen (één stroom, vaste bytes) hebben geen soort.
struct SpeedResult: Codable, Equatable {
    let date: Date, down: Double, up: Double, ping: Double?   // Mbit/s, ms
    // Nieuw (optioneel, oude opslag blijft leesbaar)
    var kind: SpeedKind? = nil
    var downPeak: Double? = nil, upPeak: Double? = nil
    var loadedPing: Double? = nil      // ms tijdens de overdracht (slechtste richting)
    var variation: Double? = nil       // spreiding per seconde, 0.1 = ±10% (slechtste richting)
    var jitter: Double? = nil          // ms, verschil tussen opeenvolgende antwoorden in rust
    var other: Double? = nil           // Mbit/s dat iets anders op deze Mac intussen gebruikte (alleen als het telt)
    var net: String? = nil             // alleen iPhone: "wifi" of "mobile" (om wifi met mobiel te vergelijken)
    var place: String? = nil           // NetInfo.networkKey: op welk netwerk gemeten (nil = van vóór 0.15)
    var routerMAC: String? = nil       // en achter welke router (NetInfo.isSame); nil = onbekend
}

/// Rekenwerk van de snelheidstest, los van het netwerk (zelftest op verzonnen data).
enum SpeedMath {
    static func median(_ v: [Double]) -> Double? {
        guard !v.isEmpty else { return nil }
        let s = v.sorted(), m = s.count / 2
        return s.count % 2 == 1 ? s[m] : (s[m - 1] + s[m]) / 2
    }

    static func mean(_ v: [Double]) -> Double? { v.isEmpty ? nil : v.reduce(0, +) / Double(v.count) }

    /// Variatiecoëfficiënt (standaardafwijking / gemiddelde).
    static func variation(_ v: [Double]) -> Double? {
        guard v.count > 1, let m = mean(v), m > 0 else { return nil }
        return (v.map { ($0 - m) * ($0 - m) }.reduce(0, +) / Double(v.count)).squareRoot() / m
    }

    static func stabilityText(_ cv: Double) -> String {
        let pct = "±\(Int((cv * 100).rounded()))%"
        return cv < 0.1 ? L("steady (\(pct))") : cv < 0.25 ? L("varies a little (\(pct))") : L("unsteady (\(pct))")
    }

    /// Vertraging onder belasting ("bufferbloat") in gewone woorden. ok: true goed, false probleem, nil let op.
    static func loadVerdict(idle: Double, loaded: Double) -> (text: String, ok: Bool?) {
        let extra = max(0, loaded - idle), ms = "+\(Int(extra.rounded())) ms"
        if extra < 30 { return (L("Delay barely rises while the line is busy (\(ms)) → fine for calls and games"), true) }
        if extra < 100 { return (L("Delay rises while the line is busy (\(ms)) → calls may stutter during big downloads"), nil) }
        return (L("Delay rises a lot while the line is busy (\(ms), \"bufferbloat\") → calls and games suffer during downloads; a router with smart queueing (SQM) helps"), false)
    }

    /// Precies wat een netwerkpoort kan doorlaten? Dan is de kans groot dat een poort of kabel de grens is, niet het abonnement.
    static func portLimit(_ r: SpeedResult) -> String? {
        guard let v = r.variation, v < 0.05 else { return nil }
        let top = max(r.down, r.up)
        if (90...96.5).contains(top) { return L("This is the most a 100 Mbit/s port can carry. Do you pay for more? Then a cable, switch or router port on the way is stuck at 100 Mbit/s.") }
        if (900...965).contains(top) { return L("This is the most a gigabit port can carry. A faster subscription needs 2.5 Gbit/s ports and cables all the way.") }
        return nil
    }

    /// Geschat dataverbruik in bytes op basis van de vorige uitslag; nil = onbekend (dan geldt het plafond).
    static func estimate(_ kind: SpeedKind, last: SpeedResult?) -> Int64? {
        guard let last else { return nil }
        func dir(_ mbit: Double) -> Int64 { min(kind.cap, Int64(mbit * 1.2 * 1e6 / 8 * (kind.minSecs + kind.maxSecs) / 2)) }
        return dir(max(last.down, last.downPeak ?? 0)) + dir(max(last.up, last.upPeak ?? 0))
    }

    static func selfTest() {
        precondition(median([5, 1, 3]) == 3 && median([4, 1, 3, 2]) == 2.5 && median([]) == nil, "mediaan")
        precondition(variation([100, 100, 100]) == 0 && variation([5]) == nil, "spreiding vlak")
        precondition(abs(variation([90, 110])! - 0.1) < 1e-9, "spreiding ±10%")
        precondition(stabilityText(0.04).hasPrefix("steady") && stabilityText(0.3).hasPrefix("unsteady"), "stabiliteit")
        precondition(loadVerdict(idle: 12, loaded: 20).ok == true && loadVerdict(idle: 12, loaded: 70).ok == nil, "bufferbloat licht")
        let bad = loadVerdict(idle: 12, loaded: 300)
        precondition(bad.ok == false && bad.text.contains("+288 ms") && bad.text.contains("bufferbloat"), "bufferbloat: \(bad.text)")
        let last = SpeedResult(date: Date(), down: 100, up: 20, ping: 10)
        precondition(estimate(.quick, last: last) == 90_000_000 + 18_000_000 && estimate(.full, last: nil) == nil, "schatting")
        precondition(estimate(.quick, last: SpeedResult(date: Date(), down: 10_000, up: 10_000, ping: nil)) == 2_000_000_000, "plafond")
        let port = SpeedResult(date: Date(), down: 93.4, up: 40, ping: nil, variation: 0.01)
        precondition(portLimit(port)?.contains("100 Mbit/s") == true && portLimit(last) == nil, "poortgrens")
        // Oude opslag (zonder soort) blijft leesbaar
        let old = try? JSONDecoder().decode([SpeedResult].self, from: Data(#"[{"date":700000000,"down":90.5,"up":20,"ping":11}]"#.utf8))
        precondition(old?.first?.down == 90.5 && old?.first?.kind == nil, "oude geschiedenis")
        let full = SpeedResult(date: Date(timeIntervalSinceReferenceDate: 1), down: 1, up: 1, ping: nil, kind: .full, loadedPing: 40)
        precondition((try? JSONDecoder().decode(SpeedResult.self, from: JSONEncoder().encode(full))) == full, "nieuwe velden")
    }
}

struct PublicIP { let ip: String, isp: String?, place: String? }

@MainActor
final class InternetStats: ObservableObject {
    static let graphPoints = 60
    @Published private(set) var conn: NetConnection?
    @Published private(set) var wifi: WifiDetail?
    @Published private(set) var metered: Bool?   // NWPathMonitor: duur (hotspot/mobiel) of Weinig-data-modus
    @Published private(set) var router: PingStats?
    @Published private(set) var internet: PingStats?
    @Published private(set) var internetViaTCP = false
    @Published private(set) var dnsMs: Double?
    @Published private(set) var dnsFailed = false      // opzoeken gaf geen antwoord (anders dan "niet gemeten")
    @Published private(set) var unknownHost: String?   // eigen meetserver (Instellingen) die niet te vinden is terwijl DNS werkt
    @Published private(set) var testing = false
    @Published private(set) var liveRouter: [Double] = []
    @Published private(set) var liveInternet: [Double] = []
    @Published private(set) var speedPhase: String?
    @Published private(set) var speedError: String?
    @Published private(set) var speedLive: Double?        // Mbit/s, laatste seconde
    @Published private(set) var speedProgress = 0.0       // 0…1
    @Published private(set) var speedConfirm: SpeedKind?  // dure verbinding: wacht op ja
    @Published private(set) var history: [SpeedResult] = InternetStats.loadHistory()
    @Published private(set) var publicIP: PublicIP?
    @Published private(set) var routerMaker: String?   // merk van de router, uit zijn MAC-adres (ARP + IEEE-lijst); nil = onbekend
    @Published private(set) var publicIPState: String?
    private var task: Task<Void, Never>?, speedTask: Task<Void, Never>?, ipTask: Task<Void, Never>?
    private var target: UInt32?

    var host: String { UserDefaults.standard.string(forKey: "pingHost") ?? "" }

    /// Kwaliteitstest (10 pings) en daarna elke ~2 s een ping naar router en internet voor de grafiek.
    func start() {
        task?.cancel()
        let old = conn
        conn = NetConnection.current()
        if let old, !old.isSame(conn) { forgetNetwork() }
        if findTask == nil { finding = nil }   // opnieuw testen: het oude oordeel geldt niet meer
        wifi = conn.flatMap { $0.kind == "Wi-Fi" ? WifiDetail.current($0.iface) : nil }
        Task { metered = await Self.isMetered() }
        guard let conn else { testing = false; return }
        let host = host, routerIP = conn.router
        testing = true
        task = Task { [weak self] in
            async let dns: Double? = host.isEmpty ? nil : NetScanner.offMain { Self.lookup("apple.com", timeout: 3, mustExist: true)?.ms }
            let target: UInt32? = host.isEmpty ? nil : await NetScanner.offMain { Self.lookup(host, timeout: 3, mustExist: true)?.ip }
            let ips = [routerIP, target].compactMap { $0 }
            let r = await NetScanner.offMain { NetProbe.ping(ips, rounds: 10, every: 0.2, linger: 1.0) }
            var inet = target.map { PingStats(r.rtt[$0] ?? [], sent: 10) }
            var viaTCP = false
            if let target, inet?.got == 0 {   // ICMP geblokkeerd? Dan TCP-verbinding naar 443
                let tcp = await NetScanner.offMain { (0..<10).compactMap { _ in NetProbe.tcpProbe([(target, 443)], timeout: 1)[0]?.ms } }
                if !tcp.isEmpty { inet = PingStats(tcp, sent: 10); viaTCP = true }
            }
            let dnsTime = await dns
            guard !Task.isCancelled, let self else { return }
            self.target = target
            self.router = routerIP.map { PingStats(r.rtt[$0] ?? [], sent: 10) }
            self.internet = inet
            self.internetViaTCP = viaTCP
            self.dnsMs = dnsTime
            self.dnsFailed = !host.isEmpty && dnsTime == nil
            self.unknownHost = !host.isEmpty && target == nil && dnsTime != nil ? host : nil
            self.testing = false
            if let routerIP {   // de pings hebben de ARP-tabel gevuld; het MAC-adres zelf tonen we nergens
                let maker: String? = await NetScanner.offMain {
                    NetProbe.loadOUI()
                    return NetScanner.arpTable().first { $0.ip == routerIP }.flatMap { NetScanner.isPrivate($0.mac) ? nil : NetScanner.vendor($0.mac) }
                }
                guard !Task.isCancelled else { return }   // intussen een ander netwerk
                self.routerMaker = maker
            }
            while !Task.isCancelled {   // elke 2 s, van begin tot begin
                let next = ContinuousClock.now + .seconds(2)
                if Self.windowVisible { await self.liveTick(router: routerIP, target: target, viaTCP: viaTCP) }
                try? await Task.sleep(until: next, clock: .continuous)
            }
        }
    }

    /// Is de grafiek te zien? Zo niet (bedekt, geminimaliseerd, scherm uit), dan geen pings. iOS stopt zelf op de achtergrond.
    private static var windowVisible: Bool {
        #if os(macOS)
        NSApp.windows.first { $0.identifier?.rawValue.hasPrefix("main") == true }.map { $0.isVisible && $0.occlusionState.contains(.visible) } ?? true
        #else
        true
        #endif
    }

    /// Ander netwerk (of geen): alles wat bij het vorige hoorde weg. Een lopende snelheidstest zou anders onder het nieuwe netwerk bewaard worden.
    private func forgetNetwork() {
        if speedPhase != nil { speedError = L("The network changed during the test, so there is no result.") }
        cancelSpeedTest(); speedConfirm = nil
        findTask?.cancel(); findTask = nil; findBusy = false; finding = nil
        ipTask?.cancel(); ipTask = nil; publicIP = nil; publicIPState = nil
        routerMaker = nil; nearby = nil
        router = nil; internet = nil; internetViaTCP = false; dnsMs = nil; dnsFailed = false; unknownHost = nil
        liveRouter = []; liveInternet = []
    }

    #if os(macOS)   // de iPhone-app start zelf opnieuw (ios/Fusebox/NetworkScreen.swift)
    private var path: NWPathMonitor?, recheck: Task<Void, Never>?

    /// Zolang de pagina open is: na een netwerkwissel opnieuw testen. Een seconde wachten (meldingen komen in groepjes),
    /// en 3 s later nog eens, want het nieuwe adres (DHCP) komt vaak pas na de melding.
    func watch() {
        guard path == nil else { return }
        let m = NWPathMonitor()
        m.pathUpdateHandler = { [weak self] _ in
            MainActor.assumeIsolated {
                self?.recheck?.cancel()
                self?.recheck = Task { [weak self] in
                    for wait in [1, 3] {
                        try? await Task.sleep(for: .seconds(wait))
                        guard !Task.isCancelled, let self else { return }
                        let now = NetConnection.current()
                        if self.conn.map({ !$0.isSame(now) }) ?? (now != nil) { self.start() }
                    }
                }
            }
        }
        m.start(queue: .main)
        path = m
    }

    func unwatch() { path?.cancel(); path = nil; recheck?.cancel(); recheck = nil }
    #endif

    /// Ander adres getypt in Instellingen: pas meten als het typen even stil is, dus geen DNS-vragen en pings voor halve namen.
    func restartSoon() {
        task?.cancel()
        task = Task { [weak self] in
            try? await Task.sleep(for: .seconds(0.8))
            if !Task.isCancelled { self?.start() }
        }
    }

    private func liveTick(router: UInt32?, target: UInt32?, viaTCP: Bool) async {
        #if os(macOS)
        // CoreWLAN kost 10-20 ms: niet op de main thread. Lukt het een keer niet, dan blijft de vorige waarde staan.
        if let c = conn, c.kind == "Wi-Fi", let w = await NetScanner.offMain({ WifiDetail.current(c.iface) }), !Task.isCancelled, conn?.isSame(c) == true { wifi = w }
        #endif
        let icmp = [router, viaTCP ? nil : target].compactMap { $0 }
        async let r = NetScanner.offMain { NetProbe.ping(icmp, rounds: 1, every: 0, linger: 1.0) }
        async let t: Double? = viaTCP && target != nil ? NetScanner.offMain { NetProbe.tcpProbe([(target!, 443)], timeout: 1)[0]?.ms } : nil
        let (res, tcp) = await (r, t)
        guard !Task.isCancelled else { return }
        func push(_ list: inout [Double], _ v: Double?) {
            list.append(v ?? list.last ?? 0)   // gemiste ping: lijn blijft vlak (verlies staat in de cijfers)
            if list.count > Self.graphPoints { list.removeFirst(list.count - Self.graphPoints) }
        }
        if let router { push(&liveRouter, res.rtt[router]?.first) }
        if let target { push(&liveInternet, viaTCP ? tcp : res.rtt[target]?.first) }
    }

    func stop() {
        task?.cancel(); task = nil
        speedTask?.cancel(); speedTask = nil
        ipTask?.cancel(); ipTask = nil
        findTask?.cancel(); findTask = nil; findBusy = false
        testing = false; speedPhase = nil; speedLive = nil; speedConfirm = nil; publicIPState = nil
    }

    // MARK: Snelheidstest (Cloudflare, alleen na een klik)

    /// Eerst kijken of de verbinding duur is (mobiel, iPhone-hotspot, Weinig-data-modus): dan eerst vragen.
    func requestSpeedTest(_ kind: SpeedKind) {
        guard speedTask == nil, speedConfirm == nil else { return }
        speedError = nil
        speedTask = Task { [weak self] in
            let metered = await Self.isMetered()
            guard let self, !Task.isCancelled else { return }
            self.speedTask = nil
            if metered { self.speedConfirm = kind } else { self.runSpeedTest(kind) }
        }
    }

    func dismissSpeedConfirm() { speedConfirm = nil }

    func runSpeedTest(_ kind: SpeedKind) {
        guard speedTask == nil else { return }
        speedConfirm = nil; speedError = nil; speedLive = nil; speedProgress = 0
        speedPhase = L("Measuring delay…")
        speedTask = Task { [weak self] in
            do {
                let iface = await NetScanner.offMain { NetInfo.current()?.iface }
                let o = try await SpeedTest.run(kind, iface: iface) { [weak self] upload, now, progress, streams in
                    await self?.speedReport(kind, upload: upload, now: now, progress: progress, streams: streams)
                }
                guard let self, !Task.isCancelled else { return }
                var r = SpeedResult(date: Date(), down: o.down.mbit, up: o.up.mbit, ping: o.ping, kind: kind)
                r.downPeak = o.down.peak; r.upPeak = o.up.peak
                r.loadedPing = [o.down.busy, o.up.busy].compactMap { $0 }.max()
                r.variation = [o.down.variation, o.up.variation].compactMap { $0 }.max()
                r.jitter = o.jitter
                r.other = [(o.down.other, o.down.mbit), (o.up.other, o.up.mbit)].filter { $0.0 >= 2 && $0.0 > $0.1 * 0.1 }.map(\.0).max()
                let here = NetInfo.current()
                r.place = here?.networkKey; r.routerMAC = here?.routerMAC
                #if os(iOS)
                r.net = self.conn?.kind == "Wi-Fi" ? "wifi" : self.conn?.kind == NetConnection.mobile ? "mobile" : nil
                #endif
                self.history = Array(([r] + self.history).prefix(40))   // ruim, zodat er per netwerk genoeg overblijft
                if let data = try? JSONEncoder().encode(self.history) { UserDefaults.standard.set(data, forKey: "speedHistory") }
            } catch let stalled as SpeedTest.Stalled {
                if !Task.isCancelled {
                    self?.speedError = stalled.upload ? L("The upload stalled halfway, so there is no honest result. Nothing was saved; try again.")
                                                      : L("The download stalled halfway, so there is no honest result. Nothing was saved; try again.")
                }
            } catch let e as URLError where e.code == .badServerResponse {
                if !Task.isCancelled { self?.speedError = L("The test server refused the test or gave no usable answer. Try again later.") }
            } catch {
                if !Task.isCancelled { self?.speedError = L("Speed test failed: \(error.localizedDescription)") }
            }
            if !Task.isCancelled { self?.speedPhase = nil; self?.speedLive = nil; self?.speedTask = nil }   // bij annuleren al opgeruimd
        }
    }

    private func speedReport(_ kind: SpeedKind, upload: Bool?, now: Double?, progress: Double, streams: Int) {
        guard speedTask != nil, !Task.isCancelled else { return }
        speedLive = now; speedProgress = progress
        guard let upload else { return speedPhase = L("Measuring delay…") }
        speedPhase = L("\(kind.title) · \(upload ? L("Upload") : L("Download")) · \(streams) connections")
    }

    /// Dure verbinding: mobiel netwerk, iPhone-hotspot of Weinig-data-modus.
    nonisolated static func isMetered() async -> Bool {
        await withCheckedContinuation { c in
            let m = NWPathMonitor(), once = OSAllocatedUnfairLock(initialState: false)
            m.pathUpdateHandler = { p in
                guard !once.withLock({ let was = $0; $0 = true; return was }) else { return }
                m.cancel()
                c.resume(returning: p.isExpensive || p.isConstrained)
            }
            m.start(queue: .global(qos: .userInitiated))
        }
    }

    /// Alle bewaarde snelheidstests weg: snelste en gemiddelde beginnen opnieuw.
    func clearHistory() {
        history = []
        UserDefaults.standard.removeObject(forKey: "speedHistory")
    }

    /// Momentopname voor het PDF-rapport. `history`: alleen deze snelheidstests (nil = alle).
    func report(internetCheck: Bool, history: [SpeedResult]? = nil) -> NetReport {
        NetReport(kind: conn?.kind, wifi: wifi, router: router, internet: internetCheck ? internet : nil, viaTCP: internetViaTCP,
                  dnsMs: internetCheck ? dnsMs : nil, finding: finding, history: Array((history ?? self.history).prefix(10)),
                  vpn: conn.map(\.vpn), metered: metered, ipv6Internet: conn.map(\.ipv6Internet), linkMbit: conn?.linkMbit,
                  liveRouter: liveRouter, liveInternet: internetCheck ? liveInternet : [], dnsFailed: internetCheck && dnsFailed)
    }

    func cancelSpeedTest() {
        speedTask?.cancel(); speedTask = nil
        speedPhase = nil; speedLive = nil
    }

    /// Alleen opnieuw decoderen als de opgeslagen data veranderd is (wordt bij elke meting gelezen, ook buiten de main actor).
    nonisolated(unsafe) private static var decoded: (data: Data, list: [SpeedResult])?
    nonisolated static func loadHistory() -> [SpeedResult] {
        guard let data = UserDefaults.standard.data(forKey: "speedHistory") else { return [] }
        if decoded?.data != data { decoded = (data, (try? JSONDecoder().decode([SpeedResult].self, from: data)) ?? []) }
        return decoded?.list ?? []
    }

    // MARK: Publiek IP (Cloudflare, alleen na een klik; niet opgeslagen)

    func loadPublicIP() {
        guard ipTask == nil else { return }
        publicIPState = L("Asking Cloudflare…")
        ipTask = Task { [weak self] in
            let cfg = URLSessionConfiguration.ephemeral
            cfg.timeoutIntervalForRequest = 8
            let session = URLSession(configuration: cfg)
            defer { session.invalidateAndCancel() }
            // Adres en land: Cloudflare's trace. Provider: RIPEstat (openbare dienst van het IP-register, alle werelddelen).
            // (speed.cloudflare.com/meta gaf ook de provider, maar weigert sinds eind 2026 alles behalve hun eigen site.)
            let trace = try? await session.data(from: URL(string: "https://speed.cloudflare.com/cdn-cgi/trace")!)
            var ip = trace.flatMap { $0.0.count < 10_000 ? Self.parseTrace(String(decoding: $0.0, as: UTF8.self)) : nil }
            if let found = ip, let url = URL(string: "https://stat.ripe.net/data/prefix-overview/data.json?resource=\(found.ip)&sourceapp=fusebox") {
                let ripe = try? await session.data(from: url)
                ip = PublicIP(ip: found.ip, isp: ripe.flatMap { $0.0.count < 200_000 ? Self.parseHolder($0.0) : nil }, place: found.place)
            }
            guard let self, !Task.isCancelled else { return }
            self.ipTask = nil
            guard let ip else { self.publicIPState = L("Couldn't reach Cloudflare"); return }
            self.publicIP = ip
            self.publicIPState = nil
        }
    }

    /// "ip=203.0.113.7\nloc=NL\n…" → adres + land (in de eigen taal).
    nonisolated static func parseTrace(_ text: String) -> PublicIP? {
        var kv: [String: String] = [:]
        for line in text.split(separator: "\n") { let p = line.split(separator: "=", maxSplits: 1); if p.count == 2 { kv[String(p[0])] = String(p[1]) } }
        guard let ip = kv["ip"], ip.count < 64 else { return nil }
        return PublicIP(ip: ip, isp: nil, place: kv["loc"].map { Locale.current.localizedString(forRegionCode: $0) ?? $0 })
    }

    /// RIPEstat prefix-overview → naam van de provider. "GTT-BACKBONE GTT Communications Inc." → "GTT Communications Inc."
    /// (het eerste woord is de korte netwerknaam in hoofdletters).
    nonisolated static func parseHolder(_ data: Data) -> String? {
        guard let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let d = j["data"] as? [String: Any],
              let holder = ((d["asns"] as? [[String: Any]])?.first?["holder"] as? String)?.trimmingCharacters(in: .whitespaces), !holder.isEmpty else { return nil }
        // Amerikaanse netwerken: "GOOGLE - Google LLC"
        if let dash = holder.range(of: " - "), !holder[..<dash.lowerBound].contains(" ") {
            let name = holder[dash.upperBound...].trimmingCharacters(in: .whitespaces)
            if !name.isEmpty { return String(name.prefix(80)) }
        }
        let words = holder.split(separator: " ")
        let tag = words.first.map { $0.allSatisfy { $0.isUppercase || $0.isNumber || $0 == "-" || $0 == "_" } } ?? false
        return String((tag && words.count > 1 ? words.dropFirst().joined(separator: " ") : holder).prefix(80))
    }

    // MARK: Oordeel in gewone woorden

    /// ok: true = goed, false = probleem, nil = let op.
    nonisolated static func verdict(wired: Bool, rssi: Int?, snr: Int?, router: PingStats?, internet: PingStats?,
                                    dnsMs: Double?, internetCheck: Bool,
                                    dnsFailed: Bool = false, unknownHost: String? = nil) -> (text: String, ok: Bool?) {
        func pct(_ v: Double) -> String { "\(Int((v * 100).rounded()))%" }
        func ms(_ v: Double?) -> String { v.map { $0 < 1 ? "<1 ms" : "\(Int($0.rounded())) ms" } ?? "–" }
        let weak = !wired && ((rssi.map { $0 < -70 } ?? false) || (snr.map { $0 < 20 } ?? false))
        let rDead = router.map { $0.got == 0 } ?? false
        let iDead = internetCheck && (internet.map { $0.got == 0 } ?? false)
        if rDead && (iDead || internetCheck && internet == nil && dnsFailed) { return (L("No answer from the router or the internet → check the connection"), false) }
        if iDead { return (L("The router answers but the internet doesn't → problem at your provider or modem"), false) }
        if internetCheck, dnsFailed { return (L("Name lookups (DNS) fail: try 1.1.1.1 as DNS server in Network settings"), false) }
        if internetCheck, let unknownHost { return (L("Can't find \"\(unknownHost)\", the server to measure to: check its name in Settings"), false) }
        let r = rDead ? nil : router, i = internetCheck ? internet : nil
        // Wi-Fi schommelt van zichzelf (stroombesparing van de chip): pas boven 40 ms schommeling iets zeggen, op een kabel boven 20
        let rJitter = wired ? 20.0 : 40.0
        let rBad = r.map { $0.loss >= 0.02 || ($0.avg ?? 0) > 30 || ($0.jitter ?? 0) > rJitter } ?? false
        let iBad = i.map { $0.loss >= 0.02 || ($0.avg ?? 0) > 100 || ($0.jitter ?? 0) > 30 } ?? false
        var parts: [String] = []
        if let r, rBad {
            let what = r.loss >= 0.02 ? L("\(pct(r.loss)) packet loss to the router")
                : (r.avg ?? 0) > 30 ? L("slow replies from the router (\(ms(r.avg)))") : L("unsteady replies from the router (jitter \(ms(r.jitter)))")
            let What = what.prefix(1).uppercased() + what.dropFirst()
            parts.append(weak ? L("Wi-Fi signal weak and \(what) → move closer to the router or use a cable")
                         : wired ? L("\(What) on a cable → check the cable or restart the router")
                         : L("\(What) → Wi-Fi interference or a busy router; restart it or use a cable"))
        } else if let i, iBad {
            let what = i.loss >= 0.02 ? L("\(pct(i.loss)) packet loss") : (i.jitter ?? 0) > 30 ? L("unsteady replies (jitter \(ms(i.jitter)))") : L("slow replies (\(ms(i.avg)))")
            parts.append(L("Your own network is fine, but the internet has \(what) → most likely your provider"))
        } else if weak {
            parts.append(L("Wi-Fi signal is weak (\(rssi.map { "\($0) dBm" } ?? L("low"))) but the connection works for now; moving closer helps"))
        }
        if internetCheck, let dnsMs, dnsMs > 150 { parts.append(L("Name lookups are slow (\(ms(dnsMs))) → try another DNS server")) }
        if parts.isEmpty {
            var good = L("All good: ") + (r.map { L("router \(ms($0.avg))") } ?? L("router doesn't answer pings"))
            if let i { good += L(", internet \(ms(i.avg))") } else if !internetCheck { good += L(" (internet check is off in Settings)") }
            return (good + L(", no packet loss"), true)
        }
        return (parts.joined(separator: ". "), rBad || iBad ? false : nil)
    }

    // MARK: Wi-Fi in de buurt (alleen na een klik)

    @Published private(set) var nearby: WifiNearby?
    @Published private(set) var nearbyBusy = false

    func scanNearby() {
        #if os(macOS)
        guard !nearbyBusy, let iface = conn?.iface else { return }
        nearbyBusy = true
        Task { [weak self] in
            let r = await NetScanner.offMain { WifiNearby.scan(iface) }
            self?.nearbyBusy = false
            if self?.conn?.iface == iface { self?.nearby = r }
        }
        #endif
    }

    // MARK: Probleem zoeken: Wi-Fi, router, DNS of internet? (alleen na een klik, ~6 s)

    struct Finding: Equatable { let text: String; let ok: Bool?; let numbers: String }
    @Published private(set) var finding: Finding?
    @Published private(set) var findBusy = false
    private var findTask: Task<Void, Never>?

    /// 20 pings naar router en 1.1.1.1 (TCP 443 als ICMP geblokkeerd is), tegelijk 3 verse DNS-opzoekingen, plus het Wi-Fi-signaal.
    func findProblem() {
        guard findTask == nil else { return }
        finding = nil
        guard let c = NetConnection.current() else {
            finding = Finding(text: L("Not connected to a network: turn on Wi-Fi or plug in a cable"), ok: false, numbers: ""); return
        }
        findBusy = true
        findTask = Task { [weak self] in
            let w = c.kind == "Wi-Fi" ? WifiDetail.current(c.iface) : nil
            let inetIP: UInt32 = 0x0101_0101   // 1.1.1.1
            async let dns = NetScanner.offMain { Self.freshDNS() }
            let r = await NetScanner.offMain { NetProbe.ping([c.router, inetIP].compactMap { $0 }, rounds: 20, every: 0.25, linger: 1.0) }
            var inet = PingStats(r.rtt[inetIP] ?? [], sent: 20)
            if inet.got == 0 {
                let tcp = await NetScanner.offMain { (0..<5).compactMap { _ in NetProbe.tcpProbe([(inetIP, 443)], timeout: 1)[0]?.ms } }
                if !tcp.isEmpty { inet = PingStats(tcp, sent: 5) }
            }
            let d = await dns
            guard let self, !Task.isCancelled else { return }
            #if os(iOS)   // mobiele data: geen router en geen wifi, alleen internet en DNS (ios/Fusebox/Platform.swift)
            if c.kind == NetConnection.mobile {
                self.finding = Self.findMobile(internet: inet, dnsMs: d)
                self.findBusy = false; self.findTask = nil
                return
            }
            #endif
            self.finding = Self.find(wired: c.kind != "Wi-Fi", rssi: w?.rssi, snr: w?.snr, band: w?.band, channel: w?.channel,
                                     router: c.router.map { PingStats(r.rtt[$0] ?? [], sent: 20) }, internet: inet, dnsMs: d)
            self.findBusy = false
            self.findTask = nil
        }
    }

    /// Eerst moet een echte naam lukken (macOS meldt een kapotte DNS-server ook als "bestaat niet").
    /// Mediaan van 3 opzoekingen van willekeurige namen (staan nergens in een cache, dus de DNS-server moet echt antwoorden). nil = geen antwoord.
    nonisolated static func freshDNS() -> Double? {
        let names = ["apple.com", "cloudflare.com", "google.com"]
        let out = OSAllocatedUnfairLock(initialState: [Double]())
        DispatchQueue.concurrentPerform(iterations: names.count) { i in
            guard lookup(names[i], timeout: 3, mustExist: true) != nil else { return }
            if let ms = lookup("fb-\(UInt32.random(in: 0 ... .max)).\(names[i])", timeout: 3)?.ms { out.withLock { $0.append(ms) } }
        }
        return SpeedMath.median(out.withLock { $0 })
    }

    /// getaddrinfo (IPv4) met een tijdslimiet; blokkeert. "Bestaat niet" (NXDOMAIN) telt als antwoord (zonder ip), behalve met `mustExist`.
    nonisolated static func lookup(_ name: String, timeout: Double, mustExist: Bool = false) -> (ip: UInt32?, ms: Double)? {
        if let ip = parseIP(name) { return (ip, 0) }
        let result = OSAllocatedUnfairLock<(ip: UInt32?, ms: Double)?>(initialState: nil), done = DispatchSemaphore(value: 0)
        let t0 = Date()
        DispatchQueue.global(qos: .utility).async {
            var hints = addrinfo(); hints.ai_family = AF_INET; hints.ai_socktype = SOCK_STREAM
            var res: UnsafeMutablePointer<addrinfo>?
            let r = getaddrinfo(name, nil, &hints, &res)
            let ms = -t0.timeIntervalSinceNow * 1000
            var ip: UInt32?
            if r == 0, let sa = res?.pointee.ai_addr, sa.pointee.sa_family == UInt8(AF_INET) {
                ip = sa.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
            }
            if let res { freeaddrinfo(res) }
            if r == 0 || r == EAI_NONAME && !mustExist { let answer = (ip: ip, ms: ms); result.withLock { $0 = answer } }
            done.signal()
        }
        _ = done.wait(timeout: .now() + timeout)
        return result.withLock { $0 }
    }

    /// Eén oordeel in gewone woorden, met de getallen eronder. router nil = geen router bekend; got 0 = geen antwoord.
    nonisolated static func find(wired: Bool, rssi: Int?, snr: Int?, band: String?, channel: Int?,
                                 router: PingStats?, internet: PingStats, dnsMs: Double?) -> Finding {
        func ms(_ v: Double?) -> String { v.map { $0 < 1 ? "<1 ms" : "\(Int($0.rounded())) ms" } ?? L("no reply") }
        func lost(_ s: PingStats) -> String { s.got > 0 && s.loss > 0 ? L(" (\(Int((s.loss * 100).rounded()))% lost)") : "" }
        var nums = [L("router \(router.map { ms($0.avg) + lost($0) } ?? L("unknown"))"), L("internet \(ms(internet.avg) + lost(internet))"), "DNS " + ms(dnsMs)]
        if let rssi { nums.append("Wi-Fi \(rssi) dBm" + (snr.map { " · SNR \($0) dB" } ?? "") + (channel.map { " · ch \($0)" } ?? "") + (band.map { " (\($0))" } ?? "")) }
        func say(_ text: String, _ ok: Bool?) -> Finding { Finding(text: text, ok: ok, numbers: nums.joined(separator: ", ")) }

        let local = wired ? L("network") : "Wi-Fi"
        let weak = !wired && ((rssi.map { $0 < -72 } ?? false) || (snr.map { $0 < 20 } ?? false))
        let weakText = L("Weak Wi-Fi signal\(rssi.map { " (\($0) dBm)" } ?? ""): move closer to the router or use a cable")
        let rDead = router?.got == 0, iDead = internet.got == 0
        if router == nil && iDead { return say(L("No router found: reconnect to your network"), false) }
        if rDead && iDead {
            return say(weak ? weakText : wired ? L("Router not responding: check the cable, then restart the router") : L("Router not responding: restart the router"), false)
        }
        // Router negeert pings maar internet werkt: dan zegt de router-meting niets
        if let r = router, r.got > 0, r.loss >= 0.1 || (r.avg ?? 0) > 50 || (r.jitter ?? 0) > 30 {
            if weak { return say(weakText, false) }
            if wired { return say(L("The cable link to your router is unstable: check the cable, then restart the router"), false) }
            return say(L("Your Wi-Fi is unstable despite a good signal: interference or a busy router; restart the router")
                       + (band == "2.4 GHz" ? L(" or switch to 5 GHz") : ""), false)
        }
        if iDead { return say(L("Your \(local) is fine, but the internet doesn't answer: restart the modem, or your provider has an outage"), false) }
        if internet.loss >= 0.05 || (internet.avg ?? 0) > 100 || (internet.jitter ?? 0) > 30 {
            let what = internet.loss >= 0.05 ? L("loses data") : (internet.avg ?? 0) > 100 ? L("is slow") : L("is unsteady")
            return say(L("Your \(local) is fine; your internet provider \(what) (router \(ms(router?.avg)), internet \(ms(internet.avg)))"), false)
        }
        guard let dnsMs else { return say(L("Name lookups (DNS) fail: try 1.1.1.1 as DNS server in Network settings"), false) }
        if dnsMs > 300 { return say(L("DNS is slow (\(ms(dnsMs))): try 1.1.1.1 as DNS server in Network settings"), false) }
        if weak { return say(L("Everything works, but the Wi-Fi signal is weak\(rssi.map { " (\($0) dBm)" } ?? ""): moving closer to the router helps"), nil) }
        return say(L("No problem found: \(local), router, DNS and internet are all fine"), true)
    }

    static func findSelfTest() {
        let good = PingStats(Array(repeating: 3, count: 20), sent: 20), net = PingStats(Array(repeating: 15, count: 20), sent: 20)
        let none = PingStats([], sent: 20)
        func f(wired: Bool = false, rssi: Int? = -55, snr: Int? = 35, band: String? = "5 GHz", router: PingStats? = good, internet: PingStats = net, dns: Double? = 20) -> Finding {
            find(wired: wired, rssi: wired ? nil : rssi, snr: wired ? nil : snr, band: wired ? nil : band, channel: wired ? nil : 36, router: router, internet: internet, dnsMs: dns)
        }
        let ok = f()
        precondition(ok.ok == true && ok.text == "No problem found: Wi-Fi, router, DNS and internet are all fine", ok.text)
        precondition(ok.numbers == "router 3 ms, internet 15 ms, DNS 20 ms, Wi-Fi -55 dBm · SNR 35 dB · ch 36 (5 GHz)", ok.numbers)
        let slow = f(internet: PingStats(Array(repeating: 180, count: 20), sent: 20))
        precondition(slow.text == "Your Wi-Fi is fine; your internet provider is slow (router 3 ms, internet 180 ms)", slow.text)
        precondition(f(wired: true, internet: PingStats(Array(repeating: 15, count: 18), sent: 20)).text.hasPrefix("Your network is fine; your internet provider loses data"), "verlies")
        let lossy = PingStats(Array(repeating: 4, count: 16), sent: 20)
        precondition(f(rssi: -80, snr: 12, router: lossy).text == "Weak Wi-Fi signal (-80 dBm): move closer to the router or use a cable", "zwak")
        precondition(f(band: "2.4 GHz", router: lossy).text.hasSuffix("restart the router or switch to 5 GHz"), "storing 2.4")
        precondition(f(wired: true, router: lossy).text.hasPrefix("The cable link"), "kabel")
        precondition(f(router: none, internet: none, dns: nil).text == "Router not responding: restart the router", "router weg")
        precondition(f(wired: true, router: none, internet: none).text.contains("check the cable"), "router weg kabel")
        precondition(f(internet: none, dns: nil).text.hasPrefix("Your Wi-Fi is fine, but the internet doesn't answer"), "internet weg")
        precondition(f(router: none).ok == true, "router negeert pings")
        precondition(f(router: nil, internet: none).text.hasPrefix("No router found"), "geen router")
        precondition(f(dns: 900).text == "DNS is slow (900 ms): try 1.1.1.1 as DNS server in Network settings", "dns traag")
        precondition(f(dns: nil).text.hasPrefix("Name lookups (DNS) fail"), "dns weg")
        let meh = f(rssi: -76, snr: 25)
        precondition(meh.ok == nil && meh.text.hasPrefix("Everything works, but the Wi-Fi signal is weak (-76 dBm)"), meh.text)
        precondition(f(wired: true).text.hasPrefix("No problem found: network,") && !f(wired: true).numbers.contains("Wi-Fi"), "kabel goed")
        let spread = PingStats((1...20).map(Double.init), sent: 20)
        precondition(spread.p95 == 19 && PingStats([1, 2, 3], sent: 3).p95 == nil, "95e percentiel")
        let rep = NetReport(kind: "Wi-Fi", wifi: nil, router: good, internet: net, viaTCP: false, dnsMs: 20, finding: nil,
                            history: [SpeedResult(date: Date(), down: 100, up: 10, ping: 9), SpeedResult(date: Date(), down: 300, up: 30, ping: 8)])
        precondition(rep.fastest?.down == 300 && rep.average?.down == 200 && rep.average?.up == 20, "snelste/gemiddelde")
        // Rapport: wat opvalt, en een heel PDF
        precondition(rep.marks().isEmpty, "rustig netwerk: niets \(rep.marks().map(\.text))")
        var bad = NetReport(kind: "Wi-Fi", wifi: WifiDetail(rssi: -78, noise: -90, rate: 144, channel: 6, band: "2.4 GHz", width: "20 MHz", phy: nil),
                            router: lossy, internet: PingStats([10, 60, 10, 60, 10, 60], sent: 6), viaTCP: false, dnsMs: 350, finding: f(rssi: -80, snr: 12, router: lossy),
                            history: [SpeedResult(date: Date(), down: 20, up: 5, ping: 10, loadedPing: 150, variation: 0.3),
                                      SpeedResult(date: Date(), down: 100, up: 10, ping: 9), SpeedResult(date: Date(), down: 100, up: 10, ping: 9)])
        bad.vpn = true
        bad.liveRouter = [3, 3, 3, 3, 3, 3, 3, 3, 3, 90]
        let bm = bad.marks()
        precondition(bm.first?.text.hasPrefix("Weak Wi-Fi signal (-80 dBm)") == true && bm.first?.level == 2 && bm.last?.text == "A VPN is on: all numbers go through it", "volgorde \(bm.map(\.text))")
        precondition(bm.contains { $0.text == "20% of the replies from the router were lost" && $0.level == 2 } && bm.contains { $0.text == "Weak Wi-Fi signal (-78 dBm)" && $0.level == 2 }
                     && bm.contains { $0.text == "Slow DNS lookups (350 ms)" && $0.level == 2 } && bm.contains { $0.text.hasPrefix("Router: reply times jump to 90 ms") }
                     && bm.contains { $0.text.hasPrefix("Uneven reply times (jitter 50 ms)") } && bm.contains { $0.text == "Delay rises to 150 ms while the line is busy (bufferbloat)" && $0.level == 2 }
                     && bm.contains { $0.text == "The speed was unsteady during the last test" } && bm.contains { $0.text == "The last speed test (20 Mbit/s) is well below the average 73 Mbit/s" }, "marks \(bm.map(\.text))")
        var mixed = NetReport(kind: "Wi-Fi", wifi: nil, router: good, internet: net, viaTCP: false, dnsMs: nil, finding: nil,
                              history: [20, 500, 500].map { SpeedResult(date: Date(), down: $0, up: 5, ping: nil, place: $0 < 100 ? "hotspot" : "home") })
        precondition(mixed.marks().isEmpty, "ander netwerk telt niet mee in het gemiddelde")
        mixed.dnsFailed = true
        precondition(mixed.marks().first?.text.hasPrefix("Name lookups (DNS) fail") == true, "dns weg in het rapport")
        precondition(lookup("192.168.1.1", timeout: 0)?.ip == parseIP("192.168.1.1"), "adres hoeft niet opgezocht")
        let doc = bad.pdf()
        precondition(doc.pageCount >= 2 && doc.data(title: "Network").count > 2000, "netwerk-pdf")
        precondition(NetReport.stats([], PingStats([4, 6], sent: 2))?.avg == 5 && NetReport.stats([1, 2, 3, 4, 5], nil)?.median == 3 && NetReport.stats([], nil) == nil, "stats")
    }
}

/// Snelheidstest-uitslag in de gekozen eenheid (Instellingen › Network): "412 Mbit/s" of "51.5 MB/s".
/// Onder 10 met één decimaal: op een trage lijn maakt dat uit.
func mbitText(_ mbit: Double) -> String {
    UserDefaults.standard.bool(forKey: "speedMB") ? "\(one(mbit / 8)) MB/s" : (mbit < 9.95 && mbit > 0 ? one(mbit) : "\(Int(mbit.rounded()))") + " Mbit/s"
}

// MARK: - Netwerkrapport (PDF voor een helpdesk of provider)
//
// Bewust zonder netwerknaam, BSSID, IP-adressen, gebruikers- of computernaam; vrije tekst gaat door Diag.scrub.

struct NetReport {
    let kind: String?                  // "Wi-Fi", "Ethernet" of de interfacenaam; nil = niet verbonden
    let wifi: WifiDetail?
    let router: PingStats?, internet: PingStats?, viaTCP: Bool, dnsMs: Double?
    let finding: InternetStats.Finding?
    let history: [SpeedResult]         // nieuwste eerst
    var vpn: Bool? = nil, metered: Bool? = nil, ipv6Internet: Bool? = nil
    var linkMbit: Double? = nil        // kabel: afgesproken snelheid
    var liveRouter: [Double] = [], liveInternet: [Double] = []   // live grafiek, één ping per 2 seconden
    var dnsFailed = false
    var date = Date()

    var fastest: (down: Double, up: Double)? {
        history.isEmpty ? nil : (history.map(\.down).max()!, history.map(\.up).max()!)
    }
    var average: (down: Double, up: Double)? {
        guard let d = SpeedMath.mean(history.map(\.down)), let u = SpeedMath.mean(history.map(\.up)) else { return nil }
        return (d, u)
    }

    var kindText: String {
        guard let k = kind else { return L("Not connected") }
        #if os(iOS)
        return k == NetConnection.mobile ? L("Mobile data") : k
        #else
        return k == "Wi-Fi" || k == "Ethernet" ? k : L("Other (\(k))")
        #endif
    }

    /// Antwoordtijden voor de statistiek: de live grafiek als die een paar waarden heeft, anders de test van 10 pings.
    static func stats(_ live: [Double], _ test: PingStats?) -> ReportStats? {
        if live.count >= 5 { return ReportStats.of(live) }
        guard let t = test, let avg = t.avg else { return nil }
        return ReportStats(count: t.got, min: t.min ?? avg, median: avg, avg: avg, p95: t.p95 ?? t.max ?? avg, max: t.max ?? avg)
    }

    /// "Stands out": wat opvalt, belangrijkste eerst.
    func marks() -> [ReportMark] {
        let n = ReportPDF.number
        var m: [ReportMark] = []
        if let f = finding, f.ok == false { m.append(ReportMark(level: 2, text: f.text, detail: f.numbers)) }
        func lost(_ t: PingStats?) -> Int { t.map { $0.sent > 0 ? Int(($0.loss * 100).rounded()) : 0 } ?? 0 }
        if lost(router) > 0 { m.append(ReportMark(level: lost(router) >= 20 ? 2 : 1, text: L("\(lost(router))% of the replies from the router were lost"))) }
        if lost(internet) > 0 { m.append(ReportMark(level: lost(internet) >= 20 ? 2 : 1, text: L("\(lost(internet))% of the pings to the internet were lost"))) }
        if let r = wifi?.rssi, r < -70 {
            m.append(ReportMark(level: r < -75 ? 2 : 1, text: L("Weak Wi-Fi signal (\(r) dBm)"), detail: L("Closer to the router, or fewer walls in between, usually helps.")))
        }
        if dnsFailed, finding?.ok != false { m.append(ReportMark(level: 2, text: L("Name lookups (DNS) fail: try 1.1.1.1 as DNS server in Network settings"))) }
        if let d = dnsMs, d >= 100 { m.append(ReportMark(level: d >= 300 ? 2 : 1, text: L("Slow DNS lookups (\(n(d)) ms)"), detail: L("Websites take longer to start loading."))) }
        for (name, s) in [(L("Router"), Self.stats(liveRouter, router)), ("Internet", Self.stats(liveInternet, internet))] {
            if let s, s.count >= 5, s.max >= max(3 * s.avg, s.avg + 40) {
                m.append(ReportMark(level: 1, text: L("\(name): reply times jump to \(n(s.max)) ms (average \(n(s.avg)) ms)")))
            }
        }
        if let j = internet?.jitter, j >= 30 { m.append(ReportMark(level: 1, text: L("Uneven reply times (jitter \(n(j)) ms): calls and games can stutter"))) }
        if let last = history.first, let idle = last.ping, let busy = last.loadedPing, busy - idle >= 30 {
            m.append(ReportMark(level: busy - idle >= 100 ? 2 : 1, text: L("Delay rises to \(n(busy)) ms while the line is busy (bufferbloat)"), detail: L("Normally \(n(idle)) ms.")))
        }
        if let v = history.first?.variation, v >= 0.25 { m.append(ReportMark(level: 1, text: L("The speed was unsteady during the last test"))) }
        let here = history.filter { $0.place == history.first?.place }   // thuis en hotspot niet door elkaar
        if let last = here.first, here.count >= 3, let avg = SpeedMath.mean(here.map(\.down)), last.down < 0.6 * avg {
            m.append(ReportMark(level: 1, text: L("The last speed test (\(n(last.down)) Mbit/s) is well below the average \(n(avg)) Mbit/s")))
        }
        if vpn == true { m.append(ReportMark(level: 0, text: L("A VPN is on: all numbers go through it"))) }
        return m.enumerated().sorted { $0.element.level != $1.element.level ? $0.element.level > $1.element.level : $0.offset < $1.offset }.map(\.element)
    }

    /// Het rapport: "At a glance" en "Stands out" bovenaan, dan verbinding, Wi-Fi, kwaliteit met de live grafiek, "Find the problem",
    /// snelheidstests en wat de cijfers betekenen. Zelfde opbouw als Windows (windows/src/Fusebox.Core/Reports/NetPdf.cs).
    func pdf() -> ReportPDF {
        let n = ReportPDF.number
        let df = DateFormatter(); df.locale = uiLocale; df.dateStyle = .long; df.timeStyle = .short
        let doc = ReportPDF(title: L("Network report"), subtitle: df.string(from: date) + " · " + kindText, scrub: { Diag.scrub($0) })
        let rs = Self.stats(liveRouter, router), inet = Self.stats(liveInternet, internet)
        let down = ReportStats.of(history.map(\.down)), up = ReportStats.of(history.map(\.up))

        // ---- in één oogopslag: laatste waarde groot, snelste en gemiddelde eronder ----
        var tiles: [ReportTile] = []
        func best(_ b: Double, _ s: ReportStats) -> String { s.count > 1 ? L("fastest \(n(b)) · average \(n(s.avg))") : "" }
        func latest(_ live: [Double], _ t: PingStats?) -> Double? { live.last { $0.isFinite && $0 > 0 } ?? t?.avg }
        if let rs, let l = latest(liveRouter, router) { tiles.append(ReportTile(label: L("Router ping"), value: n(l), unit: "ms", note: best(rs.min, rs))) }
        if let inet, let l = latest(liveInternet, internet) { tiles.append(ReportTile(label: L("Internet ping"), value: n(l), unit: "ms", note: best(inet.min, inet))) }
        if let d = dnsMs { tiles.append(ReportTile(label: L("DNS lookup"), value: n(d), unit: "ms", note: d < 100 ? L("quick") : L("slow"))) }
        if let w = wifi { tiles.append(ReportTile(label: L("Wi-Fi signal"), value: String(w.rssi), unit: "dBm", note: w.word)) }
        if let last = history.first, let down, let up {
            let wf = DateFormatter(); wf.locale = uiLocale; wf.setLocalizedDateFormatFromTemplate("d MMM HH:mm")
            let when = wf.string(from: last.date)
            tiles.append(ReportTile(label: L("Download, \(when)"), value: n(last.down), unit: "Mbit/s", note: best(down.max, down)))
            tiles.append(ReportTile(label: L("Upload, \(when)"), value: n(last.up), unit: "Mbit/s", note: best(up.max, up)))
        }
        if tiles.count < 6, let link = wifi.map({ $0.rate }) ?? linkMbit, link > 0 { tiles.append(ReportTile(label: L("Link speed"), value: n(link), unit: "Mbit/s")) }
        doc.glance(L("At a glance"), subtitle: L("Latest measurement, with the fastest and the average"), tiles)
        let found = marks()
        if !tiles.isEmpty || !found.isEmpty {   // niets gemeten: dan valt er ook niets op
            doc.standsOut(L("Stands out"), subtitle: L("Unusual values, most important first"), found, nothing: L("Nothing unusual: no lost replies, slow lookups or weak signal."))
        }

        // ---- verbinding en Wi-Fi ----
        func yesNo(_ b: Bool) -> String { b ? L("yes") : L("no") }
        var facts: [(key: String, value: String)] = [(key: L("Type"), value: kindText)]
        if let vpn { facts.append((key: "VPN", value: yesNo(vpn))) }
        if let metered { facts.append((key: L("Metered"), value: yesNo(metered))) }
        if let ipv6Internet { facts.append((key: L("IPv6 internet"), value: yesNo(ipv6Internet))) }
        if wifi == nil, let linkMbit, linkMbit > 0 { facts.append((key: L("Link speed"), value: "\(n(linkMbit)) Mbit/s")) }
        doc.section(L("Connection"))
        doc.facts(facts)
        if let w = wifi {
            var wf: [(key: String, value: String)] = [(key: L("Signal"), value: "\(w.rssi) dBm (\(w.word))")]
            if let snr = w.snr { wf.append((key: L("Noise"), value: "\(w.noise) dBm · SNR \(snr) dB")) }
            if w.rate > 0 { wf.append((key: L("Link speed"), value: "\(Int(w.rate)) Mbit/s")) }
            if let ch = w.channel { wf.append((key: L("Channel"), value: String(ch))) }
            if let b = w.band { wf.append((key: L("Band"), value: b)) }
            if let cw = w.width { wf.append((key: L("Channel width"), value: cw)) }
            if let phy = w.phy { wf.append((key: L("Standard"), value: phy)) }
            if let sec = w.security { wf.append((key: L("Security"), value: sec)) }
            doc.section("Wi-Fi")
            doc.facts(wf)
            let rssi = Double(min(max(w.rssi, -90), -30))
            doc.timeline(L("Signal strength (dBm)"), x0: -90, x1: -30, ticks: stride(from: -90, through: -30, by: 10).map { (x: Double($0), label: String($0)) },
                         spans: [(from: -90, to: -70, color: ReportPDF.danger.tint(0.25)), (from: -70, to: -60, color: ReportPDF.warn.tint(0.3)), (from: -60, to: -30, color: ReportPDF.good.tint(0.3))],
                         dots: [(x: rssi, color: ReportPDF.ink)],
                         legend: [(name: L("weak"), color: ReportPDF.danger.tint(0.5)), (name: L("fair"), color: ReportPDF.warn.tint(0.5)), (name: L("good"), color: ReportPDF.good.tint(0.5))])
        }

        // ---- kwaliteit ----
        var rows: [[String]] = []
        for (name, s, test) in [(L("Router"), rs, router), (viaTCP ? L("Internet (TCP)") : "Internet", inet, internet)] {
            guard let s else { if test != nil { rows.append([name, "–", "–", "–", "–", "–", L("no answer")]) }; continue }
            rows.append([name, n(s.min), n(s.avg), n(s.p95), n(s.max), test?.jitter.map(n) ?? "–", test.map { $0.sent > 0 ? "\(Int(($0.loss * 100).rounded()))%" : "–" } ?? "–"])
        }
        if let d = dnsMs { rows.append([L("DNS lookup"), "", n(d), "", "", "", ""]) }
        if !rows.isEmpty || liveRouter.count >= 2 || liveInternet.count >= 2 { doc.section(L("Quality")) }
        doc.table([L("Reply time (ms)"), L("Fastest"), L("Average"), "95%", L("Slowest"), L("Jitter"), L("Lost")], rows, widths: [0.26, 0.12, 0.12, 0.12, 0.12, 0.13, 0.13])
        func points(_ v: [Double]) -> [(x: Double, y: Double)] { v.enumerated().map { (x: Double($0.offset - (v.count - 1)), y: $0.element) } }
        var series: [ReportSeries] = []
        if liveInternet.count >= 2 { series.append(ReportSeries(name: "Internet", color: ReportPDF.accent, points: points(liveInternet), markMax: true)) }
        if liveRouter.count >= 2 {
            let first = series.isEmpty
            series.append(ReportSeries(name: L("Router"), color: RGB.gray(0.45), points: points(liveRouter), fill: first, dashed: !first, markMax: first))
        }
        if let count = series.map({ $0.points.count }).max() {
            var ticks: [(x: Double, label: String)] = []
            var t = -((count - 1) / 15 * 15)
            while t < 0 { ticks.append((x: Double(t), label: String(t))); t += 15 }
            ticks.append((x: 0, label: L("now")))
            doc.chart(L("Reply times, last \(count) measurements"), x0: Double(-(count - 1)), x1: 0, ticks: ticks, yLabel: { n($0) + " ms" }, series,
                      caption: L("About one ping every two seconds while the Network page was open. A lost reply repeats the value before it."))
        }

        // ---- het probleem zoeken ----
        if let f = finding {
            doc.section(L("Find the problem"))
            doc.bullet(f.text, f.ok == false ? ReportPDF.danger : f.ok == true ? ReportPDF.good : ReportPDF.warn, detail: f.numbers)
        }

        // ---- snelheidstests ----
        doc.section(L("Speed tests"))
        if let s = history.first {
            let old = Array(history.reversed())
            let day = DateFormatter(); day.locale = uiLocale; day.setLocalizedDateFormatFromTemplate("d MMM")
            if old.count > 1 {
                doc.bars(L("Last \(old.count) speed tests (Mbit/s)"), labels: old.map { day.string(from: $0.date) },
                         [(name: L("Download"), color: ReportPDF.accent, values: old.map(\.down)), (name: L("Upload"), color: ReportPDF.accent.tint(0.4), values: old.map(\.up))],
                         yLabel: n, valueOnTop: true)
            }
            if let down, let up, down.count > 1 {
                doc.table([L("Speed (Mbit/s)"), L("Last"), L("Fastest"), L("Average"), L("Slowest")],
                          [[L("Download"), n(s.down), n(down.max), n(down.avg), n(down.min)], [L("Upload"), n(s.up), n(up.max), n(up.avg), n(up.min)]],
                          widths: [0.36, 0.16, 0.16, 0.16, 0.16])
            }
            let full = DateFormatter(); full.locale = uiLocale; full.setLocalizedDateFormatFromTemplate("d MMM yyyy HH:mm")
            var lf: [(key: String, value: String)] = [
                (key: L("Last test"), value: full.string(from: s.date) + " · " + (s.kind.map { L("\($0.title) test") } ?? L("single connection"))),
                (key: L("Download"), value: "\(n(s.down)) Mbit/s" + (s.downPeak.map { " " + L("(top \(n($0)))") } ?? "")),
                (key: L("Upload"), value: "\(n(s.up)) Mbit/s" + (s.upPeak.map { " " + L("(top \(n($0)))") } ?? "")),
            ]
            if let p = s.ping { lf.append((key: L("Delay"), value: "\(n(p)) ms" + (s.loadedPing.map { " · " + L("\(n($0)) ms while busy") } ?? ""))) }
            if let a = s.ping, let b = s.loadedPing {
                let x = max(0, b - a)
                lf.append((key: L("Bufferbloat"), value: (x < 30 ? L("none") : x < 100 ? L("some") : L("heavy")) + " (+\(n(x)) ms)"))
            }
            if let v = s.variation { lf.append((key: L("Stability"), value: SpeedMath.stabilityText(v))) }
            doc.facts(lf)
            if history.count > 1 {   // alle tests, nieuwste eerst (de Mac bewaart er tien)
                doc.table([L("Tested"), L("Type"), L("Download"), L("Upload"), L("Delay")],
                          history.map { [full.string(from: $0.date), $0.kind?.title ?? L("single connection"), n($0.down), n($0.up), $0.ping.map { n($0) + " ms" } ?? "–"] },
                          widths: [0.30, 0.22, 0.16, 0.16, 0.16], align: "LLRRR")
            }
        } else {
            doc.paragraph(L("No speed test yet"), color: ReportPDF.soft)
        }

        // ---- wat de cijfers betekenen (zelfde uitleg als de ⓘ in de app) ----
        doc.section(L("What the numbers mean"))
        doc.bullet(L("Latest, fastest, average"), RGB.gray(0.6),
                   detail: L("Latest is the most recent measurement. Fastest is the best one measured. Average is all measurements added up and divided by how many there are."))
        for t in NetTerm.report where (t != .signal && t != .noise) || wifi != nil { doc.bullet(t.title, RGB.gray(0.6), detail: t.text) }

        let day = DateFormatter(); day.locale = uiLocale; day.setLocalizedDateFormatFromTemplate("d MMM yyyy")
        doc.finish(footer: L("Fusebox · Network report · \(day.string(from: date))"), note: L("Contains no network name, addresses, serial numbers or user names."))
        return doc
    }

    /// Schrijft het PDF-bestand (meerdere A4-pagina's). false = schrijven mislukt.
    func writePDF(to url: URL) -> Bool { pdf().write(to: url, title: L("Network report")) }
}
