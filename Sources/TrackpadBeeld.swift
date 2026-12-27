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
    enum Show: Equatable { case level(PadSlide, Int), buttons(Int), scrub(Double, Double, Double), draw, note(String, String) }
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
    func buttons(_ i: Int) { put(.buttons(i)) }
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
        let scale = max(1, Self.scale), size = NSSize(width: 340 * scale, height: 240 * scale)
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

struct PadHudView: View {
    @ObservedObject var hud: PadHud
    @AppStorage("theme") private var themeID = "instrument"
    @AppStorage("appearanceMode") private var mode: AppearanceMode = .system
    @AppStorage("padHudNumber") private var number = true
    @Environment(\.colorScheme) private var system

    var body: some View {
        let t = mode.apply(Theme.resolved(themeID), system: system), place = PadHud.place, scale = PadHud.scale
        content(t, tall: PadHud.upright)
            .padding(.horizontal, 18).padding(.vertical, 14)
            .background(t.bg.map { AnyShapeStyle($0) } ?? AnyShapeStyle(.regularMaterial), in: .rect(cornerRadius: 20))
            .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(t.text.opacity(0.15)))
            .scaleEffect(scale, anchor: place.anchor)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: place.alignment)
            .environment(\.colorScheme, t.scheme ?? system)
    }

    @ViewBuilder private func content(_ t: Theme, tall: Bool) -> some View {
        switch hud.show {
        case .level(let kind, let v):
            let layout = tall ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(spacing: 12))
            let icon = Image(systemName: kind.icon(at: v)).font(.system(size: 17, weight: .medium)).foregroundStyle(t.text).frame(width: 26, height: 20)
            let text = Text("\(v)%").font(t.number(15)).foregroundStyle(t.text).fixedSize()
            layout {
                if tall { if number { text.frame(width: 46) } } else { icon }
                bar(t, Double(v) / 100, tall: tall)
                if tall { icon } else if number { text.frame(width: 50, alignment: .trailing) }
            }
        case .buttons(let on):
            let layout = tall ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(spacing: 10))
            layout {
                ForEach(PadControl.buttons.indices, id: \.self) { i in
                    Image(systemName: PadControl.buttons[i].1).font(.system(size: 17, weight: .medium))
                        .foregroundStyle(i == on ? t.accent : t.secondary)
                        .frame(width: 64, height: 32)
                        .background(t.text.opacity(i == on ? 0.16 : 0.06), in: .rect(cornerRadius: 10))
                }
            }
        case .scrub(let at, let length, let moved):
            VStack(spacing: 8) {
                HStack {
                    Text(Self.clock(at)).foregroundStyle(t.text)
                    Spacer()
                    Text((moved < 0 ? "−" : "+") + Self.clock(abs(moved))).foregroundStyle(t.accent)
                    Spacer()
                    Text(Self.clock(length)).foregroundStyle(t.secondary)
                }
                .font(t.number(13))
                bar(t, length > 0 ? at / length : 0, tall: false, long: 230)
            }
            .frame(width: 230)
        case .draw:
            // Trackpad van linksonder, scherm van linksboven
            Path { p in p.addLines(hud.line.map { CGPoint(x: $0.x * 130, y: (1 - $0.y) * 130) }) }
                .stroke(t.accent, style: StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round))
                .frame(width: 208, height: 130)
        case .note(let icon, let text):
            Label(text, systemImage: icon).font(t.label(14)).foregroundStyle(t.text).lineLimit(2).frame(maxWidth: 270)
        }
    }

    private func bar(_ t: Theme, _ part: Double, tall: Bool, long: CGFloat? = nil) -> some View {
        let long = long ?? (tall ? 120 : 160), fill = max(8, long * CGFloat(min(1, max(0, part))))
        return ZStack(alignment: tall ? .bottom : .leading) {
            Capsule().fill(t.text.opacity(0.18))
            Capsule().fill(t.accent).frame(width: tall ? 8 : fill, height: tall ? fill : 8)
        }
        .frame(width: tall ? 8 : long, height: tall ? long : 8)
    }

    static func clock(_ s: Double) -> String {
        let v = Int(max(0, s)), rest = String(format: "%02d", v % 60)
        return v >= 3600 ? "\(v / 3600):" + String(format: "%02d", v / 60 % 60) + ":" + rest : "\(v / 60):" + rest
    }
}
