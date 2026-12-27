import SwiftUI

// MARK: - Programma's: wat gebruikt er nu processor, geheugen en stroom

struct ProgramsView: View {
    @EnvironmentObject var meter: Meter
    var body: some View { ProgramsList(monitor: meter.ui, sample: meter.latest) }
}

private enum Filter: String, CaseIterable {
    case all = "All", apps = "Apps", background = "Background", macos = "macOS"
    var id: String { rawValue.lowercased() }   // opgeslagen in "procFilter"
    var title: String { switch self { case .all: L("All"); case .apps: L("Apps"); case .background: L("Background"); case .macos: "macOS" } }
}
/// rawValue = id in "procSort" en "procHide" (Instellingen › Processes).
private enum Column: String { case name, cpu, ram, disk, net, energy, gpu, threads, running }
/// Breedte-banden: < 460 Naam/CPU/RAM, + Disk, + Energie en GPU (en Network als die instelling aan staat), + Threads/Proc. (bredere CPU-balk), + Running, ≥ 1100 lijst + detailpaneel.
private enum Width: Int, Comparable {
    case narrow, disk, energy, procs, running, split
    init(_ w: CGFloat) { self = w >= 1100 ? .split : w >= 820 ? .running : w >= 700 ? .procs : w >= 560 ? .energy : w >= 460 ? .disk : .narrow }
    static func < (a: Width, b: Width) -> Bool { a.rawValue < b.rawValue }
    var cpuW: CGFloat { self >= .procs ? 90 : 58 }
}

private struct ProgramsList: View {
    @ObservedObject var monitor: AppMonitor
    let sample: Sample
    @Environment(\.theme) private var theme
    // Beginstand uit Instellingen › Processes (bij elk openen van het tabblad, daarna vrij te wijzigen)
    @State private var filter = Filter.allCases.first { $0.id == UserDefaults.standard.string(forKey: "procFilter") } ?? .apps
    @State private var search = ""
    @State private var sort = Column(rawValue: UserDefaults.standard.string(forKey: "procSort") ?? "") ?? .cpu
    @State private var ascending = UserDefaults.standard.string(forKey: "procSort") == "name"
    @State private var showAll = false
    @State private var width = Width.energy
    @State private var confirm: AppUsage?
    @State private var failed: String?
    @State private var open: String?          // id van de uitgeklapte regel (maximaal één); in split-modus de geselecteerde
    @State private var page: AppRef?          // app-pagina open (in hetzelfde venster, zoals het Live-detail)
    @State private var installed: [Installed.Item] = []   // pas ingelezen bij de eerste zoekopdracht
    @FocusState private var searchFocused: Bool
    @AppStorage("netPerApp") private var netPerApp = false
    @AppStorage("procHide") private var hideRaw = ""      // kolommen die uit staan
    @AppStorage("procSmall") private var small = "idle"  // "all" | "idle" | "light"

    static let ramW: CGFloat = 62, energyW: CGFloat = 50, gpuW: CGFloat = 44, procW: CGFloat = 40, stopW: CGFloat = 18
    static let diskW: CGFloat = 70, threadsW: CGFloat = 54, runW: CGFloat = 62, netW: CGFloat = 74

    @EnvironmentObject private var meter: Meter

    var body: some View {
        Group {
            if let page {
                AppPage(monitor: monitor, ref: page) { withAnimation(.snappy(duration: 0.3)) { self.page = nil } }
                    .id(page)   // andere app via een melding: nieuwe pagina, niets overhouden van de vorige
                    .transition(.opacity.combined(with: .scale(scale: 0.97)))
            } else {
                list.transition(.opacity)
            }
        }
        // "Show" in een piekmelding of een top-app op Live: meteen de app-pagina (ook als Processes al open stond)
        .onAppear {
            takePending()
            if let r = meter.openApp { page = r; meter.openApp = nil }
        }
        .onReceive(NotificationCenter.default.publisher(for: PeakAlert.openPage)) { _ in takePending() }
    }

    private func takePending() {
        guard let ref = PeakAlert.pendingPage else { return }
        PeakAlert.pendingPage = nil
        page = ref
    }

    private func show(_ ref: AppRef) { withAnimation(.snappy(duration: 0.3)) { page = ref } }

    @ViewBuilder private var list: some View {
        let (rows, hidden) = visible()
        let q = search.trimmingCharacters(in: .whitespaces)
        // Zoeken: eerst wat nu draait, daaronder geïnstalleerde apps die niet open zijn
        let found = q.isEmpty ? [] : Installed.matches(q, in: installed, running: Set(monitor.apps.map(\.name)))
        let tight = theme.rowStyle == .lines || theme.rowStyle == .plain
        let split = width == .split
        let selected = split ? (rows.first(where: { $0.id == open }) ?? rows.first) : nil
        let cols = self.cols   // één keer per tekenbeurt, niet per regel
        HStack(alignment: .top, spacing: 12) {
            VStack(spacing: 8) {
                Text("CPU \(pct(sample.cpu)) · RAM \(one(sample.ramUsedGB)) GB · \(monitor.apps.count) items")
                    .font(theme.label(11)).foregroundStyle(theme.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { filters; searchField.frame(minWidth: 110) }
                    VStack(alignment: .leading, spacing: 6) { filters; searchField }
                }
                columnHeader.padding(.horizontal, tight ? 0 : 10)
                ScrollView {
                    LazyVStack(spacing: tight ? 0 : 6) {
                        if !q.isEmpty && !rows.isEmpty { sectionTitle("Running") }
                        ForEach(Array(rows.enumerated()), id: \.element.id) { i, app in
                            ProgramRow(app: app, width: width, cols: cols, index: i, isOpen: !split && open == app.id, isSelected: selected?.id == app.id,
                                       onTap: {
                                           if split { open = app.id } else { withAnimation(.snappy(duration: 0.25)) { open = open == app.id ? nil : app.id } }
                                       },
                                       onStop: { confirm = app }, onDetails: { show(AppRef(id: app.id, name: app.name)) })
                        }
                        if !found.isEmpty {
                            sectionTitle("Apps")
                            ForEach(Array(found.enumerated()), id: \.element.id) { i, item in
                                InstalledRow(item: item, index: rows.count + i) { show(AppRef(id: item.path, name: item.name)) }
                            }
                        }
                        if rows.isEmpty && found.isEmpty {
                            Text("Nothing found").font(theme.label(12)).foregroundStyle(theme.secondary).padding(.vertical, 20)
                        }
                        if hidden > 0 || showAll {
                            Button(showAll ? "Hide small items" : "Show all (\(hidden))") { showAll.toggle() }
                                .buttonStyle(.plain).font(theme.label(11)).foregroundStyle(theme.accent).padding(.vertical, 8)
                        }
                    }
                }
            }
            if let selected { detailPane(selected).frame(width: 320) }
        }
        .padding(.horizontal, 12).padding(.bottom, 10)
        .onGeometryChange(for: Width.self) { Width($0.size.width) } action: { width = $0 }
        .background { Button("") { searchFocused = true }.keyboardShortcut("f").hidden() }   // ⌘F = zoeken
        .onChange(of: search) {
            guard installed.isEmpty, !search.isEmpty else { return }
            Task { installed = await Task.detached(priority: .userInitiated) { Installed.all }.value }
        }
        .alert("Stop \(confirm?.title ?? "")?", isPresented: Binding(get: { confirm != nil }, set: { if !$0 { confirm = nil } }), presenting: confirm) { app in
            Button("Stop", role: .destructive) { if !monitor.stop(app) { failed = app.title } }
            Button("Cancel", role: .cancel) {}
        } message: { app in
            Text("Unsaved work in \(app.title) may be lost.")
        }
        .alert("\(failed ?? "") couldn't be stopped", isPresented: Binding(get: { failed != nil }, set: { if !$0 { failed = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text("macOS doesn't allow it, or the app isn't responding.") }
    }

    /// Filteren + sorteren (~300 regels, goedkoop). Geeft ook het aantal verborgen kleine onderdelen.
    private func visible() -> ([AppUsage], Int) {
        let q = search.trimmingCharacters(in: .whitespaces)
        var list = monitor.apps.filter { a in
            // Zoeken gaat door alles heen: een menubalk-app of Finder staat niet onder "Apps", maar draait wel
            if !q.isEmpty { return [a.title, a.name, a.explanation].contains { $0.localizedCaseInsensitiveContains(q) } }
            return switch filter {
            case .all: true
            case .apps: a.kind == .app
            case .background: a.kind == .background
            case .macos: a.kind == .macos
            }
        }
        var hidden = 0
        if !showAll && q.isEmpty && small != "all" { // bij zoeken altijd alles tonen
            let before = list.count
            let (cpu, mb) = small == "light" ? (1.0, 200.0) : (0.05, 20.0)
            list = list.filter { $0.cpu >= cpu || $0.memGB >= mb / 1024 }
            hidden = before - list.count
        }
        if !(sort == .cpu && !ascending) { // monitor levert al CPU aflopend
            func less(_ a: AppUsage, _ b: AppUsage) -> Bool {
                switch sort {
                case .name: a.title.localizedStandardCompare(b.title) == .orderedAscending
                case .cpu: a.cpu < b.cpu
                case .ram: a.memGB < b.memGB
                case .energy: a.energyW < b.energyW
                case .gpu: a.gpu < b.gpu
                case .disk: a.diskRead + a.diskWrite < b.diskRead + b.diskWrite
                case .net: a.netIn + a.netOut < b.netIn + b.netOut
                case .threads: a.threads < b.threads
                case .running: (a.started ?? .distantFuture) > (b.started ?? .distantFuture)   // langer actief = "meer"
                }
            }
            list.sort { ascending ? less($0, $1) : less($1, $0) }   // omdraaien, niet ontkennen: gelijke regels houden hun volgorde
        }
        return (list, hidden)
    }

    private var filters: some View {
        HStack(spacing: 2) {
            ForEach(Filter.allCases, id: \.self) { f in
                Button { filter = f } label: {
                    Text(f.title).font(theme.label(11))
                        .foregroundStyle(filter == f ? theme.accent : theme.secondary)
                        .padding(.horizontal, 7).padding(.vertical, 3)
                        .background(filter == f ? theme.accent.opacity(0.15) : .clear, in: .rect(cornerRadius: 6))
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
        }
        .fixedSize()
    }

    private var searchField: some View {
        HStack(spacing: 4) {
            Image(systemName: "magnifyingglass").foregroundStyle(theme.secondary)
            TextField("Search apps", text: $search).textFieldStyle(.plain).foregroundStyle(theme.text).focused($searchFocused)
            if !search.isEmpty {
                Button { search = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(theme.secondary) }
                    .buttonStyle(.plain).help("Clear search")
            }
        }
        .font(theme.label(12))
        .padding(.horizontal, 7).padding(.vertical, 3)
        .background(theme.line.opacity(0.5), in: .rect(cornerRadius: 6))
    }

    /// Split-modus: de uitleg van de geselecteerde regel rechts (zelfde inhoud als uitklappen).
    private func detailPane(_ app: AppUsage) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Group { if let icon = app.icon { Image(nsImage: icon).resizable().interpolation(.high) } else { Color.clear } }
                        .frame(width: 28, height: 28)
                    Text(app.title).font(theme.label(14)).foregroundStyle(theme.onRow()).lineLimit(2)
                }
                ProgramDetails(app: app, onStop: { confirm = app }, onDetails: { show(AppRef(id: app.id, name: app.name)) })
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .themedRow(theme, index: 0)
        }
        .scrollIndicators(.never)
    }

    private var showNet: Bool { netPerApp && width >= .energy }

    /// Zichtbare kolommen: breed genoeg én niet uitgezet in Instellingen › Processes.
    private var cols: Set<Column> {
        let off = Set(hideRaw.split(separator: ",").map(String.init))
        let bands: [(Column, Width)] = [(.disk, .disk), (.energy, .energy), (.gpu, .energy), (.threads, .procs), (.running, .running)]
        var c = Set(bands.filter { width >= $0.1 && !off.contains($0.0.rawValue) }.map(\.0))
        if showNet { c.insert(.net) }
        return c
    }

    private func sectionTitle(_ t: LocalizedStringKey) -> some View {
        Text(t).font(theme.label(11).weight(.semibold)).foregroundStyle(theme.secondary)
            .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 4)
    }

    private var columnHeader: some View {
        HStack(spacing: 8) {
            head(L("Name"), .name).frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 26)
            head("CPU", .cpu).frame(width: width.cpuW, alignment: .trailing)
            if cols.contains(.gpu) { head("GPU", .gpu).frame(width: Self.gpuW, alignment: .trailing).help("Share of the graphics chip's time, like Activity Monitor's % GPU") }
            head("RAM", .ram).frame(width: Self.ramW, alignment: .trailing)
            if showNet { head(L("Network"), .net).frame(width: Self.netW, alignment: .trailing).help("Download ↓ and upload ↑, per second") }
            if cols.contains(.disk) { head(L("Disk"), .disk).frame(width: Self.diskW, alignment: .trailing).help("Reading + writing to the SSD, per second") }
            if cols.contains(.energy) { head(L("Energy"), .energy).frame(width: Self.energyW, alignment: .trailing) }
            if cols.contains(.threads) { head(L("Threads"), .threads).frame(width: Self.threadsW, alignment: .trailing) }
            if cols.contains(.threads) { Text("Proc.").font(theme.label(10)).foregroundStyle(theme.secondary).frame(width: Self.procW, alignment: .trailing) }
            if cols.contains(.running) { head(L("Running"), .running).frame(width: Self.runW, alignment: .trailing) }
            Color.clear.frame(width: Self.stopW, height: 1)
        }
    }

    private func head(_ title: String, _ col: Column) -> some View {
        Button {
            if sort == col { ascending.toggle() } else { sort = col; ascending = col == .name }
        } label: {
            HStack(spacing: 2) {
                Text(title)
                if sort == col { Image(systemName: ascending ? "chevron.up" : "chevron.down").font(.system(size: 8, weight: .bold)) }
            }
            .font(theme.label(10)).foregroundStyle(sort == col ? theme.text : theme.secondary)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help("Sort by \(["CPU", "RAM", "GPU"].contains(title) ? title : title.lowercased())")
    }
}

private struct ProgramRow: View {
    let app: AppUsage, width: Width, cols: Set<Column>, index: Int, isOpen: Bool, isSelected: Bool, onTap: () -> Void, onStop: () -> Void, onDetails: () -> Void
    @Environment(\.theme) private var theme
    @State private var hover = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            summary.contentShape(.rect).onTapGesture(perform: onTap)
            if isOpen { ProgramDetails(app: app, onStop: onStop, onDetails: onDetails).transition(.opacity.combined(with: .move(edge: .top))) }
        }
        .font(theme.number(12)).foregroundStyle(theme.onRow())
        .onHover { hover = $0 }
        .background(isSelected ? theme.accent.opacity(0.12) : .clear, in: .rect(cornerRadius: 6))
        .themedRow(theme, index: index)
        .clipped()
    }

    private var summary: some View {
        HStack(spacing: 8) {
            Group {
                if let icon = app.icon { Image(nsImage: icon).resizable().interpolation(.high) } else { Color.clear }
            }
            .frame(width: 18, height: 18)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    Text(app.title).font(theme.label(12)).foregroundStyle(theme.onRow())
                    if app.efficient {
                        Image(systemName: "leaf.fill").font(.system(size: 9)).foregroundStyle(theme.rowStyle == .blocks ? .white : theme.good)
                            .help("Efficiency mode is on").accessibilityLabel("Efficiency mode is on")
                    }
                }
                if !app.explanation.isEmpty {
                    Text(app.explanation).font(theme.label(10)).foregroundStyle(theme.onRow(true))
                }
            }
            .lineLimit(1).truncationMode(.tail)
            .frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .trailing, spacing: 3) {
                Text(pct(app.cpu))
                Capsule().fill(barColor.opacity(0.2)).frame(height: 3)
                    .overlay(alignment: .leading) {
                        GeometryReader { g in Capsule().fill(barColor).frame(width: g.size.width * min(app.cpu / 100, 1)) }
                    }
            }
            .frame(width: width.cpuW)
            if cols.contains(.gpu) { Text(app.gpu >= 0.5 ? pct(min(app.gpu, 100)) : "–").frame(width: ProgramsList.gpuW, alignment: .trailing) }
            Text(mem(app.memGB)).frame(width: ProgramsList.ramW, alignment: .trailing)
            if cols.contains(.net) {
                VStack(alignment: .trailing, spacing: 0) {
                    if app.netIn + app.netOut >= 1000 { Text("↓ \(rate(app.netIn))"); Text("↑ \(rate(app.netOut))") } else { Text("–") }
                }
                .font(theme.number(10)).lineLimit(1).minimumScaleFactor(0.8).frame(width: ProgramsList.netW, alignment: .trailing)
            }
            if cols.contains(.disk) {
                let io = app.diskRead + app.diskWrite
                Text(io >= 1000 ? rate(io) : "–").lineLimit(1).minimumScaleFactor(0.8).frame(width: ProgramsList.diskW, alignment: .trailing)
            }
            if cols.contains(.energy) { Text(app.energyW >= 0.05 ? "\(one(app.energyW)) W" : "–").frame(width: ProgramsList.energyW, alignment: .trailing) }
            if cols.contains(.threads) { Text(app.threads > 0 ? "\(app.threads)" : "–").frame(width: ProgramsList.threadsW, alignment: .trailing) }
            if cols.contains(.threads) { Text(app.pids.isEmpty ? "–" : "\(app.pids.count)").frame(width: ProgramsList.procW, alignment: .trailing) }
            if cols.contains(.running) {
                Text(app.started.map { duration(max(Int(Date().timeIntervalSince($0) / 60), 1)) } ?? "–")
                    .lineLimit(1).frame(width: ProgramsList.runW, alignment: .trailing)
            }
            Group {
                if app.canStop {
                    Button(action: onStop) { Image(systemName: "xmark.circle").font(.system(size: 13)) }
                        .buttonStyle(.plain)
                        .foregroundStyle(hover ? (theme.rowStyle == .blocks ? .white : theme.danger) : theme.onRow(true))
                        .opacity(hover ? 1 : 0.35)
                        .help("Stop \(app.title)")
                        .accessibilityLabel("Stop \(app.title)")
                } else { Color.clear }
            }
            .frame(width: ProgramsList.stopW)
        }
    }

    private var barColor: Color { theme.rowStyle == .blocks ? .white : app.cpu >= 50 ? theme.warn : theme.accent }
}

/// Zoekresultaat: geïnstalleerde app die nu niet draait. Klik = app-pagina.
private struct InstalledRow: View {
    let item: Installed.Item, index: Int, onTap: () -> Void
    @Environment(\.theme) private var theme

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 8) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: item.path)).resizable().interpolation(.high).frame(width: 18, height: 18)
                Text(item.name).font(theme.label(12)).foregroundStyle(theme.onRow()).lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 4)
                Text("Not running").font(theme.label(10)).foregroundStyle(theme.onRow(true))
                Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(theme.onRow(true))
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .themedRow(theme, index: index)
        .help("Usage over time and info about \(item.name)")
    }
}

/// Efficiëntiemodus aan/uit (Processes en de app-pagina). Rustig, zoals de Stop-knop; uitgeschakeld met uitleg waar het niet mag.
struct EfficiencyButton: View {
    let app: AppUsage
    @EnvironmentObject private var meter: Meter

    var body: some View {
        let ok = Efficiency.allowed(app)
        Button { meter.ui.setEfficient(app, !app.efficient) } label: {
            Label(app.efficient ? "Efficiency mode on" : "Efficiency mode", systemImage: app.efficient ? "leaf.fill" : "leaf")
        }
        .disabled(!ok)
        .help(ok ? (app.efficient ? L("Click to give \(app.title) full speed again.") : L("Keeps \(app.title) open but lets it use less power: macOS runs it on the efficiency cores, with slower disk and network access. Turns off when the app restarts."))
                 : L("Only for your own apps. macOS itself, Fusebox and other users' processes keep their normal speed."))
    }
}

func mem(_ gb: Double) -> String { gb >= 1 ? "\(one(gb)) GB" : "\(Int((gb * 1024).rounded())) MB" }

/// Uitgeklapte uitleg in gewone taal. Alleen opgebouwd voor de ene open regel, dus proc_name hier is goedkoop.
private struct ProgramDetails: View {
    let app: AppUsage, onStop: () -> Void, onDetails: () -> Void
    @Environment(\.theme) private var theme
    private static let cores = Double(ProcessInfo.processInfo.activeProcessorCount)
    private static let ramGB = Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            // Knoppen bovenaan: de regels eronder komen en gaan bij elke meting, dan springen de knoppen niet mee
            HStack(spacing: 12) {
                Button(action: onDetails) { Label("Details", systemImage: "info.circle") }
                    .help("Usage over time, energy and info about \(app.title)")
                if app.id.hasPrefix("/") {
                    Button { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: app.id)]) } label: {
                        Label("Show in Finder", systemImage: "folder")
                    }
                }
                EfficiencyButton(app: app)
                if app.canStop {
                    Button(action: onStop) { Label("Stop \(app.title)", systemImage: "xmark.circle") }
                        .foregroundStyle(theme.rowStyle == .blocks ? .white : theme.danger)
                }
            }
            .buttonStyle(.plain).font(theme.label(11)).padding(.bottom, 4)
            if !app.explanation.isEmpty { line("questionmark.circle", L("What is this? \(app.explanation).")) }
            line("cpu", L("\(app.title) is using \(pct(app.cpu)) of your processor right now (≈ \(one(app.cpu / 100 * Self.cores)) of the \(Int(Self.cores)) cores) and \(mem(app.memGB)) of memory (\(pct(app.memGB / Self.ramGB * 100)) of your \(Int(Self.ramGB.rounded())) GB)."))
            if app.kind == .macos && app.pids.isEmpty {
                line("lock", L("macOS doesn't let apps see exactly which system parts these are. That's normal: this covers everything only macOS itself is allowed to measure."))
            } else if !app.pids.isEmpty {
                line("square.stack.3d.up", parts)
            }
            if app.energyW >= 0.05 { line("bolt", L("Uses about \(one(app.energyW)) W — \(energyWord).")) }
            if app.gpu >= 0.5 { line("cube.transparent", L("Uses the graphics chip \(pct(min(app.gpu, 100))) of the time.")) }
            if app.diskRead + app.diskWrite >= 1000 {
                line("internaldrive", L("Reading \(rate(app.diskRead)) and writing \(rate(app.diskWrite)) on the SSD."))
            }
            if app.netIn + app.netOut >= 1000 {
                line("network", L("Downloading \(rate(app.netIn)) and uploading \(rate(app.netOut)) over the network."))
            }
            if app.threads > 0 { line("arrow.triangle.branch", L("Runs \(app.threads) threads (tasks at the same time).")) }
            if let s = app.started { line("clock", L("Running for \(duration(max(Int(Date().timeIntervalSince(s) / 60), 1))).")) }
            line(verdict.icon, verdict.text).foregroundStyle(verdict.color)
        }
        .font(theme.label(11)).foregroundStyle(theme.onRow(true))
        .padding(.leading, 26).padding(.top, 6).padding(.bottom, 2)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func line(_ icon: String, _ text: String) -> some View {
        Label { Text(text).fixedSize(horizontal: false, vertical: true) } icon: { Image(systemName: icon).frame(width: 14) }
    }

    /// Aantal processen + tot drie namen. ponytail: geen CPU per proces (AppUsage telt ze samen op); voeg per-pid cpu toe aan AppUsage als dat nodig is.
    private var parts: String {
        let n = app.pids.count
        guard n > 1 else { return L("It's a single process.") }
        var seen = Set<String>(), names: [String] = []
        for pid in app.pids where names.count < 3 {
            var buf = [CChar](repeating: 0, count: 256)
            if proc_name(pid, &buf, UInt32(buf.count)) > 0 {
                let name = String(cString: buf)
                if seen.insert(name).inserted { names.append(name) }
            }
        }
        return names.isEmpty ? L("It consists of \(n) parts (processes).") : L("It consists of \(n) parts (processes), including \(names.joined(separator: ", ")).")
    }

    // Drempels energie: < 1 W licht, < 5 W gemiddeld, daarboven zwaar (een Mac in rust zit rond 2–5 W totaal).
    private var energyWord: String { app.energyW < 1 ? L("light") : app.energyW < 5 ? L("moderate") : L("heavy") }

    // Oordeel: geheugen ≥ 2 GB of ≥ 15% van het RAM = veel; achtergrond/macOS ≥ 10% CPU = zwaar; ≥ 50% CPU = zwaar voor iedereen.
    private var verdict: (text: String, icon: String, color: Color) {
        let warn = theme.rowStyle == .blocks ? Color.white : theme.warn
        let ok = theme.rowStyle == .blocks ? Color.white : theme.good
        if app.cpu >= 50 { return (L("Heavy: uses a lot of processor"), "exclamationmark.triangle", warn) }
        if app.kind != .app && app.cpu >= 10 { return (L("Heavy for a background task"), "exclamationmark.triangle", warn) }
        if app.memGB >= 2 || app.memGB / Self.ramGB >= 0.15 { return (L("Uses a lot of memory"), "memorychip", warn) }
        return (L("Normal"), "checkmark.circle", ok)
    }
}
