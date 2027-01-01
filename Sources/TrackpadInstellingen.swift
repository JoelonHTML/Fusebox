import SwiftUI
import UniformTypeIdentifiers

// MARK: - Instellingen › Trackpad
// Bovenaan aan/uit en het plaatje om uit te proberen, daaronder één onderdeel tegelijk: toetsen, randen, vormen of beeld.

struct TrackpadSettings: View {
    @AppStorage("trackpad") private var on = false
    @ObservedObject private var spot = PadSpot.shared
    @State private var shotsBlocked = false

    var body: some View {
        Section {
            Toggle(isOn: $on) {
                Text("Use the trackpad as a control pad")
                Text("Hold a key and slide, tap or draw with one finger. Let go and it's a normal trackpad again.")
            }
        }
        if on { parts }   // uit = alleen de schakelaar
    }

    @ViewBuilder private var parts: some View {
        Section {
            TryRow().task {   // alleen zolang deze pagina open is
                while !Task.isCancelled { shotsBlocked = PadShot.used && !PadShot.allowed; try? await Task.sleep(for: .seconds(1)) }
            }
        }
        Section {
            Picker("Part", selection: $spot.part) { ForEach(PadSpot.Part.allCases, id: \.self) { Text($0.title).tag($0) } }
                .pickerStyle(.segmented).labelsHidden()
                .onChange(of: spot.part) { if PadHud.shared.teaching != nil { PadHud.shared.teach(nil) } }
        }
        if shotsBlocked {
            Section {
                LabeledContent {
                    Button("Allow…") { PadShot.ask() }
                } label: {
                    Label("Screenshots need Screen Recording", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                    Text("Switch Fusebox on in the list and let macOS reopen it. Fusebox only takes a picture when you ask for it.")
                }
            }
        }
        switch spot.part {
        case .keys: KeysPart()
        case .edges: EdgesPart()
        case .shapes: ShapesPart()
        case .screen: ScreenPart()
        }
    }
}

/// Plaatje dat oplicht, met eronder wat Fusebox ziet.
private struct TryRow: View {
    @ObservedObject private var hud = PadHud.shared
    @State private var pads = 0
    @State private var seen = 0
    @State private var held = ""
    @State private var touching: Bool?   // vinger erop, en doet het paneel mee

    var body: some View {
        VStack(spacing: 6) {
            PadPicture()
            Text(touching != nil ? (touching == true ? L("Green: Fusebox responds here") : L("Grey: normal trackpad, Fusebox does nothing")) : pads == 0 ? L("No trackpad found") : held.isEmpty ? (seen > 0 ? L("Trackpad works. Hold your key and touch it.") : L("Hold your key, then touch the trackpad."))
                 : hud.last.isEmpty ? L("Key pressed: \(held)") : L("Key pressed: \(held)  ·  last shape: \(hud.last)"))
                .font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .onAppear { hud.practising = true }
        .onDisappear { hud.practising = false; if hud.teaching != nil { hud.teach(nil) } }
        .task {   // alleen zolang deze pagina open is en het aan staat
            touching = nil
            while !Task.isCancelled {
                touching = PadReader.shared.finger.map(\.works)
                pads = PadReader.shared.count; seen = PadReader.shared.seen
                let keys = PadLayer.list(UserDefaults.standard.string(forKey: "padKeys") ?? "").map(\.key)
                held = PadKey.held(keys).map { keys[$0].title } ?? ""
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
    }
}

// MARK: Toetsen

private struct KeysPart: View {
    @AppStorage("padKeys") private var raw = ""

    var body: some View {
        let layers = PadLayer.list(raw)
        Section {
            ForEach(Array(layers.enumerated()), id: \.offset) { i, l in
                HStack {
                    PadKeyRecorder(title: l.key.title, taken: layers.map(\.key).filter { $0 != l.key }) { k in change { $0[i].key = k } }
                    Spacer()
                    OptionsButton(L("Own layout"), marked: !l.own.isEmpty) {
                        Text("What the edges do while you hold \(l.key.title)").font(.headline)
                        ForEach(PadLayer.zones, id: \.self) { z in
                            Picker(z.title, selection: Binding(get: { l.own[z] ?? "" }, set: { v in change { $0[i].own[z] = v.isEmpty ? nil : v } })) {
                                Text("As usual").tag("")
                                Divider()
                                ForEach(PadSlide.levels, id: \.self) { Text($0.title).tag($0.rawValue) }
                                Divider()
                                ForEach(PadSlide.shots, id: \.self) { Text($0.title).tag($0.rawValue) }
                            }
                        }
                    }
                    if layers.count > 1 {
                        Button { change { $0.remove(at: i) } } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(.borderless).help("Remove").accessibilityLabel("Remove")
                    }
                }
                if l.key.typesToo { Text("\(l.key.title) keeps typing while you hold it. Add ⌘, ⌥ or ⌃ to prevent that.").font(.caption).foregroundStyle(.orange) }
            }
            if layers.count < PadLayer.most {
                PadKeyRecorder(title: L("Add a key or combination…"), taken: layers.map(\.key)) { k in change { $0.append(PadLayer(key: k)) } }
            }
        } header: {
            Text("Hold one of these")
        } footer: {
            Text("Click a key to record another one. Any key or combination works; Esc stops recording. The sliders button gives a key its own layout.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func change(_ f: (inout [PadLayer]) -> Void) {
        var l = PadLayer.list(raw)
        f(&l)
        raw = PadLayer.raw(l)
    }
}

// MARK: Randen

private struct EdgesPart: View {
    @AppStorage(PadZone.left.tapKey) private var tapLeft = PadTaps.start(.left)
    @AppStorage(PadZone.right.tapKey) private var tapRight = PadTaps.start(.right)
    @AppStorage(PadZone.top.tapKey) private var tapTop = PadTaps.start(.top)
    @AppStorage(PadZone.bottom.tapKey) private var tapBottom = PadTaps.start(.bottom)
    @AppStorage("padStep") private var step = 1
    @AppStorage("padSpan") private var span = 5
    @AppStorage("padPress") private var press = 3
    @AppStorage("padHaptic") private var haptic = true
    @AppStorage("padWidth") private var width = 10.0
    @AppStorage("padFreeWidth") private var freeWidth = 4.0
    @AppStorage("padKeys") private var keys = ""
    @AppStorage("padSizes") private var sizes = ""
    @AppStorage("padFreeSizes") private var freeSizes = ""
    @AppStorage("padCornerTop") private var cornerTop = false
    @AppStorage("padCornerBottom") private var cornerBottom = false
    @AppStorage(PadZone.left.key) private var left = "brightness"
    @AppStorage(PadZone.right.key) private var right = "volume"
    @AppStorage(PadZone.top.key) private var top = "scrub"
    @AppStorage(PadZone.bottom.key) private var bottom = "off"
    @AppStorage(PadZone.left.freeKey) private var freeLeft = false
    @AppStorage(PadZone.right.freeKey) private var freeRight = false
    @AppStorage(PadZone.top.freeKey) private var freeTop = false
    @AppStorage(PadZone.bottom.freeKey) private var freeBottom = false
    @ObservedObject private var spot = PadSpot.shared

    /// Is er een rand (ook bij een toets met een eigen indeling) die door video of muziek schuift?
    private var scrubs: Bool { [left, right, top, bottom].contains("scrub") || PadLayer.list(keys).contains { $0.own.values.contains("scrub") } }
    private var anyFree: Bool { freeLeft && PadZone.slides(left) || freeRight && PadZone.slides(right) || freeTop && PadZone.slides(top) || freeBottom && PadZone.slides(bottom) || [tapLeft, tapRight, tapTop, tapBottom].contains { let t = PadTaps($0); return t.works && t.free } }

    var body: some View {
        OneEdge(zone: spot.edge).id(spot.edge)
        Section {
            Button { spot.more.toggle() } label: {
                HStack {
                    Text("More options")
                    Spacer()
                    Image(systemName: "chevron.right").rotationEffect(.degrees(spot.more ? 90 : 0)).foregroundStyle(.secondary)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityValue(spot.more ? Text("On") : Text("Off"))
            if spot.more { more }
        }
    }

    @ViewBuilder private var more: some View {
        WidthRow(title: "Width of all edges", value: $width, own: $sizes)
        if anyFree { WidthRow(title: "Width without a key", value: $freeWidth, own: $freeSizes) }
        if top != "off" || PadTaps(tapTop).works {
            Picker("Top corners belong to", selection: $cornerTop) { Text("Left and right").tag(false); Text("Top edge").tag(true) }
        }
        if bottom != "off" || PadTaps(tapBottom).works {
            Picker("Bottom corners belong to", selection: $cornerBottom) { Text("Left and right").tag(false); Text("Bottom edge").tag(true) }
        }
        if scrubs {
            Picker(selection: $span) {
                ForEach([1, 2, 5, 10, 30], id: \.self) { Text("\($0) min").tag($0) }
                Text("The whole video").tag(0)
            } label: {
                Text("Video or music: one full slide is")
                Text("Like dragging the bar under a YouTube video. Right or up goes forward, left or down goes back.")
            }
        }
        Picker("Steps", selection: $step) { ForEach([1, 2, 5, 10], id: \.self) { Text("\($0)%").tag($0) } }
        Picker(selection: $press) {
            Text("Off").tag(1)
            ForEach([2, 3, 5], id: \.self) { Text("\($0)× as big").tag($0) }
        } label: {
            Text("Press down while sliding for bigger steps")
            Text("Press the trackpad in without lifting your finger. Works for video too, unless that edge is set to Absolute.")
        }
        Toggle("Small taps under your finger", isOn: $haptic)
    }
}

/// Alles van één rand: wat hij doet, hoe breed hij is en of hij ook zonder toets werkt.
private struct OneEdge: View {
    let zone: PadZone
    @ObservedObject private var spot = PadSpot.shared
    @AppStorage("padWidth") private var width = 10.0
    @AppStorage("padFreeWidth") private var freeWidth = 4.0
    @AppStorage("padSizes") private var sizes = ""
    @AppStorage("padFreeSizes") private var freeSizes = ""
    @AppStorage private var what: String
    @AppStorage private var free: Bool
    @AppStorage private var tapRaw: String

    init(zone: PadZone) { self.zone = zone; _tapRaw = AppStorage(wrappedValue: PadTaps.start(zone), zone.tapKey); _what = AppStorage(wrappedValue: "off", zone.key); _free = AppStorage(wrappedValue: false, zone.freeKey) }

    var body: some View {
        let slides = PadZone.slides(what), taps = PadTaps(tapRaw), looseTaps = taps.works && taps.free
        Section {
            Picker(selection: $spot.edge) {
                ForEach(PadLayer.zones, id: \.self) { Text($0.title).tag($0) }
            } label: {
                Text("Edge")
                Text("Or click one in the picture.")
            }
            EdgeRow(zone: zone)
            if what != "off" || taps.works { OneWidth(title: "Edge width", zone: zone, common: width, own: $sizes) }
            if slides {   // een schermafbeelding werkt alleen met toets: anders gaat het per ongeluk
                Toggle(isOn: $free) {
                    Text("Works without a key too")
                    Text("Just slide along the edge, without holding anything.")
                }
            }
            if slides && free || looseTaps { OneWidth(title: "Width without a key", zone: zone, common: freeWidth, own: $freeSizes) }
        } header: {
            Text("Slide along an edge")
        } footer: {
            if slides, free { Text("It only counts if your finger lands on the edge and then slides along it. Dragging something to the edge, clicking and typing are left alone.")
                .font(.caption).foregroundStyle(.secondary) }
        }
        TapPart(zone: zone, raw: $tapRaw)
    }
}

/// De knoppen van één rand: geen, twee of drie, en wat elke knop doet.
private struct TapPart: View {
    let zone: PadZone
    @Binding var raw: String

    var body: some View {
        let t = PadTaps(raw), side = zone == .left || zone == .right
        Section {
            Picker(selection: Binding(get: { t.count }, set: { n in change { $0.count = n } })) {
                Text("None").tag(0); Text(verbatim: "2").tag(2); Text(verbatim: "3").tag(3)
            } label: {
                Text("Buttons when you tap")
                Text("Sliding keeps working: a tap is a button, moving along the edge is a slide.")
            }
            .pickerStyle(.segmented)
            ForEach(t.places, id: \.self) { i in
                LabeledContent(side ? [L("Top"), L("Middle"), L("Bottom")][i] : [L("Left"), L("Middle"), L("Right")][i]) {
                    ActionMenu(now: t.actions[i]) { a in change { $0.actions[i] = a } }
                }
            }
            if t.works {
                Toggle(isOn: Binding(get: { t.free }, set: { v in change { $0.free = v } })) {
                    Text("Tapping works without a key too")
                    Text("Every short tap on this edge then presses a button, also when you only meant to click.")
                }
            }
        } header: {
            Text("Tap an edge")
        }
    }

    private func change(_ f: (inout PadTaps) -> Void) {
        var t = PadTaps(raw)
        f(&t)
        raw = t.raw
    }
}

/// Menu met alles wat een vorm of knop kan doen.
private struct ActionMenu: View {
    let now: PadAction, pick: (PadAction) -> Void

    var body: some View {
        Menu(now.title) {
            ForEach(PadAction.fixed, id: \.id) { a in Button { pick(a) } label: { Label(a.title, systemImage: a.icon) } }
            Section("Screenshot") {   // geen submenu: dat klapt op een trackpad te makkelijk dicht
                ForEach(PadShot.allCases, id: \.self) { s in Button { choose(s) } label: { Label(s.short, systemImage: s.icon) } }
            }
            Divider()
            Button("Open an app…") { chooseApp() }
        }
        .fixedSize()
    }

    private func choose(_ s: PadShot) {
        pick(.shot(s))
        // Pas vragen als het menu dicht is
        if s.needsPermission, !PadShot.allowed { DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { PadShot.ask() } }
    }

    private func chooseApp() {
        let p = NSOpenPanel()
        p.allowedContentTypes = [.application]
        p.directoryURL = URL(fileURLWithPath: "/Applications")
        guard p.runModal() == .OK, let u = p.url, let id = Bundle(url: u)?.bundleIdentifier else { return }
        pick(.app(id))
    }
}

/// Breedte van één rand; hetzelfde als de lijn in het plaatje verslepen.
private struct OneWidth: View {
    let title: LocalizedStringKey, zone: PadZone, common: Double
    @Binding var own: String
    var body: some View {
        let mm = PadReader.shared.size, aspect = mm.width / mm.height
        let now = PadSizes.all(common: common, own: own, aspect: aspect)[zone] ?? common
        LabeledContent(title) {
            HStack {
                Slider(value: Binding(get: { now }, set: { own = PadSizes.setting(zone, $0, common: common, own: own, aspect: aspect) }), in: PadSizes.range) { Text(title) }
                    .labelsHidden().frame(width: 150)
                Text(verbatim: "\(Int((now / 100 * mm.width).rounded())) mm").monospacedDigit().foregroundStyle(.secondary).frame(width: 46, alignment: .trailing)
            }
        }
    }
}

/// Alle randen tegelijk; per rand slepen kan in het plaatje. Opgeslagen in procenten van de breedte, getoond in millimeters.
private struct WidthRow: View {
    let title: LocalizedStringKey
    @Binding var value: Double
    @Binding var own: String
    private var shown: String { own.isEmpty ? "\(Int((value / 100 * PadReader.shared.size.width).rounded())) mm" : "≠" }
    var body: some View {
        LabeledContent {
            HStack {
                Slider(value: Binding(get: { value }, set: { value = $0; own = "" }), in: 2...20, step: 1) { Text(title) }.labelsHidden().frame(width: 150)
                Text(shown).monospacedDigit().foregroundStyle(.secondary)
                    .frame(width: 46, alignment: .trailing).help(own.isEmpty ? "" : L("Different per edge"))
            }
        } label: {
            Text(title)
            Text(own.isEmpty ? "All edges at once. Drag a line in the picture to change just one." : "Different per edge. Move the slider to make them all the same again.")
        }
    }
}

private struct EdgeRow: View {
    let zone: PadZone
    @AppStorage private var what: String
    @AppStorage private var mode: String
    @AppStorage private var speed: Double
    @AppStorage private var flip: Bool

    init(zone: PadZone) {
        self.zone = zone
        _what = AppStorage(wrappedValue: "off", zone.key)
        _mode = AppStorage(wrappedValue: "relative", zone.modeKey)
        _speed = AppStorage(wrappedValue: 1, zone.speedKey)
        _flip = AppStorage(wrappedValue: false, zone.flipKey)
    }

    var body: some View {
        HStack {
            Picker("What it does", selection: $what) {
                ForEach(PadSlide.levels, id: \.self) { Label($0.title, systemImage: $0.icon).tag($0.rawValue) }
                Divider()
                ForEach(PadSlide.shots, id: \.self) { Label($0.title, systemImage: $0.icon).tag($0.rawValue) }
            }
            if PadShot(rawValue: what) == nil { OptionsButton(L("Options"), marked: mode == "absolute" || speed != 1 || flip) {
                Picker("Sliding", selection: $mode) {
                    Text("Relative").tag("relative"); Text("Absolute").tag("absolute")
                }
                .pickerStyle(.segmented)
                Text(mode == "absolute" ? "Where you touch is the value: halfway is 50%." : "Goes up or down from where it is now, wherever you start.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if mode != "absolute", what != PadSlide.scrub.rawValue {
                    Picker("Speed", selection: $speed) {
                        Text("Slow").tag(0.5); Text("Normal").tag(1.0); Text("Fast").tag(2.0)
                    }
                    .pickerStyle(.segmented)
                }
                Toggle("Reverse direction", isOn: $flip)
            } }
        }
    }
}

extension PadZone {
    /// Schuift deze keuze iets? Een schermafbeelding of niets niet.
    static func slides(_ what: String) -> Bool { what != "off" && PadShot(rawValue: what) == nil }
    var title: String {
        switch self { case .left: L("Left edge"); case .right: L("Right edge"); case .top: L("Top edge"); case .bottom: L("Bottom edge"); case .middle: L("Middle") }
    }
}

/// Knopje met schuifregelaars: extra keuzes in een venstertje, zodat de lijst kort blijft. Blauw = er wijkt iets af.
private struct OptionsButton<Content: View>: View {
    let title: String, marked: Bool
    @ViewBuilder let content: Content
    @State private var open = false

    init(_ title: String, marked: Bool, @ViewBuilder content: () -> Content) { self.title = title; self.marked = marked; self.content = content() }

    var body: some View {
        Button { open.toggle() } label: { Image(systemName: "slider.horizontal.3").foregroundStyle(marked ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary)) }
            .buttonStyle(.borderless).help(title).accessibilityLabel(title)
            .popover(isPresented: $open, arrowEdge: .trailing) { VStack(alignment: .leading, spacing: 12) { content }.padding(16).frame(width: 300) }
    }
}

// MARK: Vormen

/// Alleen de tekeningen die je gebruikt; de rest staat in het menu eronder.
private struct ShapesPart: View {
    @AppStorage(PadShape.shownKey) private var list = ""

    var body: some View {
        let shown = PadShape.shown(list), rest = PadShape.allCases.filter { !shown.contains($0) }
        Section {
            ForEach(shown, id: \.self) { ShapeRow(shape: $0) }
            if !rest.isEmpty {
                Menu("Add a drawing…") {
                    ForEach(rest.filter { !$0.isOwn }, id: \.self) { item($0) }
                    Divider()
                    ForEach(rest.filter(\.isOwn), id: \.self) { item($0) }
                }
                .fixedSize()
            }
        } header: {
            Text("Draw in the middle")
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                Text("One stroke, either direction, any size. Not recognised often enough? Press Teach and draw the shape three times your way.")
                Text("Something else in mind? Add “My drawing” and draw it three times.")
            }
            .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func item(_ s: PadShape) -> some View {
        Button {
            PadShape.show(s, true)
            if s.isOwn, s.examples.isEmpty { PadHud.shared.teach(s) }   // zonder voorbeeld valt er niets te herkennen
        } label: {
            Label { Text(s.title) } icon: { Image(nsImage: ShapeOutline(shape: s, learned: s.examples.first ?? []).menuImage) }
        }
    }
}

/// Eén vorm: tekening, naam, leren en wat hij doet.
private struct ShapeRow: View {
    let shape: PadShape
    @AppStorage private var raw: String
    @AppStorage private var own: String
    @ObservedObject private var hud = PadHud.shared

    init(shape: PadShape) {
        self.shape = shape
        _raw = AppStorage(wrappedValue: Prefs.defaults[shape.key] as? String ?? "off", shape.key)
        _own = AppStorage(wrappedValue: "", shape.ownKey)
    }

    var body: some View {
        let now = PadAction(raw), teaching = hud.teaching == shape
        LabeledContent {
            if teaching {
                Text("Hold your key and draw it (\(hud.learned.count)/\(PadShape.lessons))").foregroundStyle(.secondary)
                Button("Stop") { hud.teach(nil) }
            } else {
                // Vastzetten in de lijst: ook met "Niets" blijft de rij staan tot je hem weghaalt
                ActionMenu(now: now) { PadShape.show(shape, true); raw = $0.id }
                if own.isEmpty { Button("Teach") { hud.teach(shape) } } else {
                    Menu("Learned") { Button("Teach again") { hud.teach(shape) }; Button("Forget my version") { own = "" } }.fixedSize()
                }
                Button { raw = "off"; PadShape.show(shape, false) } label: { Image(systemName: "minus.circle") }
                    .buttonStyle(.borderless).help("Remove").accessibilityLabel("Remove")
            }
        } label: {
            HStack(spacing: 10) {
                ShapeOutline(shape: shape, learned: PadShape.unpack(own).first ?? []).stroke(.tint, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round)).frame(width: 18, height: 18)
                Text(shape.title)
            }
        }
    }
}

private struct ShapeOutline: Shape {
    let shape: PadShape, learned: [CGPoint]
    /// Menu's tonen alleen echte plaatjes.
    var menuImage: NSImage {
        let i = NSImage(size: NSSize(width: 16, height: 16), flipped: true) { r in
            guard let c = NSGraphicsContext.current?.cgContext else { return false }
            c.setLineWidth(1.6); c.setLineCap(.round); c.setLineJoin(.round)
            c.addPath((shape.isOwn && learned.isEmpty ? Path { $0.addLines(PadShape.ess.outline.map { CGPoint(x: 2 + $0.0 * 12, y: 2 + $0.1 * 12) }) } : path(in: r.insetBy(dx: 2, dy: 2))).cgPath)
            c.strokePath()
            return true
        }
        i.isTemplate = true
        return i
    }
    func path(in r: CGRect) -> Path {
        if shape == .circle { return Path(ellipseIn: r) }
        // Eigen vorm: je eerste voorbeeld (midden op 0, omhoog is plus)
        let points = shape.isOwn ? learned.map { CGPoint(x: r.midX + $0.x * r.width, y: r.midY - $0.y * r.height) }
            : shape.outline.map { CGPoint(x: r.minX + $0.0 * r.width, y: r.minY + $0.1 * r.height) }
        return Path { $0.addLines(points) }
    }
}

// MARK: Beeld

private struct ScreenPart: View {
    @AppStorage("padHud") private var on = true
    @AppStorage(PadSlide.volume.showKey) private var volume = "apple"
    @AppStorage(PadSlide.brightness.showKey) private var brightness = "apple"
    @AppStorage("padHudPlace") private var place = PadPlace.bottom.rawValue
    @AppStorage("padHudShape") private var shape = "auto"
    @AppStorage("padHudSize") private var size = "normal"
    @AppStorage("padHudNumber") private var number = true
    @AppStorage("padHudMusic") private var music = true
    @AppStorage("padHudLine") private var line = true
    @AppStorage("padHudAction") private var action = true
    @State private var allowed = AppleKeys.allowed

    var body: some View {
        Section {
            Toggle("Show on screen what you do", isOn: $on)
            if on, !allowed, [volume, brightness].contains(where: { $0 == "apple" || $0 == "both" }) {
                LabeledContent {
                    Button("Allow…") { AppleKeys.ask(open: true) }
                } label: {
                    Label("The macOS display needs Accessibility", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                    Text("macOS only shows it for a real key press, so Fusebox has to press the key for you. Switch Fusebox on in the list that opens. Until then you see the Fusebox display.")
                }
            }
        }
        .task {   // toestemming gegeven in Systeeminstellingen: hier meteen bijwerken
            while !Task.isCancelled { allowed = AppleKeys.allowed; try? await Task.sleep(for: .seconds(1)) }
        }
        Section {
            ForEach(PadSlide.levels.filter { $0 != .off }, id: \.self) { ShowRow(kind: $0) }
            Toggle(isOn: $music) { Label("Buttons on the edges", systemImage: "playpause.fill") }
            Toggle(isOn: $line) { Label("Your drawing", systemImage: "scribble.variable") }
            Toggle(isOn: $action) { Label("What a shape does", systemImage: "circle") }
        } header: {
            Text("Per function")
        } footer: {
            Text("macOS is Apple's own display, as if you pressed the keys. It exists for volume and for the brightness of the built-in screen; other screens show the Fusebox display.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .disabled(!on)
        Section("Fusebox display") {
            LabeledContent("Place") {
                VStack(alignment: .trailing, spacing: 8) {
                    PlaceGrid(place: $place)
                    Toggle(PadPlace.pointer.title, isOn: Binding(get: { place == PadPlace.pointer.rawValue },
                                                                 set: { place = $0 ? PadPlace.pointer.rawValue : PadPlace.bottom.rawValue }))
                        .toggleStyle(.checkbox)
                }
            }
            Picker(selection: $shape) {
                Text("Automatic").tag("auto"); Text("Horizontal").tag("wide"); Text("Vertical").tag("tall")
            } label: {
                Text("Direction")
                Text("Automatic is vertical at the left and right of the screen.")
            }
            Picker("Size", selection: $size) { Text("Small").tag("small"); Text("Normal").tag("normal"); Text("Large").tag("large") }
            Toggle("Percentage", isOn: $number)
        }
        .disabled(!on)
        .onChange(of: place + shape + size) { PadHud.shared.preview() }   // meteen laten zien waar het komt
    }
}

/// Wat je ziet bij één functie: een keuze waar macOS een eigen beeld heeft, anders aan of uit.
private struct ShowRow: View {
    let kind: PadSlide
    @AppStorage private var show: String
    init(kind: PadSlide) { self.kind = kind; _show = AppStorage(wrappedValue: kind.hasApple ? "apple" : "own", kind.showKey) }

    var body: some View {
        if kind.hasApple {
            Picker(selection: $show) {
                Text("macOS").tag("apple"); Text("Fusebox").tag("own"); Text("Both").tag("both"); Text("Nothing").tag("off")
            } label: { Label(kind.title, systemImage: kind.icon) }
        } else {
            Toggle(isOn: Binding(get: { show != "off" }, set: { show = $0 ? "own" : "off" })) { Label(kind.title, systemImage: kind.icon) }
        }
    }
}

/// Klein scherm met negen plekken om op te klikken.
private struct PlaceGrid: View {
    @Binding var place: String

    var body: some View {
        VStack(spacing: 0) {
            ForEach(PadPlace.grid, id: \.self) { row in
                HStack(spacing: 0) {
                    ForEach(row, id: \.self) { p in
                        let on = place == p.rawValue
                        Button { place = p.rawValue } label: {
                            Capsule().fill(on ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary.opacity(0.35)))
                                .frame(width: p.isSide ? 6 : 22, height: p.isSide ? 22 : 6)
                                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: p.alignment)
                                .padding(6).contentShape(.rect)
                        }
                        .buttonStyle(.plain).help(p.title).accessibilityLabel(p.title).accessibilityAddTraits(on ? .isSelected : [])
                    }
                }
            }
        }
        .frame(width: 168, height: 105)
        .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.secondary.opacity(0.4)))
    }
}

/// Het trackpad van boven, op schaal: welk deel doet wat, waar de grens ligt (vlak = met toets, streepjeslijn = zonder toets),
/// en waar je vinger nu is. De stip kleurt als het paneel meedoet.
private struct PadPicture: View {
    @AppStorage(PadZone.left.key) private var left = "brightness"
    @AppStorage(PadZone.right.key) private var right = "volume"
    @AppStorage(PadZone.top.key) private var top = "scrub"
    @AppStorage(PadZone.bottom.key) private var bottom = "off"
    @AppStorage(PadZone.left.freeKey) private var freeLeft = false
    @AppStorage(PadZone.right.freeKey) private var freeRight = false
    @AppStorage(PadZone.top.freeKey) private var freeTop = false
    @AppStorage(PadZone.bottom.freeKey) private var freeBottom = false
    @AppStorage("trackpad") private var on = false
    @AppStorage(PadZone.left.tapKey) private var tapLeft = PadTaps.start(.left)
    @AppStorage(PadZone.right.tapKey) private var tapRight = PadTaps.start(.right)
    @AppStorage(PadZone.top.tapKey) private var tapTop = PadTaps.start(.top)
    @AppStorage(PadZone.bottom.tapKey) private var tapBottom = PadTaps.start(.bottom)
    @AppStorage("padWidth") private var width = 10.0
    @AppStorage("padFreeWidth") private var freeWidth = 4.0
    @AppStorage("padSizes") private var sizes = ""
    @AppStorage("padFreeSizes") private var freeSizes = ""
    @AppStorage("padCornerTop") private var cornerTop = false
    @AppStorage("padCornerBottom") private var cornerBottom = false
    @ObservedObject private var hud = PadHud.shared
    @ObservedObject private var spot = PadSpot.shared

    /// Wat er in het plaatje staat: vlakken met toets of stroken zonder toets.
    private struct Plan {
        let s: CGSize, has: [PadZone: Bool], depth: [PadZone: CGFloat], topCorners: Bool, bottomCorners: Bool
        func size(_ z: PadZone) -> CGFloat { has[z] == true ? depth[z] ?? 0 : 0 }
        func rect(_ z: PadZone) -> CGRect {
            let l = size(.left), r = size(.right), t = size(.top), b = size(.bottom)
            switch z {
            case .left, .right:
                let y0 = topCorners ? t : 0, y1 = s.height - (bottomCorners ? b : 0)
                return CGRect(x: z == .left ? 0 : s.width - r, y: y0, width: z == .left ? l : r, height: y1 - y0)
            case .top: return CGRect(x: topCorners ? 0 : l, y: 0, width: s.width - (topCorners ? 0 : l + r), height: t)
            case .bottom: return CGRect(x: bottomCorners ? 0 : l, y: s.height - b, width: s.width - (bottomCorners ? 0 : l + r), height: b)
            case .middle: return CGRect(x: l, y: t, width: s.width - l - r, height: s.height - t - b)
            }
        }
    }

    var body: some View {
        let mm = PadReader.shared.size, aspect = mm.width / mm.height, s = CGSize(width: 330, height: 330 / aspect)
        let what: [PadZone: String] = [.left: left, .right: right, .top: top, .bottom: bottom]
        let taps = [PadZone.left: tapLeft, .right: tapRight, .top: tapTop, .bottom: tapBottom].mapValues { PadTaps($0) }
        let keyed = plan(s, aspect, width, sizes, what.reduce(into: [:]) { $0[$1.key] = $1.value != "off" || taps[$1.key]?.works == true })
        let slides = what.mapValues { $0 != "off" && PadShot(rawValue: $0) == nil }
        let on2: [PadZone: Bool] = [.left: freeLeft, .right: freeRight, .top: freeTop, .bottom: freeBottom]
        let free = plan(s, aspect, freeWidth, freeSizes, slides.reduce(into: [:]) { $0[$1.key] = $1.value && on2[$1.key] == true || taps[$1.key]?.works == true && taps[$1.key]?.free == true })
        let edges = PadSizes.zones.filter { keyed.has[$0] == true }, loose = PadSizes.zones.filter { free.has[$0] == true }
        VStack(spacing: 8) {
            ZStack(alignment: .topLeading) {
                cell(.middle, "scribble.variable", keyed.rect(.middle))
                if spot.part == .edges {   // een rand die niets doet is hier ook aan te klikken
                    let every = plan(s, aspect, width, sizes, what.mapValues { _ in true })
                    ForEach(PadSizes.zones.filter { !edges.contains($0) }, id: \.self) { z in cell(z, "plus", every.rect(z)) }
                }
                ForEach(edges, id: \.self) { z in cell(z, taps[z]?.works == true ? "" : icon(what[z] ?? "off"), keyed.rect(z)) }
                ForEach(loose, id: \.self) { z in Path(free.rect(z)).fill(.orange.opacity(hud.touched == z ? 0.5 : 0.22)).allowsHitTesting(false) }
                ForEach(edges.filter { taps[$0]?.works == true }, id: \.self) { z in TapMarks(taps: taps[z]!, side: z == .left || z == .right, rect: keyed.rect(z), pad: s) }
                if on { FingerDot().allowsHitTesting(false) }
                ForEach(edges, id: \.self) { z in EdgeHandle(zone: z, rect: keyed.rect(z), size: s, color: .accentColor, dashed: false, at: 0.36) { set(z, $0, aspect, free: false) } }
                ForEach(loose, id: \.self) { z in EdgeHandle(zone: z, rect: free.rect(z), size: s, color: .orange, dashed: true, at: 0.64) { set(z, $0, aspect, free: true) } }
            }
            .frame(width: s.width, height: s.height)
            .coordinateSpace(.named("pad"))
            .clipShape(.rect(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(.secondary.opacity(0.5)).allowsHitTesting(false))
            HStack(spacing: 16) {
                if !edges.isEmpty {
                    Label { Text("With a key: \(millimetres(keyed, edges, mm)) mm") } icon: {
                        RoundedRectangle(cornerRadius: 3).fill(.tint.opacity(0.18)).strokeBorder(.tint.opacity(0.6)).frame(width: 14, height: 10)
                    }
                }
                if !loose.isEmpty {
                    Label { Text("Without a key: \(millimetres(free, loose, mm)) mm") } icon: {
                        RoundedRectangle(cornerRadius: 3).fill(.orange.opacity(0.3)).strokeBorder(.orange, style: StrokeStyle(lineWidth: 1.2, dash: [3, 2])).frame(width: 14, height: 10)
                    }
                }
            }
            .font(.caption).foregroundStyle(.secondary)
        }
        .padding(.top, 4)
        .accessibilityHidden(true)
    }

    private func plan(_ s: CGSize, _ aspect: Double, _ width: Double, _ own: String, _ has: [PadZone: Bool]) -> Plan {
        let p = PadGesture.Parts(width: width / 100, depth: PadSizes.depth(own, aspect: aspect))
        var depth: [PadZone: CGFloat] = [:]
        for z in PadSizes.zones { depth[z] = p.size(z, aspect: aspect) * (z == .left || z == .right ? s.width : s.height) }
        return Plan(s: s, has: has, depth: depth, topCorners: cornerTop, bottomCorners: cornerBottom)
    }

    /// Eén rand versleept naar `part` van de breedte.
    private func set(_ z: PadZone, _ part: Double, _ aspect: Double, free: Bool) {
        if free { freeSizes = PadSizes.setting(z, part * 100, common: freeWidth, own: freeSizes, aspect: aspect) }
        else { sizes = PadSizes.setting(z, part * 100, common: width, own: sizes, aspect: aspect) }
        spot.edge = z
    }

    /// "14", of "6–14" als de randen verschillen.
    private func millimetres(_ p: Plan, _ zones: [PadZone], _ mm: CGSize) -> String {
        let v = zones.map { Int((p.size($0) / p.s.width * mm.width).rounded()) }
        guard let a = v.min(), let b = v.max() else { return "0" }
        return a == b ? "\(a)" : "\(a)–\(b)"
    }
    private func icon(_ what: String) -> String { (PadSlide(rawValue: what) ?? .off).icon }

    private func cell(_ z: PadZone, _ icon: String, _ r: CGRect) -> some View {
        let lit = hud.touched == z, edge = z != .middle, chosen = spot.part == .edges && spot.edge == z
        return ZStack {
            Rectangle().fill(lit ? AnyShapeStyle(.tint.opacity(0.5)) : chosen ? AnyShapeStyle(.tint.opacity(0.35)) : edge ? AnyShapeStyle(.tint.opacity(icon == "plus" ? 0.05 : 0.14)) : AnyShapeStyle(.quaternary.opacity(0.4)))
            if !icon.isEmpty { Image(systemName: icon).font(.system(size: 10)).foregroundStyle(lit ? .primary : .secondary) }
        }
        .frame(width: max(0, r.width), height: max(0, r.height))
        .contentShape(.rect)
        .onTapGesture { if edge { spot.edge = z; spot.part = .edges } }
        .position(x: r.midX, y: r.midY)
    }
}

/// De knoppen van één rand in het plaatje. De grenzen lopen over het hele trackpad, ook waar de hoek van een andere rand is: zo tikt het ook.
private struct TapMarks: View {
    let taps: PadTaps, side: Bool, rect: CGRect, pad: CGSize
    var body: some View {
        let long = side ? pad.height : pad.width, from = side ? rect.minY : rect.minX, to = side ? rect.maxY : rect.maxX, n = CGFloat(taps.count)
        ZStack {
            Path { p in
                for i in 1..<max(2, taps.count) {
                    let at = long * CGFloat(i) / n
                    p.move(to: side ? CGPoint(x: rect.minX + 3, y: at) : CGPoint(x: at, y: rect.minY + 3))
                    p.addLine(to: side ? CGPoint(x: rect.maxX - 3, y: at) : CGPoint(x: at, y: rect.maxY - 3))
                }
            }
            .stroke(.secondary.opacity(0.6), lineWidth: 1)
            ForEach(Array(taps.places.enumerated()), id: \.offset) { i, place in
                let at = (max(from, long * CGFloat(i) / n) + min(to, long * CGFloat(i + 1) / n)) / 2
                PadIcon(action: taps.actions[place], size: 10).foregroundStyle(.secondary).position(x: side ? rect.midX : at, y: side ? at : rect.midY)
            }
        }
        .frame(width: pad.width, height: pad.height)
        .allowsHitTesting(false)
    }
}

/// De grens van één rand, met een greepje om hem te verslepen.
private struct EdgeHandle: View {
    let zone: PadZone, rect: CGRect, size: CGSize, color: Color, dashed: Bool
    let at: CGFloat   // waar op de lijn het greepje zit; met en zonder toets naast elkaar
    let set: (Double) -> Void

    var body: some View {
        let side = zone == .left || zone == .right
        let x = zone == .left ? rect.maxX : rect.minX, y = zone == .top ? rect.maxY : rect.minY
        ZStack {
            Path { p in
                if side { p.move(to: CGPoint(x: x, y: rect.minY)); p.addLine(to: CGPoint(x: x, y: rect.maxY)) } else { p.move(to: CGPoint(x: rect.minX, y: y)); p.addLine(to: CGPoint(x: rect.maxX, y: y)) }
            }
            .stroke(color, style: StrokeStyle(lineWidth: 1.5, dash: dashed ? [5, 3] : []))
            .allowsHitTesting(false)
            Capsule().fill(color).stroke(.white.opacity(0.8), lineWidth: 1)
                .frame(width: side ? 6 : 26, height: side ? 26 : 6)
                .padding(6).contentShape(.rect)   // ruimer te pakken dan je ziet
                .pointerStyle(side ? .columnResize : .rowResize)
                .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("pad")).onChanged { g in
                    let d = switch zone {
                    case .left: g.location.x
                    case .right: size.width - g.location.x
                    case .top: g.location.y
                    default: size.height - g.location.y
                    }
                    set(Double(d / size.width))
                })
                .position(x: side ? x : rect.minX + rect.width * at, y: side ? rect.minY + rect.height * at : y)
        }
        .frame(width: size.width, height: size.height)
    }
}

/// Je vinger op het plaatje. Eigen klok, zodat alleen de stip opnieuw getekend wordt; stopt met de pagina.
/// Druk je het trackpad in, dan wordt de stip groter; elke klik geeft een kring die uitdijt.
private struct FingerDot: View {
    /// Laatste plek: bij een snelle tik is je vinger al weg voordat de klik komt.
    private final class Last { var spot: PadReader.Spot?, at = Date.distantPast }
    @State private var last = Last()

    private func state(_ now: Date) -> (spot: PadReader.Spot, touching: Bool, down: Bool, age: Double)? {
        let f = PadReader.shared.finger, age = PadReader.sinceClick
        if let f { last.spot = f; last.at = now }
        guard let spot = f ?? last.spot, f != nil || now.timeIntervalSince(last.at) < 0.6 && age < 0.4 else { return nil }
        return (spot, f != nil, f != nil && PadReader.buttonDown, age)
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30)) { t in
            let now = state(t.date)   // hier lezen: een Canvas zonder nieuwe waarde tekent SwiftUI niet opnieuw
            Canvas { c, s in
                guard let (f, touching, down, age) = now else { return }
                func circle(_ r: CGFloat) -> Path { Path(ellipseIn: CGRect(x: f.x * s.width - r, y: (1 - f.y) * s.height - r, width: 2 * r, height: 2 * r)) }
                if age < 0.4 { c.stroke(circle(10 + 60 * age), with: .color(.white.opacity(1 - age / 0.4)), lineWidth: 3) }
                guard touching else { return }
                c.fill(circle(down ? 12 : 8), with: .color(f.works ? .green : down ? .white : .gray.opacity(0.7)))
                c.stroke(circle(down ? 12 : 8), with: .color(down ? .accentColor : .white), lineWidth: down ? 4 : 2)
            }
        }
        .allowsHitTesting(false)
    }
}
