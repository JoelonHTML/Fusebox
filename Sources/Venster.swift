import SwiftUI

// MARK: - Pagina's en venster

enum Page: String, CaseIterable, Identifiable {
    case overview = "live", programs = "programs", analysis = "advice", network = "network", ports = "ports"
    var id: String { rawValue }
    /// Tekst voor de gebruiker; rawValue is een vaste korte id (veilig om op te slaan en te delen).
    var title: String {
        switch self {
        case .overview: L("Live")
        case .programs: L("Processes")
        case .analysis: L("Checkup")
        case .network: L("Network")
        case .ports: L("Docked")
        }
    }
    var icon: String {
        switch self {
        case .overview: "gauge.with.needle"
        case .programs: "square.grid.2x2"
        case .analysis: "chart.bar.xaxis"
        case .network: "network"
        case .ports: "dock.rectangle"
        }
    }
    /// Eén vensterformaat voor alle tabbladen. Heeft een tabblad meer nodig, dan groeit het venster tot hier
    /// (alleen groter, nooit kleiner); zelf kleiner slepen mag altijd, elke pagina heeft een smalle indeling.
    var minSize: NSSize {
        switch self {
        case .overview: .zero
        case .programs: NSSize(width: 460, height: 420)   // vanaf 460 ook de schijfkolom
        case .analysis: NSSize(width: 420, height: 460)
        case .network: NSSize(width: 470, height: 440)
        case .ports: NSSize(width: 420, height: 460)
        }
    }
}

/// Slepen naar een ander scherm. Met een doorzichtige titelbalk (`toolbarBackgroundVisibility(.hidden)`) plus de
/// compacte werkbalk "corrigeert" AppKit de vensterplek zodra het venster tijdens het slepen van scherm wisselt
/// (`_setFrame:fromAdjustmentToScreen:…`): het zet het venster op de overeenkomstige plek bovenaan het nieuwe scherm,
/// honderden punten naast je muis. Nagebootst en gemeten met een kaal SwiftUI-venster: mét die twee opties springt
/// het, zonder niet, en met deze ingreep ook niet meer. Tijdens het slepen (linkermuisknop ingedrukt) slaan we die
/// correctie dus over; los van slepen (scherm losgekoppeld, resolutie gewijzigd) blijft hij gewoon werken.
/// ponytail: privé-methode van AppKit. Alleen vervangen als hij bestaat met precies deze vorm; verandert Apple hem,
/// dan doet dit niets en is het oude gedrag terug. Weghalen zodra AppKit dit zelf goed doet.
@MainActor enum FreeMove {
    private static var done = false
    /// Laatste moment waarop het venster met de knop ingedrukt verplaatst werd.
    static var dragged = Date.distantPast
    /// Slepen, of net losgelaten: AppKit voert zijn correctie soms pas ná het loslaten uit, en dan verspringt het alsnog.
    static var dragging: Bool { holding(pressed: NSEvent.pressedMouseButtons & 1 != 0, sinceDrag: Date().timeIntervalSince(dragged)) }
    static func holding(pressed: Bool, sinceDrag: TimeInterval) -> Bool { pressed || sinceDrag < 1.5 }
    static func apply() {
        guard !done else { return }
        done = true
        let sel = NSSelectorFromString("_setFrame:fromAdjustmentToScreen:anchorIfNeeded:animate:")
        guard let m = class_getInstanceMethod(NSWindow.self, sel), let enc = method_getTypeEncoding(m),
              String(cString: enc) == "v68@0:8{CGRect={CGPoint=dd}{CGSize=dd}}16@48^{CGPoint=dd}56B64" else { return }
        typealias Fn = @convention(c) (AnyObject, Selector, NSRect, AnyObject?, UnsafeMutableRawPointer?, Bool) -> Void
        let original = unsafeBitCast(method_getImplementation(m), to: Fn.self)
        let block: @convention(block) (AnyObject, NSRect, AnyObject?, UnsafeMutableRawPointer?, Bool) -> Void = { obj, r, screen, anchor, animate in
            if FreeMove.dragging { return }
            original(obj, sel, r, screen, anchor, animate)
        }
        method_setImplementation(m, imp_implementationWithBlock(block))
    }

    /// Tweede, kleinere terugveer (~65 pt bij de schermgrens): SwiftUI's venster overschrijft `constrainFrameRect`,
    /// en dan past AppKit die na elke sleepbeweging toe. Tijdens het slepen het frame laten zoals het is.
    /// Op de echte klasse onder de KVO-laag; geen eigen subklasse (dan crasht `window.animator()`).
    private static var constrained = false
    static func apply(_ w: NSWindow) {
        apply()
        guard !constrained, var cls: AnyClass = object_getClass(w) else { return }
        while NSStringFromClass(cls).hasPrefix("NSKVONotifying_"), let up = class_getSuperclass(cls) { cls = up }
        let sel = #selector(NSWindow.constrainFrameRect(_:to:))
        guard let m = class_getInstanceMethod(cls, sel), let types = method_getTypeEncoding(m) else { return }
        constrained = true
        typealias Fn = @convention(c) (AnyObject, Selector, NSRect, NSScreen?) -> NSRect
        let original = unsafeBitCast(method_getImplementation(m), to: Fn.self)
        let block: @convention(block) (AnyObject, NSRect, NSScreen?) -> NSRect = { obj, r, screen in
            FreeMove.dragging ? r : original(obj, sel, r, screen)
        }
        class_replaceMethod(cls, sel, imp_implementationWithBlock(block), types)
    }
}

/// Eigen (geanimeerde) maatwissel bij een tabwissel. AppKit meldt die als "live resize": zonder deze vlag werd de maat van het
/// vorige tabblad opgeslagen als je snel wisselde, en werd de nieuwe maat overgeslagen (het venster bleef op de oude maat,
/// de pagina viel er gedeeltelijk buiten).
@MainActor enum OwnResize {
    static var until = Date.distantPast
    static var target = NSRect.zero          // waar de lopende animatie heen gaat
    static var busy: Bool { Date() < until }
    /// Het frame waar het venster nu staat of heen gaat: midden in een animatie meldt AppKit nog het oude frame.
    static func frame(_ w: NSWindow) -> NSRect { busy ? target : w.frame }
}

/// Eén uitgestelde opslag van de vensterplek: elke nieuwe beweging schuift hem op, en zolang de muis nog
/// ingedrukt is (slepen) wacht hij verder.
@MainActor enum MoveSave {
    private static var pending: DispatchWorkItem?
    static func later(_ save: @escaping @MainActor () -> Void) {
        pending?.cancel()
        let item = DispatchWorkItem { MainActor.assumeIsolated {
            if NSEvent.pressedMouseButtons == 0 { save() } else { FreeMove.dragged = Date(); later(save) }   // stil vasthouden telt ook als slepen
        } }
        pending = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: item)
    }
}

/// Geeft het NSWindow waar deze view in staat (voor het vergroten/verkleinen per tabblad).
struct WindowGrabber: NSViewRepresentable {
    let onWindow: (NSWindow) -> Void
    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        DispatchQueue.main.async { if let w = v.window { onWindow(w) } }
        return v
    }
    func updateNSView(_ nsView: NSView, context: Context) {}
}

struct RootView: View {
    let meter: Meter   // niet observeren: alleen de pagina's zelf volgen de meter (scheelt herberekenen elke 2 s)
    @AppStorage("page") private var page: Page = .overview
    @AppStorage("theme") private var themeID = Theme.instrument.id
    @AppStorage("appearanceMode") private var mode: AppearanceMode = .system
    @Environment(\.colorScheme) private var systemScheme
    @AppStorage("accent") private var accent = ""
    @AppStorage("textScale") private var textScale = 1.0
    @AppStorage("font") private var font = "style"   // lettertype gewijzigd → meteen opnieuw tekenen
    @AppStorage("onTop") private var onTop = false
    /// De pagina die al in beeld is. Loopt één stap achter `page` aan: eerst wordt de nieuwe pagina onzichtbaar opgebouwd
    /// (dat kost 0,2–0,6 s rekenwerk), pas daarna starten druppel, vervagen en venstergrootte. Zo slaan ze geen beelden over.
    @State private var shown: Page = .overview
    @ObservedObject private var whatsNew = WhatsNew.shared
    @State private var window: NSWindow?
    @State private var wide = false          // breed venster: de werkbalk houdt ruimte vrij voor tabknoppen met naam (verspringt meteen)
    @State private var names = false         // namen zichtbaar: loopt met een veer achter `wide` aan
    @State private var hover: Page?          // tabknop onder de muis
    @Namespace private var dropNS
    @State private var stretch: CGFloat = 1   // >1 tijdens het verschuiven: druppel rekt even uit
    @State private var stretchFrom: UnitPoint = .leading   // kant van het icoon dat je verlaat: daar "trekt" de druppel uit
    /// Vanaf deze breedte passen alle tabknoppen mét naam; smaller → alleen icoontjes (anders verstopt macOS ze achter ">>").
    /// Terug naar icoontjes pas onder `iconsWidth`: rond de grens niet heen en weer springen tijdens slepen.
    /// Met naam is ~650 pt nodig (incl. verkeerslichtjes, vijf tabbladen; Duits/Nederlands ~690), dus ook bij 700 nooit afgekapt.
    static let namesWidth: CGFloat = 720, iconsWidth: CGFloat = 700
    @Environment(\.openWindow) private var openWindow
    @State private var baseBehavior: NSWindow.CollectionBehavior?
    @State private var onScreen = true       // venster te zien? Anders animeert er niets (kost processor voor niets)
    @State private var low = LowImpact.on    // low impact: effen kleuren, geen animaties

    var body: some View {
        let _ = (accent, textScale, font) // afhankelijkheid: kleur/tekstgrootte/lettertype wijzigen → opnieuw tekenen
        // Licht/donker: vast gekozen, of zoals macOS (dan bepaalt het systeem de variant van de stijl)
        let target: ColorScheme = mode == .light ? .light : mode == .dark ? .dark : systemScheme
        let styled = Theme.resolved(themeID).adapted(to: target), theme = low ? styled.solid : styled
        let pages = Page.allCases   // altijd alle pagina's
        VStack(spacing: 0) {
            Group {
                switch page {
                case .overview: OverviewView()
                case .programs: ProgramsView()
                case .analysis: AnalysisView()
                case .network: NetworkView()
                case .ports: PortsView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            // Tabwissel: nieuwe pagina vervaagt en schuift een stukje omhoog in beeld (zodra hij klaarstaat, zie `shown`)
            .id(page)
            .opacity(shown == page ? 1 : 0).offset(y: shown == page ? 0 : 10)
        }
        .animation(.easeOut(duration: 0.22), value: shown)
        // Low impact: geen enkele animatie in het venster (tabwissel, detail openen, inloop)
        .transaction { if low { $0.disablesAnimations = true; $0.animation = nil } }
        .sheet(item: $whatsNew.item) { WhatsNewView(item: $0).environment(\.theme, theme) }   // na een update: wat is er nieuw
        // Alleen bij het passeren van een grens iets wijzigen (de werkbalk wordt dan opnieuw opgebouwd)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { w in
            let next = wide ? w >= Self.iconsWidth : w >= Self.namesWidth
            guard next != wide else { return }
            if !next { setWide(false); return }
            // Uitklappen pas als het venster stilstaat op zijn nieuwe breedte: midden in het groeien past de brede balk
            // nog niet en haalt macOS hem even weg (komt dan "opzwellend" terug)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) {
                if !wide, let w = window, w.frame.width >= Self.namesWidth { setWide(true) }
            }
        }
        .frame(minWidth: 316, minHeight: 120)   // 6 tabknoppen (32 pt + 2 pt) + verkeerslichtjes passen altijd, nooit ">>"
        // Tabknoppen als echte werkbalk-items: in de titelbalk vangt macOS gewone klikken af (venster slepen).
        // Geen .id(wide): een nieuw werkbalk-item laat macOS vanuit het midden "opzwellen" (schaal-animatie over de hele balk)
        .toolbar { ToolbarItem(placement: .primaryAction) { header(theme, pages) }.sharedBackgroundVisibility(.hidden) }
        .toolbar(removing: .title)
        .windowToolbarFullScreenVisibility(.visible)   // ook schermvullend de tabknoppen tonen
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        .foregroundStyle(theme.text)
        .tint(theme.accent)
        .environment(\.theme, theme)
        .environment(\.onScreen, onScreen && !low)
        .environment(\.windowVisible, onScreen)
        .onReceive(NotificationCenter.default.publisher(for: LowImpact.changed)) { _ in low = LowImpact.on }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didChangeOcclusionStateNotification)) { n in
            guard let w = window, n.object as? NSWindow === w else { return }
            let now = w.occlusionState.contains(.visible)
            // Niet te zien: de programmalijst (het duurste om te meten) ook niet meten
            if now != onScreen { onScreen = now; meter.programsVisible = now && page == .programs }
        }
        .preferredColorScheme(mode == .system ? nil : target)
        .containerBackground(theme.bg.map { AnyShapeStyle($0) } ?? AnyShapeStyle(.thinMaterial), for: .window)
        .background(WindowGrabber { w in
            window = w
            FreeMove.apply(w)
            applyOnTop(w)
            // Bij het opstarten altijd zo openen: Live, in de onthouden venstergrootte (linksboven blijft staan)
            if !LaunchOnce.sized {
                LaunchOnce.sized = true
                place(w, size: savedSize(), animate: false, topLeft: savedTopLeft())
                // Opstart-animatie: venster rustig in beeld laten vervagen
                w.alphaValue = 0
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0.18
                    ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                    w.animator().alphaValue = 1
                }
            }
        })
        .onAppear {
            Hotkey.opener = { [openWindow] in openWindow(id: "main") }
            if !pages.contains(page) { page = pages[0] }
            shown = page
            meter.programsVisible = page == .programs
            // Bij herstelde vensters negeert macOS `defaultLaunchBehavior`; daarom hier expliciet (eenmalig per start).
            if !LaunchOnce.done {
                LaunchOnce.done = true
                page = .overview   // altijd op Live openen
                let d = UserDefaults.standard
                if !d.bool(forKey: "setupDone") { openWindow(id: "setup") }
            }
        }
        .onDisappear { meter.programsVisible = false }
        // Het venster doet precies wat je sleept: niets klikt achteraf terug. Plek (linksboven) en grootte onthouden
        // voor de volgende start; tijdens slepen niet elke pixel opslaan, pas bij loslaten.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didMoveNotification)) { n in
            guard let w = window, n.object as? NSWindow === w, !w.inLiveResize else { return }
            // Tijdens het slepen komt dit bij elke pixel; elke opslag laat alle @AppStorage-weergaven en de meter
            // opnieuw rekenen en dan loopt het venster achter je muis aan. Pas na loslaten opslaan.
            if NSEvent.pressedMouseButtons & 1 != 0 { FreeMove.dragged = Date() }
            MoveSave.later { saveTopLeft(w) }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didEndLiveResizeNotification)) { n in
            guard let w = window, n.object as? NSWindow === w, !fullScreen(w), !OwnResize.busy else { return }   // alleen wat jij sleept
            saveTopLeft(w)
            // Live heeft zijn eigen grootte; de andere tabbladen delen er samen één
            UserDefaults.standard.set(NSStringFromSize(w.frame.size), forKey: page == .overview ? "liveSize" : "windowSize")
        }
        .onChange(of: onTop) { if let window { applyOnTop(window) } }
        .onChange(of: page) { _, new in
            LaunchOnce.launched = Date()   // inloop-animatie (rijen, lijnen) opnieuw afspelen op de nieuwe pagina
            LaunchOnce.tabSwitch = true    // … maar sneller dan bij het opstarten
            meter.programsVisible = new == .programs && onScreen
            // Even wachten tot de nieuwe pagina is opgebouwd; dan pas bewegen
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) { reveal() }
        }
    }

    /// Tabknoppen in de werkbalk, rechts van de verkeerslichtjes; verborgen bij maar één tabblad.
    private func header(_ theme: Theme, _ pages: [Page]) -> some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        // De werkbalk meet de onzichtbare maatvoerder (meteen op eindmaat); de echte balk ligt er links uitgelijnd overheen
        // en schuift met een veer open of dicht. Zo groeit hij vanaf links en niet vanuit het midden.
        return HStack(spacing: 2) {
            ForEach(pages, id: \.self) { tabLabel($0.title, $0.icon, names: wide) }
            tabLabel(L("Settings"), "gearshape", names: wide)
        }
        .padding(.horizontal, 4).padding(.vertical, theme.rowStyle == .glass ? 2 : 0)
        .hidden().accessibilityHidden(true)
        .overlay(alignment: .leading) {
          HStack(spacing: 2) {
            if pages.count > 1 {
                ForEach(Array(pages.enumerated()), id: \.element) { i, p in
                    Button { switchTo(p) } label: {
                        tabLabel(p.title, p.icon, names: names)
                            .foregroundStyle(shown == p ? theme.accent : hover == p ? theme.text : theme.secondary)
                            .background {
                                if shown == p {   // de "druppel": SwiftUI schuift hem zelf naar de actieve knop
                                    shape.fill(theme.accent.opacity(0.15))
                                        .scaleEffect(x: stretch, y: 2 - stretch, anchor: stretchFrom)
                                        .matchedGeometryEffect(id: "drop", in: dropNS)
                                } else if hover == p {   // zachte markering onder de muis: je ziet dat het een knop is
                                    shape.fill(theme.secondary.opacity(0.12))
                                }
                            }
                            .contentShape(.rect)
                            .onHover { hover = $0 ? p : hover == p ? nil : hover }
                    }
                    .buttonStyle(.plain).help("\(p.title)  ⌘\(i + 1)").accessibilityLabel(p.title)
                    .keyboardShortcut(KeyEquivalent(Character("\(i + 1)")), modifiers: .command)
                }
            }
            SettingsLink {
                tabLabel(L("Settings"), "gearshape", names: names).foregroundStyle(theme.secondary).contentShape(.rect)
                    // Low impact aan: klein blaadje bij het tandwiel (geen extra knop: de werkbalk is precies breed genoeg)
                    .overlay(alignment: .topTrailing) {
                        if low { Image(systemName: "leaf.fill").font(.system(size: 8)).foregroundStyle(theme.good).padding(3) }
                    }
            }
            .buttonStyle(.plain).help(low ? "Settings  ⌘,  ·  Low impact is on" : "Settings  ⌘,").accessibilityLabel("Settings")
        }
        .padding(.horizontal, 4)
        // Liquid Glass: de tabbalk is het echte glas (bediening, verandert alleen bij een klik). Low impact: geen glas.
        .padding(.vertical, theme.rowStyle == .glass ? 2 : 0)
        .glassEffect(theme.rowStyle == .glass ? .regular : .identity, in: .capsule)
        .fixedSize()
        .accessibilityElement(children: .contain)   // elke knop eigen naam (anders noemt de werkbalk ze allemaal "Live")
        }
    }

    /// Vaste maat per knop (groot genoeg om makkelijk te raken); alleen de naam komt erbij als het venster breed is.
    private func tabLabel(_ title: String, _ icon: String, names: Bool) -> some View {
        // Naam altijd aanwezig maar smal op breedte 0 (afgesneden): zo schuift hij open in plaats van te verspringen
        HStack(spacing: 0) {
            Image(systemName: icon)
            Text(title).lineLimit(1).fixedSize().padding(.leading, 7)
                .frame(width: names ? nil : 0, alignment: .leading).clipped()
        }
            .font(.system(size: 13, weight: .medium))
            .frame(minWidth: 32, minHeight: 28)
            .padding(.horizontal, names ? 8 : 0)
    }

    /// Namen in- of uitklappen: ze schuiven met een veer open of dicht (alleen in de breedte).
    private func setWide(_ next: Bool) {
        var now = Transaction(); now.disablesAnimations = true
        withTransaction(now) { wide = next; if low { names = next } }   // de ruimte in de werkbalk: meteen
        guard !low else { return }
        DispatchQueue.main.async { withAnimation(.spring(response: 0.38, dampingFraction: 0.7)) { names = next } }
    }

    /// Tab wisselen met een "trekkende druppel": verschuiven met een veer, onderweg kort uitrekken en dan bijtrekken.
    private func switchTo(_ p: Page) {
        guard p != page else { return }
        let all = Page.allCases, right = (all.firstIndex(of: p) ?? 0) > (all.firstIndex(of: page) ?? 0)
        stretchFrom = right ? .leading : .trailing   // naar rechts: links vast, rekt uit naar rechts (en andersom)
        page = p
    }

    /// De opgebouwde pagina in beeld brengen: druppel verschuift met een veer (rekt onderweg kort uit), pagina vervaagt in,
    /// venster gaat naar zijn grootte.
    private func reveal() {
        guard shown != page else { return }
        withAnimation(.easeOut(duration: 0.12)) { stretch = 1.35 }
        withAnimation(.spring(response: 0.38, dampingFraction: 0.7)) { shown = page }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
            withAnimation(.spring(response: 0.3, dampingFraction: 0.55)) { stretch = 1 }
        }
        resize(to: page)
    }

    /// "Altijd bovenop": zwevend en op elk bureaublad / naast schermvullende apps. Uit = oorspronkelijk gedrag terug.
    private func applyOnTop(_ w: NSWindow) {
        let base = baseBehavior ?? w.collectionBehavior
        if baseBehavior == nil { baseBehavior = base }
        w.level = onTop ? .floating : .normal
        // fullScreenPrimary en fullScreenAuxiliary sluiten elkaar uit; daarom niet [] maar de basis herstellen.
        w.collectionBehavior = onTop
            ? base.subtracting([.fullScreenPrimary, .fullScreenNone, .moveToActiveSpace]).union([.canJoinAllSpaces, .fullScreenAuxiliary])
            : base
    }

    private func fullScreen(_ w: NSWindow) -> Bool { w.styleMask.contains(.fullScreen) }

    /// Naar Live: terug naar de Live-grootte die je zelf gaf. Naar een ander tabblad: de gedeelde grootte van
    /// die tabbladen (nog nooit gesleept: de huidige), minstens zo groot als dat tabblad nodig heeft. Linksboven blijft staan.
    private func resize(to p: Page) {
        // Niet terwijl jij de maat sleept; wel midden in onze eigen animatie (de nieuwe vervangt de oude)
        guard let w = window, !fullScreen(w), !w.inLiveResize || OwnResize.busy else { return }
        let d = UserDefaults.standard
        let saved = d.string(forKey: p == .overview ? "liveSize" : "windowSize").map(NSSizeFromString) ?? w.frame.size
        let s = NSSize(width: max(saved.width, p.minSize.width), height: max(saved.height, p.minSize.height))
        guard s != OwnResize.frame(w).size else { return }
        // Wordt het venster te smal voor de namen: eerst de balk inklappen, dan pas krimpen. Anders past de balk
        // onderweg niet meer, haalt macOS hem weg en zet hem met een schaal-animatie terug.
        if wide, s.width < Self.iconsWidth { setWide(false) }
        place(w, size: s, animate: true)
    }

    private func saveTopLeft(_ w: NSWindow) {
        guard !fullScreen(w) else { return }
        UserDefaults.standard.set(NSStringFromPoint(NSPoint(x: w.frame.minX, y: w.frame.maxY)), forKey: "windowTopLeft")
    }

    /// Laatst gebruikte plek (linksboven), alleen als die nog op een aangesloten scherm ligt.
    private func savedTopLeft() -> NSPoint? {
        guard let p = UserDefaults.standard.string(forKey: "windowTopLeft").map(NSPointFromString),
              NSScreen.screens.contains(where: { $0.visibleFrame.insetBy(dx: -1, dy: -1).contains(NSPoint(x: p.x + 20, y: p.y - 20)) }) else { return nil }
        return p
    }

    /// Onthouden Live-grootte (daarmee opent hij). Eenmalig overgezet van de oudere instellingen.
    private func savedSize() -> NSSize {
        let d = UserDefaults.standard
        if d.string(forKey: "liveSize") == nil, let old = d.string(forKey: "size.live") ?? d.string(forKey: "windowSize") { d.set(old, forKey: "liveSize") }
        for p in Page.allCases { d.removeObject(forKey: "size.\(p.rawValue)") }
        return d.string(forKey: "liveSize").map(NSSizeFromString) ?? NSSize(width: 300, height: 340)
    }

    /// Venster naar `size`, linksboven op zijn plek. Past het niet (kleine schermen, 13-inch): eerst verschuiven
    /// (omhoog/naar links), pas kleiner maken als het venster groter is dan het hele scherm. Eerder kromp het venster
    /// tot een strookje als het laag op het scherm stond.
    private func place(_ w: NSWindow, size: NSSize, animate: Bool, topLeft: NSPoint? = nil) {
        var size = size
        let now = OwnResize.frame(w)
        var top = topLeft?.y ?? now.maxY, left = topLeft?.x ?? now.minX
        // Bij een opgegeven plek (opstarten): het scherm waar die plek op ligt, niet het scherm waar het venster toevallig opent
        let target = topLeft.flatMap { p in NSScreen.screens.first { $0.frame.insetBy(dx: -1, dy: -1).contains(NSPoint(x: p.x + 20, y: p.y - 20)) } }
        if let vf = (target ?? w.screen ?? NSScreen.main)?.visibleFrame {
            (left, top, size) = Self.fit(left: left, top: top, size: size, in: vf)
        }
        let f = NSRect(x: left, y: top - size.height, width: size.width, height: size.height)
        // `wide` niet hier zetten: dan bouwt de werkbalk al met namen op terwijl het venster nog smal is (">>", scheve druppel)
        guard animate else { w.setFrame(f, display: true); return }
        OwnResize.until = Date().addingTimeInterval(0.45); OwnResize.target = f
        NSAnimationContext.runAnimationGroup { ctx in      // soepel, ~0,2 s
            ctx.duration = 0.2
            ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            w.animator().setFrame(f, display: true)
        }
    }
}

extension RootView {
    /// Venster binnen het zichtbare scherm: maat hoogstens het scherm (minimaal 316 × 160), daarna schuiven tot het past.
    static func fit(left: CGFloat, top: CGFloat, size: NSSize, in vf: NSRect) -> (CGFloat, CGFloat, NSSize) {
        let s = NSSize(width: max(316, min(size.width, vf.width)), height: max(160, min(size.height, vf.height)))
        let l = min(max(left, vf.minX), vf.maxX - s.width)
        let t = max(min(top, vf.maxY), vf.minY + s.height)
        return (l, t, s)
    }

    static func fitSelfTest() {
        let vf = NSRect(x: 0, y: 0, width: 1440, height: 800)      // 13-inch: 1440 × 900 min menubalk en Dock
        let (l, t, s) = fit(left: 1300, top: 300, size: NSSize(width: 600, height: 700), in: vf)
        precondition(s == NSSize(width: 600, height: 700) && l == 840 && t == 700, "schuiven i.p.v. krimpen")
        let (_, t2, s2) = fit(left: 10, top: 790, size: NSSize(width: 2000, height: 1200), in: vf)
        precondition(s2 == NSSize(width: 1440, height: 800) && t2 == 800, "groter dan scherm")
        print("vensterplek ok")
    }
}

/// Het hoofdvenster blijft waar je het laatst had. Alleen als die plek op geen enkel aangesloten scherm meer ligt
/// (MacBook van de externe schermen gehaald), komt het linksboven op het scherm waar je muis is: anders opende het
/// "nergens". Ook bij een klik op het Dock-icoon terwijl het geminimaliseerd of op een ander bureaublad staat.
@MainActor enum BringBack {
    static var main: NSWindow? { NSApp.windows.first { $0.identifier?.rawValue.hasPrefix("main") == true && $0.canBecomeMain } }

    /// Venster naar voren (Dock-icoon, sneltoets). false = er is geen open hoofdvenster: dan moet de aanroeper het openen.
    @discardableResult static func show() -> Bool {
        guard let w = main, w.isVisible || w.isMiniaturized else { return false }
        if w.isMiniaturized { w.deminiaturize(nil) }
        rescue(w)
        // Ander bureaublad (alleen zonder "Altijd bovenop", dat staat al op elk bureaublad): even meeverhuizen
        let behavior = w.collectionBehavior
        if !w.isOnActiveSpace, !behavior.contains(.canJoinAllSpaces) {
            w.collectionBehavior = behavior.union(.moveToActiveSpace)
            w.makeKeyAndOrderFront(nil)
            w.collectionBehavior = behavior
        } else {
            w.makeKeyAndOrderFront(nil)
        }
        return true
    }

    /// Ligt het venster buiten alle schermen, dan terug in beeld. Na het openen en na elke schermwijziging.
    static func rescue(_ window: NSWindow? = nil) {
        guard let w = window ?? main, w.isVisible, !w.styleMask.contains(.fullScreen),
              lost(w.frame, screens: NSScreen.screens.map(\.frame)) else { return }
        let mouse = NSEvent.mouseLocation
        guard let target = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) ?? NSScreen.main else { return }
        w.setFrame(placed(w.frame.size, in: target.visibleFrame), display: true)
    }

    /// Kwijt = de titelbalk (linksboven) ligt op geen enkel scherm: dan kun je het venster ook niet terugslepen.
    static func lost(_ f: NSRect, screens: [NSRect]) -> Bool {
        let grip = NSPoint(x: f.minX + 20, y: f.maxY - 20)
        return !screens.contains { $0.insetBy(dx: -1, dy: -1).contains(grip) }
    }

    static func placed(_ size: NSSize, in vf: NSRect) -> NSRect {
        let (l, t, s) = RootView.fit(left: vf.minX + 40, top: vf.maxY - 40, size: size, in: vf)
        return NSRect(x: l, y: t - s.height, width: s.width, height: s.height)
    }

    static func selfTest() {
        let mac = NSRect(x: 0, y: 0, width: 1710, height: 1107), ext = NSRect(x: 1710, y: 0, width: 2560, height: 1440)
        let onExt = NSRect(x: 2200, y: 500, width: 970, height: 730)
        precondition(!lost(onExt, screens: [mac, ext]), "op het externe scherm: blijft staan")
        precondition(lost(onExt, screens: [mac]), "extern scherm weg: kwijt")
        precondition(!lost(NSRect(x: 1500, y: 300, width: 970, height: 730), screens: [mac]), "half buiten beeld maar titelbalk zichtbaar: blijft staan")
        let p = placed(onExt.size, in: NSRect(x: 0, y: 0, width: 1710, height: 1040))
        precondition(p.minX == 40 && p.maxY == 1000 && p.size == onExt.size, "terug linksboven op de MacBook")
        precondition(FreeMove.holding(pressed: false, sinceDrag: 0.5) && !FreeMove.holding(pressed: false, sinceDrag: 3), "net losgelaten: niet corrigeren")
        print("venster terughalen: ok")
    }
}

/// Eenmalige acties bij het starten van de app.
enum LaunchOnce {
    @MainActor static var done = false, sized = false
    /// Moment van starten of van een tabwissel; de inloop-animaties spelen alleen vlak daarna.
    nonisolated(unsafe) static var launched = Date()
    static var intro: Bool { !LowImpact.on && Date().timeIntervalSince(launched) < 1.2 }   // low impact: geen inloop
    /// Na een tabwissel: dezelfde inloop, maar ruim twee keer zo snel (alleen het opstarten krijgt de rustige versie).
    nonisolated(unsafe) static var tabSwitch = false
    static var pace: Double { tabSwitch ? 0.4 : 1 }
}

/// Wisselen tussen labelstijlen (alleen icoon / icoon + naam) zonder twee views te schrijven.
struct AnyLabelStyle: LabelStyle {
    private let make: (Configuration) -> AnyView
    init(_ style: some LabelStyle) { make = { AnyView(style.makeBody(configuration: $0)) } }
    func makeBody(configuration: Configuration) -> some View { make(configuration) }
}
