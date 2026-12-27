import SwiftUI

// MARK: - Detail van één meting (klik op een kaart op de Live-pagina)
//
// Zelfde venster, zelfde grootte: grote waarde (procent én echte waarde), grafiek met periodekeuze,
// min/gem/max en alles wat er per meting bij hoort. Terug met de pijl of Esc.

struct MetricDetail: View {
    @EnvironmentObject var meter: Meter
    @Environment(\.theme) private var theme
    let metric: Metric
    var focus: Peak? = nil                             // geopend via een piek: die aanwijzen
    let close: () -> Void
    @State private var range = TimeRange.fiveMin
    @State private var selected: String?               // aangeklikte piek in de lijst → oplichten in de grafiek
    @State private var height: CGFloat = 400
    @State private var battery: Diag.Battery?          // gezondheid: één keer ophalen bij openen
    @AppStorage("shortMinutes") private var shortMinutes = 5   // zodat "5 min" meteen klopt na wijzigen
    @AppStorage("cpuGraph") private var cpuGraph = "usage"
    @AppStorage("gpuGraph") private var gpuGraph = "usage"
    @AppStorage("batGraph") private var batGraph = "usage"
    private var graphTemp: Bool { (metric == .cpu ? cpuGraph : metric == .gpu ? gpuGraph : metric == .battery ? batGraph : "") == "temp" }

    var body: some View {
        let s = meter.latest, h = meter.samples(range)
        let r = metric.row(s, h, abs: false)
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                header
                headline(s, r)
                Picker("", selection: $range) {
                    ForEach(TimeRange.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden()
                card {
                    if r.values.count > 1 {
                        SparkView(values: r.values, second: r.second, top: r.top, bottom: r.bottom, fill: 1, axis: nil, glides: false)
                            .id(range)   // andere periode: niet laten glijden maar meteen tekenen
                            .overlay { highlight(h) }
                            .padding(.top, PeakHover.band)   // vaste strook boven de grafiek voor het label
                            .overlay { PeakHover(ctx: PeakContext(metric: metric, watch: meter.peaks, times: h.map(\.time)), values: r.values, second: r.second,
                                                 full: true, temp: r.graphIsTemp, color: theme.rowStyle == .blocks ? .white : theme.accent) }
                    } else {
                        Text("Collecting data…").font(theme.label(12)).foregroundStyle(theme.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
                .frame(height: max(110, height * 0.34))
                stats(r)
                if !metric.peakKinds.isEmpty { peakList(h) }
                extras(s, h)
                if MoreInfo.available(metric) { MoreDetails(metric: metric, sample: s) }
            }
            .padding(.horizontal, 14).padding(.bottom, 14)
        }
        .clipped()   // niet onder de doorzichtige werkbalk doorschuiven (dan verdwijnen de tab-iconen)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
        .background { Button("", action: close).keyboardShortcut(.cancelAction).hidden() }   // Esc = terug
        .task { if metric == .battery { battery = await Task.detached { Diag.battery() }.value } }
        .onAppear {
            guard let f = focus else { return }
            let ago = Date().timeIntervalSince(f.start)
            range = ago < Double(TimeRange.shortMinutes * 60) - 10 ? .fiveMin : ago < 3590 ? .hour : .today
            selected = f.id
        }
    }

    // MARK: Kop en hoofdwaarde

    private var header: some View {
        HStack(spacing: 8) {
            Button(action: close) {
                Label("Back", systemImage: "chevron.left").labelStyle(.iconOnly).font(.system(size: 13, weight: .semibold))
                    .frame(width: 26, height: 26).contentShape(.rect)
            }
            .buttonStyle(.borderless).help("Back to Live (Esc)")
            // Smal venster: korte naam ("CPU") i.p.v. een titel over twee regels
            ViewThatFits(in: .horizontal) {
                Text(metric.title).lineLimit(1)
                Text(metric.abbr).lineLimit(1)
            }
            .font(theme.label(15).weight(.semibold)).foregroundStyle(theme.text)
            Spacer()
        }
    }

    /// Groot getal + de andere vorm eronder (procent én echte waarde, geen keuze nodig).
    private func headline(_ s: Sample, _ r: MetricRowData) -> some View {
        let (main, unit, other) = values(s, r)
        return VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                ChangingText(text: main, ready: !meter.recent.isEmpty, alignment: .leading)
                    .font(theme.number(r.valueSize <= 16 ? 26 : 44)).foregroundStyle(theme.onRow())
                    .lineLimit(1).minimumScaleFactor(0.5)
                if !unit.isEmpty { Text(unit).font(theme.number(18)).foregroundStyle(theme.onRow(true)) }
                Spacer(minLength: 0)
                if !r.side.isEmpty { Text(r.side).font(theme.number(18)).foregroundStyle(theme.onRow(true)) }
            }
            if !other.isEmpty { Text(other).font(theme.number(14)).foregroundStyle(theme.onRow(true)) }
        }
    }

    private func values(_ s: Sample, _ r: MetricRowData) -> (String, String, String) {
        let n = ProcessInfo.processInfo.activeProcessorCount
        switch metric {
        case .cpu: return (pct(s.cpu), "", L("\(one(s.cpu / 100 * Double(n))) of \(n) cores busy"))
        case .ram: return (one(s.ramUsedGB), "GB", L("\(pct(s.ram)) of \(Int(ramTotal.rounded())) GB"))
        case .ssd:
            let used = s.diskTotalGB > 0 ? (1 - s.diskFreeGB / s.diskTotalGB) * 100 : 0
            return ("\(Int(s.diskFreeGB))", L("GB free"), L("\(pct(used)) used of \(Int(s.diskTotalGB)) GB"))
        default: return (r.value, r.unit, r.detail)
        }
    }

    // MARK: Statistiek over de periode

    private func stats(_ r: MetricRowData) -> some View {
        let v = r.values
        let avg = v.isEmpty ? 0 : v.reduce(0, +) / Double(v.count)
        return HStack(spacing: 8) {
            stat(L("Min"), v.min().map(fmt) ?? "–")
            stat(L("Average"), v.isEmpty ? "–" : fmt(avg))
            stat(L("Max"), v.max().map(fmt) ?? "–")
        }
    }

    private func stat(_ label: String, _ value: String) -> some View {
        card {
            VStack(alignment: .leading, spacing: 2) {
                Text(label).font(theme.label(11)).foregroundStyle(theme.onRow(true)).lineLimit(1).minimumScaleFactor(0.6)   // nooit afbreken ("Averag/e")
                Text(value).font(theme.number(16)).foregroundStyle(theme.onRow()).lineLimit(1).minimumScaleFactor(0.6)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: Pieken

    /// Pieken in de gekozen periode, nieuwste eerst; klik = oplichten in de grafiek.
    private func peakList(_ h: [Sample]) -> some View {
        let list = Array(meter.peaks.peaks(metric, since: h.first?.time).reversed())
        return card {
            VStack(alignment: .leading, spacing: 6) {
                Text("Peaks").font(theme.label(11)).foregroundStyle(theme.onRow(true))
                if list.isEmpty { Text("No peaks in this period").font(theme.label(12)).foregroundStyle(theme.secondary) }
                ForEach(list.prefix(12)) { p in
                    Button { selected = selected == p.id ? nil : p.id } label: {
                        HStack(spacing: 8) {
                            Text(Peaks.clock.string(from: p.at)).font(theme.number(12)).foregroundStyle(theme.onRow())
                            Text(Peaks.length(p.seconds)).font(theme.number(12)).foregroundStyle(theme.onRow(true))
                            Text((metric == .cpu ? p.kind.title + " " : "") + p.kind.format(p.top)).font(theme.number(12)).foregroundStyle(theme.onRow())
                            Spacer(minLength: 6)
                            Text(p.cause ?? "–").font(theme.label(12)).foregroundStyle(theme.onRow(true)).lineLimit(1).truncationMode(.middle)
                        }
                        .padding(.vertical, 2).padding(.horizontal, 4)
                        .background(selected == p.id ? theme.accent.opacity(0.18) : .clear, in: .rect(cornerRadius: 4))
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .help("Show in the graph")
                }
            }
        }
    }

    /// De aangeklikte piek als band in de grafiek (punten liggen op gelijke afstand, net als in de grafiek zelf).
    @ViewBuilder private func highlight(_ h: [Sample]) -> some View {
        let times = h.map(\.time)
        if let id = selected, times.count > 1, let p = meter.peaks.peaks(metric, since: times.first).first(where: { $0.id == id }),
           let a = Peaks.index(of: p.start, in: times), let b = Peaks.index(of: p.end, in: times) {
            GeometryReader { g in
                let step = g.size.width / CGFloat(times.count - 1)
                let x = CGFloat(a) * step, w = max(CGFloat(b - a) * step, 4)
                Rectangle().fill(theme.accent.opacity(0.22)).frame(width: w).offset(x: min(x - 2, g.size.width - w))
            }
            .allowsHitTesting(false)
        }
    }

    // MARK: Per meting

    @ViewBuilder private func extras(_ s: Sample, _ h: [Sample]) -> some View {
        // "Downloaded (today)"; uren en minuten zoals vertaald (Duits: "1 Stunde", met hoofdletter)
        let period = range == .today ? range.title.lowercased() : range.title
        let span = range == .today ? meter.runningSpan : nil   // de lopende minuut telt voor de tijd die gemeten is
        switch metric {
        case .cpu:
            if !s.cores.isEmpty {
                card {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(coreText).font(theme.label(11)).foregroundStyle(theme.onRow(true))
                        CoreBars(values: s.cores, split: Sampler.efficiencyCores, wide: true).frame(height: 54)
                        HStack(spacing: 3) {   // procent per kern onder de staafjes
                            ForEach(s.cores.indices, id: \.self) { i in
                                Text("\(Int(s.cores[i].rounded()))").font(theme.number(9)).foregroundStyle(theme.onRow(true))
                                    .frame(maxWidth: .infinity).lineLimit(1).minimumScaleFactor(0.5)
                                    .padding(.leading, i == Sampler.efficiencyCores && i > 0 ? 8 : 0)
                            }
                        }
                    }
                }
            }
            let procs = meter.minuteApps.apps.reduce(0) { $0 + $1.pids.count }
            facts([(L("Hottest core"), deg(s.temp).ifEmpty("–")),
                   (L("Load average (1 · 5 · 15 min)"), loadAverage),
                   (L("Running since restart"), uptime),
                   (L("Processes"), procs > 0 ? "\(procs)" : "–")])
            topApps(L("Busiest apps (last minute)"), sort: { $0.cpu > $1.cpu }) { pct($0.cpu) }
        case .gpu:
            facts([(L("Load"), pct(s.gpu)), (L("Temperature"), deg(s.gpuTemp).ifEmpty("–")),
                   (L("Processor temperature"), deg(s.temp).ifEmpty("–"))])
            topApps(L("Most power-hungry apps (last minute)"), sort: { $0.energyW > $1.energyW }) { String(format: "%.1f W", $0.energyW) }
        case .ram:
            facts([(L("In use"), "\(one(s.ramUsedGB)) GB · \(pct(s.ram))"),
                   (L("Free"), "\(one(max(ramTotal - s.ramUsedGB, 0))) GB · \(pct(100 - s.ram))"),
                   (L("Installed"), "\(Int(ramTotal.rounded())) GB"),
                   (L("Memory pressure"), s.pressure >= 4 ? L("Critical") : s.pressure == 2 ? L("High") : L("Normal")),
                   (L("Swap (memory on the SSD)"), "\(one(s.swapGB)) GB")])
            topApps(L("Biggest apps (last minute)"), sort: { $0.memGB > $1.memGB }) { "\(one($0.memGB)) GB" }
        case .net:
            facts([(L("Download now"), netRate(s.down)), (L("Upload now"), netRate(s.up)),
                   (L("Response time"), s.pingMs.map { "\(Int($0.rounded())) ms" } ?? "–"),
                   (L("Downloaded (\(period))"), bytes(total(h, \.down, lastSpan: span))),
                   (L("Uploaded (\(period))"), bytes(total(h, \.up, lastSpan: span))),
                   (L("Fastest download"), netRate(h.map(\.down).max() ?? 0)),
                   (L("Fastest upload"), netRate(h.map(\.up).max() ?? 0))] + (LinkRate.fact.map { [$0] } ?? []))
        case .ssd:
            let used = max(s.diskTotalGB - s.diskFreeGB, 0), frac = s.diskTotalGB > 0 ? used / s.diskTotalGB : 0
            card {
                VStack(alignment: .leading, spacing: 6) {
                    Text("\(Int(used)) GB used · \(Int(s.diskFreeGB)) GB free").font(theme.label(11)).foregroundStyle(theme.onRow(true))
                    Capsule().fill(theme.accent.opacity(0.15)).frame(height: 10)
                        .overlay(alignment: .leading) { GeometryReader { g in Capsule().fill(theme.accent).frame(width: g.size.width * frac) } }
                }
            }
            facts([(L("Size"), "\(Int(s.diskTotalGB)) GB"), (L("Used"), "\(Int(used)) GB · \(pct(frac * 100))"),
                   (L("Free"), "\(Int(s.diskFreeGB)) GB · \(pct(100 - frac * 100))"),
                   (L("Reading now"), rate(s.diskRead)), (L("Writing now"), rate(s.diskWrite)),
                   (L("Swap"), "\(one(s.swapGB)) GB")])
        case .io:
            facts([(L("Reading now"), rate(s.diskRead)), (L("Writing now"), rate(s.diskWrite)),
                   (L("Read (\(period))"), bytes(total(h, \.diskRead, lastSpan: span))),
                   (L("Written (\(period))"), bytes(total(h, \.diskWrite, lastSpan: span))),
                   (L("Fastest read"), rate(h.map(\.diskRead).max() ?? 0)),
                   (L("Fastest write"), rate(h.map(\.diskWrite).max() ?? 0))])
            topApps(L("Busiest on the SSD (last minute)"), sort: { $0.diskRead + $0.diskWrite > $1.diskRead + $1.diskWrite }) { rate($0.diskRead + $0.diskWrite) }
        case .battery:
            let power = s.battery == nil ? "–" : s.charging ? L("Charging") : s.onAC ? L("Power adapter") : L("On battery")
            // Aan de lader zonder te laden (vol, oplaadlimiet) of geen accu: er is geen tijd tot vol of leeg
            let time = s.battery == nil || (s.onAC && !s.charging) ? [] :
                [(s.charging ? L("Full in") : L("Time left"), s.batteryMinutes.map { duration($0) + (s.batteryLearned ? L(" (learned from your use)") : "") } ?? "–")]
            facts([(L("Charge"), s.battery.map(pct) ?? "–"), (L("Power"), power)] + time + [
                   (L("Health"), battery?.condition ?? battery?.health ?? "–"),
                   (L("Charge cycles"), battery?.cycles.map { L("\($0) of ~\(battery?.designCycles ?? 1000)") } ?? "–"),
                   (L("Capacity"), battery?.capacity.map { L("\($0)% of new") } ?? "–"),
                   (L("Screen brightness"), s.brightness.map { brightnessText($0, s) } ?? "–")])
            topApps(L("Most power-hungry apps (last minute)"), sort: { $0.energyW > $1.energyW }) { String(format: "%.1f W", $0.energyW) }
        case .fan:
            facts(s.fans.enumerated().map { i, f in (L("Fan \(i + 1)"), "\(Int(f.rpm.rounded())) rpm (\(Int(f.min))–\(Int(f.max)))") }
                  + [(L("Control"), s.fans.contains(where: \.forced) ? "Fusebox" : L("macOS (automatic)")),
                     (L("Processor temperature"), deg(s.temp).ifEmpty("–"))])
        }
    }

    private func facts(_ rows: [(String, String)]) -> some View { Facts(rows: rows) }

    /// "80%", en zodra Fusebox geleerd heeft wat helderheid jouw accu kost (op de accu): wat 10% dimmer oplevert.
    private func brightnessText(_ br: Double, _ s: Sample) -> String {
        let now = "\(Int(br.rounded()))%"
        guard !s.onAC, s.batteryLearned, br >= 15, let b = s.battery, let learned = LearnedBattery.cached, LearnedBattery.effect != nil else { return now }
        let a = LearnedBattery.adjusted(learned, brightness: br), d = LearnedBattery.adjusted(learned, brightness: br - 10)
        let gain = Int((b / d * 60 - b / a * 60).rounded())
        return gain >= 3 ? now + L(" · 10% dimmer ≈ \(duration(gain)) longer") : now
    }

    private func topApps(_ title: String, sort: (AppUsage, AppUsage) -> Bool, _ value: @escaping (AppUsage) -> String) -> some View {
        let apps = Array(meter.minuteApps.apps.sorted(by: sort).prefix(5))
        return card {
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(theme.label(11)).foregroundStyle(theme.onRow(true))
                if apps.isEmpty { Text("Available after the first minute").font(theme.label(12)).foregroundStyle(theme.secondary) }
                ForEach(apps) { a in
                    HStack(spacing: 6) {
                        if let i = a.icon { Image(nsImage: i).resizable().frame(width: 16, height: 16) }
                        Text(a.title).font(theme.label(12)).foregroundStyle(theme.onRow()).lineLimit(1)
                        Spacer()
                        Text(value(a)).font(theme.number(12)).foregroundStyle(theme.onRow(true))
                    }
                }
            }
        }
    }

    // MARK: Hulpjes

    private var ramTotal: Double { Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824 }

    private var coreText: String {
        let n = ProcessInfo.processInfo.activeProcessorCount, e = Sampler.efficiencyCores
        return e > 0 ? L("Per core · \(e) efficiency + \(n - e) performance") : L("Per core · \(n) cores")

    }

    /// Gemiddeld aantal wachtende taken over 1, 5 en 15 minuten (zoals `uptime` in Terminal).
    private var loadAverage: String {
        var l = [Double](repeating: 0, count: 3)
        guard getloadavg(&l, 3) == 3 else { return "–" }
        return l.map { String(format: "%.1f", $0) }.joined(separator: " · ")
    }

    private var uptime: String {
        var tv = timeval(), size = MemoryLayout<timeval>.size
        guard sysctlbyname("kern.boottime", &tv, &size, nil, 0) == 0 else { return "–" }
        let m = Int(Date().timeIntervalSince1970 - Double(tv.tv_sec)) / 60
        return m >= 1440 ? "\(m / 1440) d \(m % 1440 / 60) h" : "\(m / 60) h \(m % 60) min"
    }

    private func card(@ViewBuilder _ c: @escaping () -> some View) -> some View { DetailCard(content: c) }

    private func fmt(_ v: Double) -> String { metric.format(v, temp: graphTemp) }
}

extension String {
    func ifEmpty(_ s: String) -> String { isEmpty ? s : self }
}

/// Kaartje in de stijl van het thema (zelfde als de Live-rijen); ook op de app-pagina.
struct DetailCard<C: View>: View {
    @Environment(\.theme) private var theme
    @ViewBuilder let content: () -> C
    var body: some View { content().padding(10).frame(maxWidth: .infinity, alignment: .leading).themedRow(theme) }
}

/// Rijtje "naam … waarde" in een kaartje.
struct Facts: View {
    @Environment(\.theme) private var theme
    let rows: [(String, String)]
    var body: some View {
        DetailCard {
            VStack(spacing: 7) {
                ForEach(rows.indices, id: \.self) { i in
                    HStack {
                        Text(rows[i].0).font(theme.label(12)).foregroundStyle(theme.onRow(true)).lineLimit(1)
                        Spacer()
                        Text(rows[i].1).font(theme.number(13)).foregroundStyle(theme.onRow()).lineLimit(1).truncationMode(.middle)
                    }
                }
            }
        }
    }
}
