import SwiftUI
import UniformTypeIdentifiers

// MARK: - Instellingen › Trackpad
// Bovenaan aan/uit en het plaatje om uit te proberen, daaronder één onderdeel tegelijk: toetsen, randen, vormen of beeld.

struct TrackpadSettings: View {
    private enum Part: String, CaseIterable {
        case keys, edges, shapes, screen
        var title: String {
            switch self { case .keys: L("Keys"); case .edges: L("Edges"); case .shapes: L("Shapes"); case .screen: L("On screen") }
        }
    }
    @AppStorage("trackpad") private var on = false
    @State private var part = Part.keys

    var body: some View {
        Section {
            Toggle(isOn: $on) {
                Text("Use the trackpad as a control pad")
                Text("Hold a key and slide, tap or draw with one finger. Let go and it's a normal trackpad again.")
            }
        }
        Section { TryRow(on: on) }.disabled(!on)
        Section {
            Picker("Part", selection: $part) { ForEach(Part.allCases, id: \.self) { Text($0.title).tag($0) } }
                .pickerStyle(.segmented).labelsHidden()
                .onChange(of: part) { if PadHud.shared.teaching != nil { PadHud.shared.teach(nil) } }
        }
        Group {
            switch part {
            case .keys: KeysPart()
            case .edges: EdgesPart()
            case .shapes: ShapesPart()
            case .screen: ScreenPart()
            }
        }
        .disabled(!on)
    }
}

/// Plaatje dat oplicht, met eronder wat Fusebox ziet.
private struct TryRow: View {
    let on: Bool
    @ObservedObject private var hud = PadHud.shared
    @State private var pads = 0
    @State private var seen = 0
    @State private var held = ""
    @State private var touching: Bool?   // vinger erop, en doet het paneel mee

    var body: some View {
        VStack(spacing: 6) {
            PadPicture()
            Text(!on ? L("Off") : touching != nil ? (touching == true ? L("Green: Fusebox responds here") : L("Grey: normal trackpad, Fusebox does nothing")) : pads == 0 ? L("No trackpad found") : held.isEmpty ? (seen > 0 ? L("Trackpad works. Hold your key and touch it.") : L("Hold your key, then touch the trackpad."))
                 : hud.last.isEmpty ? L("Key pressed: \(held)") : L("Key pressed: \(held)  ·  last shape: \(hud.last)"))
                .font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .onAppear { hud.practising = true }
        .onDisappear { hud.practising = false; if hud.teaching != nil { hud.teach(nil) } }
        .task(id: on) {   // alleen zolang deze pagina open is en het aan staat
            touching = nil
            while on, !Task.isCancelled {
                touching = PadReader.shared.finger.map(\.works)
                pads = PadReader.shared.count; seen = PadReader.shared.seen
                let keys = on ? PadLayer.list(UserDefaults.standard.string(forKey: "padKeys") ?? "").map(\.key) : []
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
                                ForEach(PadSlide.allCases, id: \.self) { Text($0.title).tag($0.rawValue) }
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
    @AppStorage("padButtons") private var buttons = true
    @AppStorage("padStep") private var step = 1
    @AppStorage("padSpan") private var span = 5
    @AppStorage("padPress") private var press = 3
    @AppStorage("padHaptic") private var haptic = true
    @AppStorage("padWidth") private var width = 10.0
    @AppStorage("padFreeWidth") private var freeWidth = 4.0

    var body: some View {
        Section("Slide along an edge") { ForEach(PadLayer.zones, id: \.self) { EdgeRow(zone: $0) } }
        Section {
            LabeledContent("Also without a key") { HStack(spacing: 6) { ForEach(PadLayer.zones, id: \.self) { FreeToggle(zone: $0) } } }
            WidthRow(title: "Edge width without a key", value: $freeWidth)
            WidthRow(title: "Edge width with a key", value: $width)
        } footer: {
            Text("Without a key it only counts if your finger lands on the edge and then slides along it. Dragging something to the edge, clicking and typing are left alone.")
                .font(.caption).foregroundStyle(.secondary)
        }
        Section {
            Toggle(isOn: $buttons) {
                Text("Tap the top edge for music")
                Text("Left is previous, middle is play or pause, right is next. Some players don't have all three.")
            }
            Picker("Steps", selection: $step) { ForEach([1, 2, 5, 10], id: \.self) { Text("\($0)%").tag($0) } }
            Picker(selection: $press) {
                Text("Off").tag(1)
                ForEach([2, 3, 5], id: \.self) { Text("\($0)× as big").tag($0) }
            } label: {
                Text("Press down while sliding for bigger steps")
                Text("Press the trackpad in without lifting your finger. Also works for relative scrubbing.")
            }
            Picker("Scrubbing: the whole edge is", selection: $span) {
                ForEach([1, 2, 5, 10, 30], id: \.self) { Text("\($0) min").tag($0) }
                Text("The whole video").tag(0)
            }
            Toggle("Small taps under your finger", isOn: $haptic)
        }
    }
}

private struct FreeToggle: View {
    let zone: PadZone
    @AppStorage private var on: Bool
    @AppStorage private var what: String
    init(zone: PadZone) { self.zone = zone; _on = AppStorage(wrappedValue: false, zone.freeKey); _what = AppStorage(wrappedValue: "off", zone.key) }

    private var place: PadPlace { switch zone { case .left: .left; case .right: .right; case .top: .top; default: .bottom } }
    var body: some View {
        Toggle(place.title, isOn: $on).toggleStyle(.button).disabled(what == "off").help(zone.title)
    }
}

/// Opgeslagen in procenten van de breedte van het trackpad, getoond in millimeters; het plaatje bovenaan loopt mee.
private struct WidthRow: View {
    let title: LocalizedStringKey
    @Binding var value: Double
    var body: some View {
        LabeledContent(title) {
            HStack {
                Slider(value: $value, in: 2...20, step: 1) { Text(title) }.labelsHidden().frame(width: 150)
                Text("\(Int((value / 100 * PadReader.shared.size.width).rounded())) mm" as String).monospacedDigit().foregroundStyle(.secondary).frame(width: 46, alignment: .trailing)
            }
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
            Picker(zone.title, selection: $what) { ForEach(PadSlide.allCases, id: \.self) { Label($0.title, systemImage: $0.icon).tag($0.rawValue) } }
            OptionsButton(L("Options"), marked: mode == "absolute" || speed != 1 || flip) {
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
            }
        }
    }
}

extension PadZone {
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

private struct ShapesPart: View {
    @ObservedObject private var hud = PadHud.shared
    @State private var more = PadShape.more.contains { $0.action != .off }   // iets in gebruik: meteen open

    var body: some View {
        Section {
            ForEach(PadShape.basic, id: \.self) { ShapeRow(shape: $0) }
            DisclosureGroup("More drawings", isExpanded: $more) { ForEach(PadShape.more, id: \.self) { ShapeRow(shape: $0) } }
        } header: {
            Text("Draw in the middle")
        } footer: {
            Text("One stroke, either direction, any size. Not recognised often enough? Press Teach and draw the shape three times your way.")
                .font(.caption).foregroundStyle(.secondary)
        }
        Section {
            ForEach(PadShape.own, id: \.self) { ShapeRow(shape: $0) }
        } header: {
            Text("Your own drawings")
        } footer: {
            Text("Think up any drawing, press Teach and draw it three times.").font(.caption).foregroundStyle(.secondary)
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
                Menu(now.title) {
                    ForEach(PadAction.fixed, id: \.id) { a in Button { raw = a.id } label: { Label(a.title, systemImage: a.icon) } }
                    Divider()
                    Button("Open an app…") { choose() }
                }
                .fixedSize()
                if own.isEmpty { Button("Teach") { hud.teach(shape) } } else {
                    Menu("Learned") { Button("Teach again") { hud.teach(shape) }; Button("Forget my version") { own = "" } }.fixedSize()
                }
            }
        } label: {
            HStack(spacing: 10) {
                ShapeOutline(shape: shape, learned: PadShape.unpack(own).first ?? []).stroke(.tint, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round)).frame(width: 18, height: 18)
                Text(shape.title)
            }
        }
    }

    private func choose() {
        let p = NSOpenPanel()
        p.allowedContentTypes = [.application]
        p.directoryURL = URL(fileURLWithPath: "/Applications")
        guard p.runModal() == .OK, let u = p.url, let id = Bundle(url: u)?.bundleIdentifier else { return }
        raw = PadAction.app(id).id
    }
}

private struct ShapeOutline: Shape {
    let shape: PadShape, learned: [CGPoint]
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
            ForEach(PadSlide.allCases.filter { $0 != .off }, id: \.self) { ShowRow(kind: $0) }
            Toggle(isOn: $music) { Label("Music buttons", systemImage: "playpause.fill") }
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
    @AppStorage("padButtons") private var buttons = true
    @AppStorage("padWidth") private var width = 10.0
    @AppStorage("padFreeWidth") private var freeWidth = 4.0
    @ObservedObject private var hud = PadHud.shared

    var body: some View {
        let mm = PadReader.shared.size, aspect = mm.width / mm.height, w: CGFloat = 330, h = w / aspect
        let e = w * width / 100, rim = h * PadGesture.height(width / 100, aspect: aspect)
        let free = [(PadZone.left, freeLeft && left != "off"), (.right, freeRight && right != "off"), (.top, freeTop && top != "off"), (.bottom, freeBottom && bottom != "off")]
            .filter(\.1).map(\.0)
        VStack(spacing: 8) {
            HStack(spacing: 0) {
                if left != "off" { cell(icon(left), .left).frame(width: e) }
                VStack(spacing: 0) {
                    if buttons || top != "off" {
                        ZStack {
                            cell("", .top)
                            HStack(spacing: 30) {
                                if buttons { ForEach(PadControl.buttons.indices, id: \.self) { Image(systemName: PadControl.buttons[$0].1) } } else { Image(systemName: icon(top)) }
                            }
                            .font(.caption).foregroundStyle(.secondary)
                        }
                        .frame(height: rim)
                    }
                    cell("scribble.variable", .middle)
                    if bottom != "off" { cell(icon(bottom), .bottom).frame(height: rim) }
                }
                if right != "off" { cell(icon(right), .right).frame(width: e) }
            }
            .overlay { ForEach(free, id: \.self) { strip($0, CGSize(width: w, height: h), aspect) } }
            .overlay { if on { FingerDot() } }
            .frame(width: w, height: h)
            .clipShape(.rect(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(.secondary.opacity(0.5)))
            HStack(spacing: 16) {
                Label { Text("With a key: \(millimetres(width, mm)) mm") } icon: {
                    RoundedRectangle(cornerRadius: 3).fill(.tint.opacity(0.18)).strokeBorder(.tint.opacity(0.6)).frame(width: 14, height: 10)
                }
                if !free.isEmpty {
                    Label { Text("Without a key: \(millimetres(freeWidth, mm)) mm") } icon: {
                        RoundedRectangle(cornerRadius: 3).fill(.orange.opacity(0.3)).strokeBorder(.orange, style: StrokeStyle(lineWidth: 1.2, dash: [3, 2])).frame(width: 14, height: 10)
                    }
                }
            }
            .font(.caption).foregroundStyle(.secondary)
        }
        .padding(.top, 4)
        .accessibilityHidden(true)
    }

    private func millimetres(_ percent: Double, _ mm: CGSize) -> Int { Int((percent / 100 * mm.width).rounded()) }
    private func icon(_ what: String) -> String { (PadSlide(rawValue: what) ?? .off).icon }

    /// Strook die ook zonder toets werkt, met een streepjeslijn op de grens.
    private func strip(_ z: PadZone, _ s: CGSize, _ aspect: Double) -> some View {
        let d = z == .left || z == .right ? s.width * freeWidth / 100 : s.height * PadGesture.height(freeWidth / 100, aspect: aspect)
        let r = switch z {
        case .left: CGRect(x: 0, y: 0, width: d, height: s.height)
        case .right: CGRect(x: s.width - d, y: 0, width: d, height: s.height)
        case .top: CGRect(x: 0, y: 0, width: s.width, height: d)
        default: CGRect(x: 0, y: s.height - d, width: s.width, height: d)
        }
        let from = CGPoint(x: z == .left ? r.maxX : r.minX, y: z == .top ? r.maxY : r.minY)
        let to = CGPoint(x: z == .right ? r.minX : r.maxX, y: z == .bottom ? r.minY : r.maxY)
        return ZStack {
            Path(r).fill(.orange.opacity(hud.touched == z ? 0.5 : 0.22))
            Path { $0.move(to: from); $0.addLine(to: to) }.stroke(.orange, style: StrokeStyle(lineWidth: 1.5, dash: [5, 3]))
        }
    }

    private func cell(_ icon: String, _ z: PadZone) -> some View {
        let lit = hud.touched == z, edge = z != .middle
        return ZStack {
            Rectangle().fill(lit ? AnyShapeStyle(.tint.opacity(0.5)) : edge ? AnyShapeStyle(.tint.opacity(0.14)) : AnyShapeStyle(.quaternary.opacity(0.4)))
            if !icon.isEmpty { Image(systemName: icon).font(.system(size: 10)).foregroundStyle(lit ? .primary : .secondary) }
        }
        .border(edge ? AnyShapeStyle(.tint.opacity(0.45)) : AnyShapeStyle(.clear), width: 1)
    }
}

/// Je vinger op het plaatje. Eigen klok, zodat alleen de stip opnieuw getekend wordt; stopt met de pagina.
private struct FingerDot: View {
    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30)) { _ in
            Canvas { c, s in
                guard let f = PadReader.shared.finger else { return }
                let r = CGRect(x: f.x * s.width - 8, y: (1 - f.y) * s.height - 8, width: 16, height: 16)
                c.fill(Path(ellipseIn: r), with: .color(f.works ? .green : .gray.opacity(0.7)))
                c.stroke(Path(ellipseIn: r), with: .color(.white), lineWidth: 2)
            }
        }
        .allowsHitTesting(false)
    }
}
