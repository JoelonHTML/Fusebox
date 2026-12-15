// Tekent het Fusebox-icoon naar een PNG. Draait via build.sh.
// Ontwerp: licht vlak (wit naar lichtgrijs) met een glasrand, drie staafjes zoals op Live: grijs, groen (met glanslijn), donker.
// Gebruik: swift icon/MakeIcon.swift uit.png [mac|ios|banner]
//   mac    (standaard) 1024 px met de squircle op Apple's icoongrid (824 px) en doorzichtige rand
//   ios    1024 px beeldvullend, zonder rand en zonder hoeken (iOS rondt zelf af) → ios/Fusebox/Assets.xcassets/AppIcon.appiconset/icon-1024.png
//   banner 1280 × 640 voor README en GitHub (icon/social-preview.png)
import SwiftUI
import AppKit

let green = Color(red: 0.45, green: 0.80, blue: 0.20), green2 = Color(red: 0.30, green: 0.64, blue: 0.14)
let tileFill = LinearGradient(colors: [.white, Color(white: 0.89)], startPoint: .top, endPoint: .bottom)

/// De drie staafjes op een vlak van 824 × 824.
struct Bars: View {
    func bar<S: ShapeStyle>(_ s: S, _ h: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: 40, style: .continuous).fill(s).frame(width: 128, height: h)
            .shadow(color: .black.opacity(0.16), radius: 18, y: 12)
    }
    var body: some View {
        HStack(alignment: .bottom, spacing: 46) {
            bar(LinearGradient(colors: [Color(white: 0.80), Color(white: 0.72)], startPoint: .top, endPoint: .bottom), 270)
            ZStack(alignment: .top) {
                bar(LinearGradient(colors: [green, green2], startPoint: .top, endPoint: .bottom), 500)
                Capsule().fill(.white.opacity(0.45)).frame(width: 18, height: 160).offset(x: -34, y: 40)
            }
            bar(LinearGradient(colors: [Color(red: 0.16, green: 0.18, blue: 0.24), Color(red: 0.08, green: 0.09, blue: 0.12)], startPoint: .top, endPoint: .bottom), 380)
        }
        .offset(y: 30)
        .frame(width: 824, height: 824)
    }
}

/// Mac: squircle met glasrand in een canvas van 1024.
struct MacIcon: View {
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 185, style: .continuous)
        ZStack {
            shape.fill(tileFill)
            shape.strokeBorder(LinearGradient(colors: [.white, Color(white: 0.8)], startPoint: .top, endPoint: .bottom), lineWidth: 10)
            Bars()
        }
        .frame(width: 824, height: 824)
        .clipShape(shape)
        .frame(width: 1024, height: 1024)
    }
}

/// iPhone: beeldvullend vlak, zelfde verhouding als op de Mac (het 824-vlak opgeschaald naar 1024).
struct PhoneIcon: View {
    var body: some View {
        ZStack {
            Rectangle().fill(tileFill)
            Bars().scaleEffect(1024.0 / 824.0)
        }
        .frame(width: 1024, height: 1024)
    }
}

/// README/GitHub: icoon links, naam en kenmerken rechts, op het donker van de site.
struct Banner: View {
    var body: some View {
        HStack(spacing: 70) {
            MacIcon().scaleEffect(380.0 / 1024).frame(width: 380, height: 380)
            VStack(alignment: .leading, spacing: 0) {
                Text("Fusebox").font(.custom("Ubuntu-Bold", size: 104)).foregroundStyle(.white)
                Text("Clear · Light · Live\nMade for Apple Silicon").font(.custom("Ubuntu-Medium", size: 36))
                    .foregroundStyle(Color(white: 0.78)).lineSpacing(2).padding(.top, 14)
                HStack(spacing: 14) {
                    ForEach(["CPU", "GPU", "RAM", "NET", "Ports"], id: \.self) {
                        Text($0).font(.custom("Ubuntu-Medium", size: 24)).foregroundStyle(.white)
                            .padding(.horizontal, 17).padding(.vertical, 7).background(Capsule().fill(green2))
                    }
                }
                .padding(.top, 30)
            }
        }
        .frame(width: 1280, height: 640)
        .background(Color(red: 0.08, green: 0.09, blue: 0.12))
    }
}

@MainActor func render() {
    let args = CommandLine.arguments
    let out = URL(fileURLWithPath: args.count > 1 ? args[1] : "AppIcon-1024.png")
    let kind = args.count > 2 ? args[2] : "mac"
    if kind == "banner" {   // Ubuntu uit de app zelf
        let fonts = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../Resources/Fonts")
        for f in ["Ubuntu-Bold.ttf", "Ubuntu-Medium.ttf"] {
            CTFontManagerRegisterFontsForURL(fonts.appendingPathComponent(f) as CFURL, .process, nil)
        }
    }
    let view: AnyView = kind == "ios" ? AnyView(PhoneIcon()) : kind == "banner" ? AnyView(Banner()) : AnyView(MacIcon())
    let r = ImageRenderer(content: view)
    r.scale = 1
    guard let cg = r.cgImage else { fatalError("render mislukt") }
    var image = cg
    if kind == "ios" {   // App Store en Xcode willen een icoon zonder doorzichtigheid
        let ctx = CGContext(data: nil, width: cg.width, height: cg.height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
        image = ctx.makeImage()!
    }
    try! NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])!.write(to: out)
}
MainActor.assumeIsolated { render() }
