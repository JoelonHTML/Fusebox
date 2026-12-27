import Foundation
import os

// MARK: - Snelheidstest: meetmotor (zonder scherm, zonder opslag)
// Werkwijze, gelijk aan Windows (windows/src/Fusebox.Platform/Network/SpeedTest.cs):
// 1. Rust: de vertraging is de tijd van een kale TCP-handdruk (geen TLS en geen rekentijd van de server) en het verkeer dat er al was.
// 2. Per richting parallelle verbindingen; zolang meer verbindingen meer snelheid geven komen er bij. De eerste gaan naar
//    Cloudflare, de extra naar Apple (dezelfde server als `networkQuality`), zodat één trage server de uitslag niet bepaalt.
//    Weigert een server, dan gaat die verbinding naar de andere.
// 3. Alleen het vlakke stuk telt: de aanloop wordt uit de meting zelf herkend. Vlak = klaar, dus een rustige lijn is sneller klaar.
// 4. Upload telt wat de netwerkkaart verstuurt. Wat de app aanbiedt verdwijnt eerst in buffers en springt daardoor heen en weer.

enum SpeedKind: String, Codable {
    case quick, full
    var minSecs: Double { self == .quick ? 4 : 8 }      // per richting; eerder klaar kan niet
    var maxSecs: Double { self == .quick ? 8 : 14 }
    var maxStreams: Int { self == .quick ? 8 : 16 }
    var cap: Int64 { self == .quick ? 1_000_000_000 : 3_000_000_000 }   // max bytes per richting
    var title: String { self == .quick ? L("Quick") : L("Full") }
}

/// Eén aflezing: seconden sinds het begin, bytes volgens de app en volgens de netwerkkaart (nil = kaart niet te lezen).
struct SpeedSample { let t: Double, app: Int64, nic: Int64? }

/// Uitslag van één richting.
struct SpeedDirection: Equatable { var mbit: Double, peak: Double, variation: Double?, other: Double, busy: Double? }

/// Rekenwerk op de aflezingen, los van het netwerk.
enum SpeedCurve {
    static let step = 0.5

    /// Mbit/s tussen twee tijden, op de dichtstbijzijnde aflezingen.
    static func rate(_ s: [SpeedSample], _ from: Double, _ to: Double, nic: Bool = false) -> Double? {
        guard let a = s.last(where: { $0.t <= from + 0.001 }) ?? s.first, let b = s.last(where: { $0.t <= to + 0.001 }), b.t > a.t else { return nil }
        let bytes: Int64
        if nic { guard let x = a.nic, let y = b.nic else { return nil }; bytes = y - x } else { bytes = b.app - a.app }
        return Double(max(0, bytes)) * 8 / (b.t - a.t) / 1e6
    }

    /// Snelheid per halve seconde vanaf `from`.
    static func rates(_ s: [SpeedSample], from: Double = 0, nic: Bool = false) -> [Double] {
        guard let end = s.last?.t else { return [] }
        return stride(from: from, through: end - step + 0.05, by: step).compactMap { rate(s, $0, $0 + step, nic: nic) }
    }

    /// Einde van de aanloop: de eerste halve seconde op 90% van de mediaan van de tweede helft. Hooguit de halve meting.
    static func rampEnd(_ s: [SpeedSample], nic: Bool = false) -> Double {
        let r = rates(s, nic: nic)
        guard r.count > 3, let level = SpeedMath.median(Array(r.suffix(r.count / 2))), let i = r.firstIndex(where: { $0 >= 0.9 * level }) else { return 0 }
        return Double(min(max(i, 1), r.count / 2)) * step
    }

    /// Vlak: de laatste twee seconden schelen minder dan `within`, en er zat sinds de aanloop geen hapering in.
    static func isFlat(_ s: [SpeedSample], within: Double, nic: Bool = false) -> Bool {
        guard let end = s.last?.t, end >= 2, let a = rate(s, end - 2, end - 1, nic: nic), let b = rate(s, end - 1, end, nic: nic), max(a, b) > 0 else { return false }
        return abs(a - b) / max(a, b) < within && (SpeedMath.variation(rates(s, from: rampEnd(s, nic: nic), nic: nic)) ?? 0) < 0.1
    }

    /// Gemiddelde van de middelste helft: één hapering of piek bepaalt de uitslag niet.
    static func typical(_ v: [Double]) -> Double? {
        let s = v.sorted(), cut = s.count / 4
        return SpeedMath.mean(Array(s.dropFirst(cut).dropLast(cut)))
    }

    /// Aandeel nuttige bytes in wat de kaart telt (kopregels eraf): gemeten tijdens de download, waar de app-telling precies is.
    static func payload(_ s: [SpeedSample]) -> Double {
        let from = rampEnd(s)
        guard let end = s.last?.t, let app = rate(s, from, end), let nic = rate(s, from, end, nic: true), nic > 0, (0.9...1).contains(app / nic) else { return 0.955 }
        return app / nic
    }

    /// Uitslag. `background`: Mbit/s dat vooraf al over de lijn ging (zelfde richting); alleen om te melden, want het kan net gestopt zijn. nil = de verbinding viel stil of er kwam niets.
    static func result(_ s: [SpeedSample], upload: Bool, payload: Double, background: Double, busy: [Double], streams: Int = 0) -> SpeedDirection? {
        guard let last = s.last, let first = rate(s, rampEnd(s), last.t) else { return nil }
        let end = last.t
        // De kaart telt alles op de lijn. Klopt die niet met de app (ander verkeer, of een kaart die niet meetelt), dan geldt de app.
        var useNic = false
        if upload, let n = rate(s, rampEnd(s), end, nic: true), let nic = last.nic {
            // Trage lijn: per verbinding biedt de app meteen zo'n 2 MB aan en staat dan lang stil. Past het verschil in die buffers, dan klopt de kaart.
            let sent = Double(nic) * payload, app = Double(last.app)
            useNic = first > 0 && (0.75...1.2).contains(n * payload / first)
                || (0.02 * app...1.02 * app).contains(sent) && app - sent <= Double(streams) * 2_500_000
        }
        guard useNic || first > 0 else { return nil }
        let from = rampEnd(s, nic: useNic)
        let scale = useNic ? payload : 1
        guard let raw = rate(s, from, end, nic: useNic) else { return nil }
        let steps = rates(s, from: from, nic: useNic).map { $0 * scale }
        let mbit = typical(steps) ?? raw * scale
        // Stilgevallen: de laatste twee seconden nog geen twintigste van wat het was
        guard mbit > 0.05, let tail = rate(s, max(from, end - 2), end, nic: useNic), tail > (useNic ? raw : first) / 20 else { return nil }
        let seconds = zip(steps, steps.dropFirst()).map { ($0 + $1) / 2 }
        let during = rate(s, from, end, nic: true).map { max(0, $0 * payload - first) } ?? 0
        // Tijdens een upload is het verschil deels buffer: dan telt alleen wat er vooraf al liep
        return SpeedDirection(mbit: mbit, peak: max(mbit, seconds.max() ?? mbit), variation: SpeedMath.variation(seconds),
                              other: upload ? background : max(background, during), busy: SpeedMath.median(busy))
    }

    static func selfTest() {
        // Aanloop van 1 s, dan vlak 100 Mbit/s (12,5 MB/s); de kaart telt 5% kopregels mee
        func line(_ secs: Double, _ f: (Double) -> Double, nic: (Double) -> Double) -> [SpeedSample] {
            var a = 0.0, n = 0.0, out = [SpeedSample(t: 0, app: 0, nic: 0)]
            for i in 1...Int(secs * 10) { let t = Double(i) / 10; a += f(t) * 12_500; n += nic(t) * 12_500; out.append(SpeedSample(t: t, app: Int64(a), nic: Int64(n))) }
            return out
        }
        let ramp = { (t: Double) in t <= 1 ? 20.0 : 100 }
        let down = line(6, ramp, nic: { ramp($0) / 0.95 })
        precondition(rampEnd(down) == 1 && isFlat(down, within: 0.02), "aanloop herkend")
        precondition(abs(payload(down) - 0.95) < 0.001, "aandeel nuttige bytes")
        let d = result(down, upload: false, payload: payload(down), background: 0, busy: [20, 40, 30])!
        precondition(abs(d.mbit - 100) < 0.1 && d.variation! < 0.01 && d.busy == 30 && d.other < 0.1, "vlakke download \(d)")
        // Upload: de app springt (buffers), de kaart is vlak
        let up = result(line(6, { Int($0 * 10) % 10 < 5 ? 150 : 50 }, nic: { _ in 100 / 0.95 }), upload: true, payload: 0.95, background: 0, busy: [])!
        precondition(abs(up.mbit - 100) < 1 && up.peak < 102 && up.busy == nil, "upload volgens de kaart \(up)")
        // Eén hapering van een halve seconde: nog niet klaar, en de uitslag blijft de gewone snelheid
        let hiccup = line(6, { (3.0...3.5).contains($0) ? 10 : 100 }, nic: { _ in 0 })
        precondition(!isFlat(hiccup, within: 0.03) && abs(result(hiccup, upload: false, payload: 0.95, background: 0, busy: [])!.mbit - 100) < 0.5, "hapering")
        // Kaart telt niet mee of telt veel ander verkeer: dan de app
        precondition(abs(result(line(6, { _ in 100 }, nic: { _ in 0 }), upload: true, payload: 0.95, background: 0, busy: [])!.mbit - 100) < 0.1, "kaart doet niet mee")
        precondition(abs(result(line(6, { _ in 100 }, nic: { _ in 300 }), upload: true, payload: 0.95, background: 0, busy: [])!.mbit - 100) < 0.1, "ander verkeer")
        precondition(result(line(6, { $0 < 2 ? 50 : 0 }, nic: { $0 < 2 ? 50 : 0 }), upload: true, payload: 0.95, background: 0, busy: []) == nil, "stilgevallen is geen uitslag")
        // Trage upload (1 Mbit/s): de app biedt in één keer 8 MB aan en staat dan stil; de kaart laat zien dat het gewoon doorloopt
        let slow: [SpeedSample] = (0...80).map { (i: Int) -> SpeedSample in
            SpeedSample(t: Double(i) / 10, app: i == 0 ? 0 : 8_400_000, nic: Int64(i) * 13_158)
        }
        precondition(abs((result(slow, upload: true, payload: 0.95, background: 0, busy: [], streams: 4)?.mbit ?? 0) - 1) < 0.05, "trage upload")
        let dead = slow.map { SpeedSample(t: $0.t, app: $0.app, nic: min($0.nic!, 400_000)) }
        precondition(result(dead, upload: true, payload: 0.95, background: 0, busy: [], streams: 4) == nil, "trage upload valt stil")
        precondition(result([SpeedSample(t: 0, app: 0, nic: nil)], upload: false, payload: 0.95, background: 0, busy: []) == nil && !isFlat([], within: 1), "leeg")
    }
}

/// Alle verbindingen van één richting. Callbacks komen binnen op achtergrondwachtrijen (niets per stukje op main).
final class SpeedMeter: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    enum Server: CaseIterable { case cloudflare, apple
        var other: Server { self == .cloudflare ? .apple : .cloudflare }
        var down: URL { URL(string: self == .cloudflare ? "https://speed.cloudflare.com/__down?bytes=50000000"   // Cloudflare weigert vanaf 100 MB per verzoek
                                                        : "https://mensura.cdn-apple.com/api/v1/gm/large")! }
        var up: URL { URL(string: self == .cloudflare ? "https://speed.cloudflare.com/__up" : "https://mensura.cdn-apple.com/api/v1/gm/slurp")! }
    }
    private struct Stream { let session: URLSession; var server: Server; var refused = false }

    /// Willekeurige bytes: een VPN of proxy die inpakt kan er niets van winnen.
    static func block() -> Data { var d = Data(count: 20_000_000); d.withUnsafeMutableBytes { arc4random_buf($0.baseAddress!, $0.count) }; return d }

    private let upload: Data?, cap: Int64, lock = NSLock()
    private var streams: [ObjectIdentifier: Stream] = [:], total: Int64 = 0, stopped = false, alive = 0, lastError: Error?

    /// `upload`: het te versturen blok, nil = download.
    init(upload: Data?, cap: Int64) { self.upload = upload; self.cap = cap }

    var bytes: Int64 { lock.withLock { total } }
    var count: Int { lock.withLock { streams.count } }
    var finished: Bool { lock.withLock { stopped || alive == 0 || total >= cap } }
    var error: Error? { lock.withLock { lastError } }
    /// Alle verbindingen vielen weg vóór het einde: wat er dan ligt is een halve meting.
    var broken: Bool { lock.withLock { !stopped && alive == 0 && total < cap } }

    /// Eén stroom = één eigen sessie (eigen TCP-verbinding; HTTP/2 zou alles over één verbinding sturen).
    func add(_ server: Server) {
        let s = Self.session(timeout: 15, delegate: self)
        lock.withLock {
            guard !stopped else { s.invalidateAndCancel(); return }
            streams[ObjectIdentifier(s)] = Stream(session: s, server: server)
            alive += 1
            request(s, server)
        }
    }

    func shutdown() { lock.withLock { stopped = true; streams.values.forEach { $0.session.invalidateAndCancel() } } }

    /// Alleen onder het slot: zo kan `shutdown` nooit tussen de controle en het nieuwe verzoek vallen (taak op een opgeheven sessie = crash).
    private func request(_ s: URLSession, _ server: Server) {
        if let upload {
            var r = URLRequest(url: server.up)
            r.httpMethod = "POST"
            r.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
            s.uploadTask(with: r, from: upload).resume()
        } else { s.dataTask(with: server.down).resume() }
    }

    func urlSession(_ s: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        // Een foutpagina is geen meting; het antwoord op een upload ook niet
        if upload == nil, (dataTask.response as? HTTPURLResponse)?.statusCode == 200 { lock.withLock { total += Int64(data.count) } }
    }
    func urlSession(_ s: URLSession, task: URLSessionTask, didSendBodyData sent: Int64, totalBytesSent: Int64, totalBytesExpectedToSend: Int64) { lock.withLock { total += sent } }
    func urlSession(_ s: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let status = (task.response as? HTTPURLResponse)?.statusCode
        lock.withLock {
            guard !stopped, let st = streams[ObjectIdentifier(s)] else { return }
            if error == nil, status == 200 { return request(s, st.server) }   // volgende stuk op dezelfde verbinding
            lastError = error ?? URLError(.badServerResponse)
            if st.refused { alive -= 1; return }                               // beide servers willen niet: deze stroom stopt
            streams[ObjectIdentifier(s)] = Stream(session: s, server: st.server.other, refused: true)
            request(s, st.server.other)
        }
    }

    static func session(timeout: Double, delegate: URLSessionDelegate? = nil) -> URLSession {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = timeout
        cfg.waitsForConnectivity = false
        cfg.urlCache = nil
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: cfg, delegate: delegate, delegateQueue: nil)
    }
}

/// Kale TCP-handdruk met de testserver, in ms.
struct SpeedProbe: Sendable {
    private let addr: sockaddr_storage, len: socklen_t

    init?(host: String) {
        var hints = addrinfo(), list: UnsafeMutablePointer<addrinfo>?
        hints.ai_socktype = SOCK_STREAM
        hints.ai_flags = AI_ADDRCONFIG
        guard getaddrinfo(host, "443", &hints, &list) == 0 else { return nil }
        defer { freeaddrinfo(list) }
        var next = list
        while let a = next {   // het eerste adres dat antwoordt (IPv6 kan er zijn zonder te werken)
            var s = sockaddr_storage()
            memcpy(&s, a.pointee.ai_addr, Int(a.pointee.ai_addrlen))
            if Self.connect(s, a.pointee.ai_addrlen, timeout: 1500) != nil { addr = s; len = a.pointee.ai_addrlen; return }
            next = a.pointee.ai_next
        }
        return nil
    }

    func ms() -> Double? { Self.connect(addr, len, timeout: 2000) }

    private static func connect(_ to: sockaddr_storage, _ len: socklen_t, timeout: Int32) -> Double? {
        let fd = socket(Int32(to.ss_family), SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        _ = fcntl(fd, F_SETFL, O_NONBLOCK)
        let t0 = DispatchTime.now().uptimeNanoseconds
        var to = to
        let r = withUnsafePointer(to: &to) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(fd, $0, len) } }
        guard r == 0 || errno == EINPROGRESS else { return nil }
        var p = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0), err: Int32 = 0, size = socklen_t(MemoryLayout<Int32>.size)
        guard poll(&p, 1, timeout) == 1, getsockopt(fd, SOL_SOCKET, SO_ERROR, &err, &size) == 0, err == 0 else { return nil }
        return Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e6
    }
}

/// Tellers van de netwerkkaart (64 bits, gaan niet rond zoals if_data).
struct NicCounter {
    #if os(macOS)
    let index: Int32
    init?(_ iface: String?) { guard let iface, case let i = if_nametoindex(iface), i > 0 else { return nil }; index = Int32(i) }

    func read() -> (down: Int64, up: Int64)? {
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, index], len = 0
        guard sysctl(&mib, 6, nil, &len, nil, 0) == 0, len >= MemoryLayout<if_msghdr2>.size else { return nil }
        var buf = [UInt8](repeating: 0, count: len)
        guard sysctl(&mib, 6, &buf, &len, nil, 0) == 0, len >= MemoryLayout<if_msghdr2>.size else { return nil }
        return buf.withUnsafeBytes { p in
            let m = p.loadUnaligned(as: if_msghdr2.self)
            return Int32(m.ifm_type) == RTM_IFINFO2 ? (Int64(bitPattern: m.ifm_data.ifi_ibytes), Int64(bitPattern: m.ifm_data.ifi_obytes)) : nil
        }
    }
    #else   // iPhone: deze tellers bestaan daar niet; dan geldt de telling van de app
    init?(_ iface: String?) { nil }
    func read() -> (down: Int64, up: Int64)? { nil }
    #endif
}

enum SpeedTest {
    struct Outcome { var down: SpeedDirection, up: SpeedDirection, ping: Double?, jitter: Double? }
    struct Stalled: Error { let upload: Bool }

    /// Hele test. `report`: (richting: nil = rust, false = download, true = upload; Mbit/s nu; voortgang 0…1; verbindingen).
    static func run(_ kind: SpeedKind, iface: String?, report: @escaping @Sendable (Bool?, Double?, Double, Int) async -> Void) async throws -> Outcome {
        let nic = NicCounter(iface)
        await report(nil, nil, 0, 0)
        // Rust: handdrukken, en intussen het verkeer dat er al is
        let before = nic?.read(), t0 = Date()
        let probe = await Task.detached { SpeedProbe(host: "speed.cloudflare.com") }.value
        var idle: [Double] = []
        for _ in 0..<(kind == .quick ? 12 : 20) {
            if let probe, let ms = await Task.detached(operation: { probe.ms() }).value { idle.append(ms) }
            try await Task.sleep(for: .milliseconds(60))
        }
        let secs = -t0.timeIntervalSinceNow, after = nic?.read()
        func background(_ a: Int64?, _ b: Int64?) -> Double { a.flatMap { a in b.map { Double(max(0, $0 - a)) * 8 / secs / 1e6 } } ?? 0 }

        let d = try await transfer(kind, block: nil, nic: nic, probe: probe, report: report)
        let payload = SpeedCurve.payload(d.samples)
        guard let down = SpeedCurve.result(d.samples, upload: false, payload: payload, background: background(before?.down, after?.down), busy: d.busy) else { throw d.error ?? Stalled(upload: false) }
        let u = try await transfer(kind, block: SpeedMeter.block(), nic: nic, probe: probe, report: report)
        guard let up = SpeedCurve.result(u.samples, upload: true, payload: payload, background: background(before?.up, after?.up), busy: u.busy, streams: u.streams) else { throw u.error ?? Stalled(upload: true) }
        let jitter = zip(idle, idle.dropFirst()).map { abs($0 - $1) }
        return Outcome(down: down, up: up, ping: SpeedMath.median(idle), jitter: SpeedMath.mean(jitter))
    }

    private static func transfer(_ kind: SpeedKind, block: Data?, nic: NicCounter?, probe: SpeedProbe?,
                                 report: @escaping @Sendable (Bool?, Double?, Double, Int) async -> Void) async throws -> (samples: [SpeedSample], busy: [Double], streams: Int, error: Error?) {
        let upload = block != nil, meter = SpeedMeter(upload: block, cap: kind.cap)
        let clock = ContinuousClock(), start = clock.now
        func now() -> Double { let c = (clock.now - start).components; return Double(c.seconds) + Double(c.attoseconds) / 1e18 }
        let base = nic?.read()
        func sample() -> SpeedSample {
            let n = nic?.read()
            return SpeedSample(t: now(), app: meter.bytes, nic: base.flatMap { b in n.map { upload ? $0.up - b.up : $0.down - b.down } })
        }
        // Vertraging terwijl de lijn vol zit; de eerste 1,5 s (aanloop) telt niet mee
        let pinger = Task.detached { () -> [Double] in
            var out: [Double] = []
            try? await Task.sleep(for: .seconds(1.5))
            while !Task.isCancelled, let probe { if let ms = probe.ms(), !Task.isCancelled { out.append(ms) }; try? await Task.sleep(for: .milliseconds(150)) }
            return out
        }
        defer { pinger.cancel(); meter.shutdown() }
        for _ in 0..<4 { meter.add(.cloudflare) }
        var samples = [SpeedSample(t: 0, app: 0, nic: base == nil ? nil : 0)], lastAdd = 0.0, before = 0.0, growing = true, shown = 0.0
        while true {
            try await Task.sleep(for: .milliseconds(100))
            let s = sample(), t = s.t
            samples.append(s)
            // Elke seconde: gaven de vorige extra verbindingen meer? Dan nog vier erbij
            if growing, t - lastAdd >= 1, meter.count < kind.maxStreams, let r = SpeedCurve.rate(samples, t - 0.6, t) {
                if r > before * 1.1 { for _ in 0..<4 { meter.add(.apple) }; before = r; lastAdd = t } else { growing = false }
            }
            if t - shown >= 0.25 {
                shown = t
                await report(upload, SpeedCurve.rate(samples, max(0, t - 1), t, nic: upload && s.nic != nil), 0.5 * min(1, t / kind.maxSecs) + (upload ? 0.5 : 0), meter.count)
            }
            if meter.finished || t >= kind.maxSecs || (t >= kind.minSecs && t - lastAdd >= 2 && SpeedCurve.isFlat(samples, within: 0.03, nic: upload && s.nic != nil)) { break }
        }
        if meter.broken { throw meter.error ?? Stalled(upload: upload) }
        pinger.cancel(); meter.shutdown()
        return (samples, await pinger.value, meter.count, meter.error)
    }
}
