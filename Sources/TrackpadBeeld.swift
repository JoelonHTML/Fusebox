import AppKit
import SwiftUI

// MARK: - Trackpad: wat je op het scherm ziet. Plek, richting en grootte: Instellingen › Trackpad › Beeld.

/// Waar het beeld komt. Negen vaste plekken, of bij de muisaanwijzer.
enum PadPlace: String, CaseIterable {
    case topLeft, top, topRight, left, center, right, bottomLeft, bottom, bottomRight, pointer
    static let grid: [[PadPlace]] = [[.topLeft, .top, .topRight], [.left, .center, .right], [.bottomLeft, .bottom, .bottomRight]]

    var title: String {
        switch self {
        case .topLeft: L("Top left"); case .top: L("Top"); case .topRight: L("Top right")
        case .left: L("Left"); case .center: L("Centre"); case .right: L("Right")
        case .bottomLeft: L("Bottom left"); case .bottom: L("Bottom"); case .bottomRight: L("Bottom right")
        case .pointer: L("At the pointer")
        }
    }
    var alignment: Alignment {
        switch self {
        case .topLeft: .topLeading; case .top: .top; case .topRight: .topTrailing; case .left: .leading; case .center: .center; case .right: .trailing
        case .bottomLeft: .bottomLeading; case .bottom, .pointer: .bottom; case .bottomRight: .bottomTrailing
        }
    }
    var anchor: UnitPoint { UnitPoint(x: alignment.horizontal == .leading ? 0 : alignment.horizontal == .trailing ? 1 : 0.5,
                                      y: alignment.vertical == .top ? 0 : alignment.vertical == .bottom ? 1 : 0.5) }
    var isSide: Bool { self == .left || self == .right }

    /// Linkeronderhoek van een venster van `size` in het bruikbare deel van het scherm (`v`).
    func origin(_ size: CGSize, in v: CGRect, pointer m: CGPoint) -> CGPoint {
        let gap: CGFloat = 20
        if self == .pointer {
            return CGPoint(x: min(max(m.x - size.width / 2, v.minX), v.maxX - size.width), y: min(max(m.y + 24, v.minY), v.maxY - size.height))
        }
        let a = anchor
        return CGPoint(x: v.minX + gap + (v.width - 2 * gap - size.width) * a.x, y: v.maxY - gap - size.height - (v.height - 2 * gap - size.height) * a.y)
    }
    static func selfTest() {
        let v = CGRect(x: -1000, y: 100, width: 1000, height: 800), s = CGSize(width: 300, height: 200), m = CGPoint(x: -10, y: 890)
        precondition(PadPlace.topLeft.origin(s, in: v, pointer: m) == CGPoint(x: -980, y: 680) && PadPlace.bottomRight.origin(s, in: v, pointer: m) == CGPoint(x: -320, y: 120), "hoeken")
        precondition(PadPlace.center.origin(s, in: v, pointer: m) == CGPoint(x: -650, y: 400) && PadPlace.pointer.origin(s, in: v, pointer: m) == CGPoint(x: -300, y: 700), "midden, binnen beeld")
    }
}

@MainActor
final class PadHud: ObservableObject {
    static let shared = PadHud()
    enum Show: Equatable { case level(PadSlide, Int), buttons(PadZone, Int), scrub(Double, Double, Double), draw, note(String, String) }
    @Published private(set) var show = Show.draw
    @Published private(set) var line: [CGPoint] = []
    /// Welk deel je nu aanraakt; ook voor het plaatje in Instellingen.
    @Published var touched: PadZone?
    /// Laatst herkende vorm, voor Instellingen.
    @Published var last = ""
    /// Vorm die je aan het leren bent, met wat er al getekend is.
    @Published private(set) var teaching: PadShape?
    @Published private(set) var learned: [String] = []
    /// De trackpadpagina van Instellingen is open.
    var practising = false
    var screen: NSScreen?
    private var window: NSPanel?
    private var turn = 0
    private var d: UserDefaults { .standard }

    /// `apple`: macOS toont zijn eigen beeld; het onze er alleen bij als je beide koos. Kan macOS het niet (extern scherm), dan het onze.
    func level(_ k: PadSlide, _ v: Int, apple: Bool) {
        if k.show == "off" || apple && k.show == "apple" { return }
        put(.level(k, v))
    }
    func buttons(_ z: PadZone, _ i: Int) { put(.buttons(z, i)) }
    func scrub(_ at: Double, _ length: Double, _ moved: Double) { put(.scrub(at, length, moved)) }
    /// Pas zichtbaar zodra er echt getekend wordt: een gewone tik in het midden laat niets zien.
    func draw() { close(); turn += 1; show = .draw }
    func trace(_ p: CGPoint) { line.append(p); if line.count > 3, window == nil, d.bool(forKey: "padHudLine") { put(.draw) } }
    func note(_ icon: String, _ text: String) { put(.note(icon, text)) }

    /// Voorbeeld vanuit Instellingen.
    func preview() {
        close()
        screen = NSApp.keyWindow?.screen ?? NSScreen.main
        put(.level(.volume, Int(Volume.sound.now ?? 60)))
        closeSoon(after: 1.6)
    }

    private func put(_ s: Show) {
        turn += 1
        if show != s { show = s }
        guard d.bool(forKey: "padHud") else { return }
        let scale = max(1, Self.scale), size = NSSize(width: 340 * scale, height: 260 * scale)
        let w = window ?? {
            let w = Self.panel(size)
            w.ignoresMouseEvents = true
            w.contentView = NSHostingView(rootView: PadHudView(hud: self))
            window = w
            return w
        }()
        guard !w.isVisible, let v = (screen ?? NSScreen.main)?.visibleFrame else { return }
        w.setFrame(NSRect(origin: Self.place.origin(size, in: v, pointer: NSEvent.mouseLocation), size: size), display: false)
        w.orderFrontRegardless()
    }

    static var place: PadPlace { PadPlace(rawValue: UserDefaults.standard.string(forKey: "padHudPlace") ?? "") ?? .bottom }
    static var scale: Double { switch UserDefaults.standard.string(forKey: "padHudSize") { case "small": 0.8; case "large": 1.4; default: 1 } }
    static var upright: Bool { switch UserDefaults.standard.string(forKey: "padHudShape") { case "wide": false; case "tall": true; default: place.isSide } }

    func closeSoon(after seconds: Double? = nil) {
        turn += 1
        let mine = turn, usual = if case .note = show { 1.4 } else { 0.7 }
        let wait = seconds ?? usual
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) { MainActor.assumeIsolated { if self.turn == mine { self.close() } } }
    }
    /// Helemaal weggooien: een verborgen venster hoeft geen geheugen of tekenwerk te kosten.
    func close() { window?.orderOut(nil); window?.contentView = nil; window = nil; line = [] }

    // MARK: Leren

    func teach(_ s: PadShape?) { teaching = s; learned = []; PadControl.shared.apply() }
    /// Pas bewaren als alle voorbeelden er zijn: halverwege stoppen laat de oude staan.
    func learn(_ points: [CGPoint]) {
        guard let s = teaching else { return }
        learned.append(PadShape.pack(points))
        note("graduationcap", "\(s.title) \(learned.count)/\(PadShape.lessons)")
        guard learned.count >= PadShape.lessons else { return }
        d.set(learned.joined(separator: "\n"), forKey: s.ownKey)
        teach(nil)
    }

    static func panel(_ size: NSSize) -> NSPanel {
        let w = NSPanel(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        w.hidesOnDeactivate = false
        w.canHide = false
        w.isOpaque = false
        w.backgroundColor = .clear
        w.hasShadow = false
        w.isReleasedWhenClosed = false
        w.level = .popUpMenu
        w.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        return w
    }
}

/// Het glas van macOS' eigen volumebeeld: soort 11 van NSGlassEffectView (privé). Bestaat die niet meer, dan gewoon helder Liquid Glass.
private struct HudGlass: NSViewRepresentable {
    let radius: CGFloat
    func makeNSView(context: Context) -> NSGlassEffectView {
        let v = NSGlassEffectView(), set = NSSelectorFromString("set_variant:")
        v.style = .clear
        if v.responds(to: set) { unsafeBitCast(v.method(for: set), to: (@convention(c) (AnyObject, Selector, Int) -> Void).self)(v, set, 11) }
        return v
    }
    func updateNSView(_ v: NSGlassEffectView, context: Context) { v.cornerRadius = radius }
}

/// Teken van een knop; een app met zijn eigen icoon. Niets = een streepje.
struct PadIcon: View {
    let action: PadAction, size: CGFloat
    var body: some View {
        if let i = action.appIcon { Image(nsImage: i).resizable().frame(width: size * 1.5, height: size * 1.5) }
        else { Image(systemName: action == .off ? "minus" : action.icon).symbolVariant(.fill).font(.system(size: size, weight: .medium)) }
    }
}

/// Zoals het volume- en helderheidsbeeld van macOS: Liquid Glass, wit, een balk van zestien blokjes.
struct PadHudView: View {
    @ObservedObject var hud: PadHud
    @AppStorage("padHudNumber") private var number = true

    var body: some View {
        let place = PadHud.place, k = PadHud.scale
        content(tall: PadHud.upright, k)
            .foregroundStyle(.white)
            .shadow(color: .black.opacity(0.25), radius: 2 * k)   // leesbaar op een witte achtergrond
            .background { HudGlass(radius: 32 * k).overlay(Color.black.opacity(0.14), in: .rect(cornerRadius: 32 * k)) }
            .padding(10)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: place.alignment)
            .environment(\.colorScheme, .light)   // donker maakt het glas dof
    }

    @ViewBuilder private func content(tall: Bool, _ k: CGFloat) -> some View {
        switch hud.show {
        case .level(let kind, let v):
            let icon = Image(systemName: kind.icon(at: v)).font(.system(size: 22 * k, weight: .medium)).frame(width: 30 * k, height: 28 * k)
            let text = Text("\(v)").font(.system(size: 13 * k, weight: .semibold)).monospacedDigit().frame(width: 28 * k)
            if tall {
                VStack(spacing: 10 * k) { if number { text }; Blocks(part: Double(v) / 100, tall: true, k: k).frame(width: 5 * k, height: 120 * k); icon }
                    .padding(.vertical, 16 * k).frame(width: 64 * k)
            } else {
                HStack(spacing: 12 * k) { icon; Blocks(part: Double(v) / 100, tall: false, k: k).frame(height: 5 * k); if number { text } }
                    .padding(.horizontal, 20 * k).frame(width: 300 * k, height: 64 * k)
            }
        case .buttons(let z, let on):
            let taps = PadTaps.now(z), layout = tall || z == .left || z == .right ? AnyLayout(VStackLayout(spacing: 8 * k)) : AnyLayout(HStackLayout(spacing: 22 * k))
            layout {
                ForEach(taps.places, id: \.self) { i in
                    PadIcon(action: taps.actions[i], size: 20 * k)
                        .frame(width: 48 * k, height: 48 * k).opacity(i == on ? 1 : 0.55)
                        .background(.white.opacity(i == on ? 0.25 : 0), in: .circle)
                }
            }
            .padding(8 * k)
        case .scrub(let at, let length, let moved):
            HStack(spacing: 12 * k) {
                Image(systemName: moved < 0 ? "backward.fill" : "forward.fill").font(.system(size: 20 * k, weight: .medium)).frame(width: 30 * k)
                VStack(spacing: 6 * k) {
                    Blocks(part: length > 0 ? at / length : 0, tall: false, k: k, count: 1).frame(height: 5 * k)
                    HStack {
                        Text(Self.clock(at))
                        Spacer()
                        Text((moved < 0 ? "−" : "+") + Self.clock(abs(moved))).fontWeight(.semibold)
                        Spacer()
                        Text(Self.clock(length)).opacity(0.7)
                    }
                    .font(.system(size: 11 * k, weight: .medium)).monospacedDigit()
                }
                .padding(.top, 6 * k)
            }
            .padding(.leading, 20 * k).padding(.trailing, 26 * k).frame(width: 300 * k, height: 64 * k)
        case .draw:
            // Trackpad van linksonder, scherm van linksboven
            Path { p in p.addLines(hud.line.map { CGPoint(x: $0.x * 130 * k, y: (1 - $0.y) * 130 * k) }) }
                .stroke(.white, style: StrokeStyle(lineWidth: 5 * k, lineCap: .round, lineJoin: .round))
                .frame(width: 218 * k, height: 130 * k).padding(14 * k)
        case .note(let icon, let text):
            HStack(spacing: 12 * k) {
                Image(systemName: icon).font(.system(size: 20 * k, weight: .medium))
                Text(text).font(.system(size: 14 * k, weight: .medium)).lineLimit(2).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 22 * k).frame(maxWidth: 300 * k, minHeight: 64 * k).fixedSize(horizontal: true, vertical: false)
        }
    }

    /// Balk in blokjes; het laatste blokje vult naar rato, net als bij macOS.
    private struct Blocks: View {
        let part: Double, tall: Bool, k: CGFloat
        var count = 16
        var body: some View {
            Canvas { c, s in
                let long = tall ? s.height : s.width, gap = count > 1 ? 1.5 * k : 0, one = (long - gap * CGFloat(count - 1)) / CGFloat(count)
                func bar(_ from: CGFloat, _ to: CGFloat) -> Path {
                    Path(tall ? CGRect(x: 0, y: s.height - to, width: s.width, height: to - from) : CGRect(x: from, y: 0, width: to - from, height: s.height))
                }
                c.clip(to: Path(roundedRect: CGRect(origin: .zero, size: s), cornerRadius: min(s.width, s.height) / 2))
                let full = min(1, max(0, part)) * Double(count)
                for i in 0..<count {
                    let x = CGFloat(i) * (one + gap)
                    c.fill(bar(x, x + one), with: .color(.white.opacity(0.3)))
                    let f = min(1, max(0, full - Double(i)))
                    if f > 0 { c.fill(bar(x, x + one * f), with: .color(.white)) }
                }
            }
        }
    }

    static func clock(_ s: Double) -> String {
        let v = Int(max(0, s)), rest = String(format: "%02d", v % 60)
        return v >= 3600 ? "\(v / 3600):" + String(format: "%02d", v / 60 % 60) + ":" + rest : "\(v / 60):" + rest
    }
}
