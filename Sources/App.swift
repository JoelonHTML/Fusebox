import SwiftUI
import ServiceManagement
import UserNotifications

// MARK: - App

/// Venster dicht ≠ app stoppen: zo blijft Meterkast meten (instelling "keepRunning", standaard aan). Alleen ⌘Q stopt echt.
final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    /// Meldingen ook tonen als Fusebox vooraan staat (anders laat macOS ze stil weg).
    /// Klik op "Wat is er nieuw"-melding (of de knop): Settings › About met de changelog openen.
    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let content = response.notification.request.content
        // Aanhoudende piek: "Stop app" of "Show" (ook een klik op de melding zelf opent de app-pagina)
        if [PeakAlert.category, PeakAlert.categoryShow].contains(content.categoryIdentifier),
           let id = content.userInfo["app"] as? String, let name = content.userInfo["name"] as? String {
            let action = response.actionIdentifier
            guard action != UNNotificationDismissActionIdentifier else { return }
            await MainActor.run { PeakAlert.handle(action, id: id, name: name) }
            return
        }
        guard content.categoryIdentifier == Notify.whatsNew else { return }
        await MainActor.run { Hotkey.openSettings(.about) }
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }

    /// Na de naamswijziging (Meterkast → Fusebox) "Open at login" eenmalig opnieuw aanmelden, zodat macOS de nieuwe app start.
    /// Nieuwe versie geopend terwijl er al één in Programma's staat? Dan bijwerken i.p.v. een tweede kopie (Installer.swift).
    func applicationWillFinishLaunching(_ notification: Notification) {
        MainActor.assumeIsolated { Installer.checkOnLaunch() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        UNUserNotificationCenter.current().delegate = self
        // Scherm losgekoppeld (MacBook van de externe schermen): venster dat daar stond terug in beeld.
        // Even wachten: macOS zet de nieuwe schermindeling in stappen neer.
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { MainActor.assumeIsolated { BringBack.rescue() } }
        }
        Notify.registerCategories()
        Hotkey.apply()   // sneltoets om Fusebox te tonen/verbergen
        DockIconRefresh.afterLaunch()   // nieuw icoon na een update: de Dock bewaart anders het oude
        // Meldingen aan maar nog nooit toestemming gevraagd? Dan laat macOS ze stil vallen. Vraagt alleen de eerste keer echt.
        if UserDefaults.standard.bool(forKey: "notify") { Notify.ask() }
        // Eén keer (nieuwe installatie of deze update): actief om meldingen vragen, even na het openen van het venster
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { MainActor.assumeIsolated { Notify.askOnce() } }
        // Ook de andere systeemvragen meteen (na elkaar, niet tegelijk): lokaal netwerk alleen als nog nooit gevraagd, Bluetooth zolang onbeslist
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
            if !UserDefaults.standard.bool(forKey: "lanAsked") { LocalNetworkNudge.ask(); UserDefaults.standard.set(true, forKey: "lanAsked") }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { MainActor.assumeIsolated { BluetoothNudge.ask() } }
        MainActor.assumeIsolated { Updater.shared.start() }   // automatisch bijwerken via GitHub Releases
        MainActor.assumeIsolated { BrightnessMenu.shared.start() }   // zonnetje in de menubalk (instelling "brightnessMenu")
        MainActor.assumeIsolated { PadControl.shared.start() }   // trackpad als bedieningspaneel (instelling "trackpad", standaard uit)
        MainActor.assumeIsolated { RefreshMax.start() }   // hoogste verversing bij aansluiten (instelling "refreshMax", standaard uit)
        let d = UserDefaults.standard
        guard !d.bool(forKey: "loginRefreshedFusebox") else { return }
        d.set(true, forKey: "loginRefreshedFusebox")
        if SMAppService.mainApp.status == .enabled { try? SMAppService.mainApp.unregister(); try? SMAppService.mainApp.register() }
    }
    /// Klik op het Dock-icoon: hoofdvenster terug, waar het laatst stond. De dim-lagen van Helderheid zijn ook
    /// "zichtbare vensters", waardoor macOS anders denkt dat er al iets openstaat en niets doet. Ligt die plek op een
    /// scherm dat niet meer aangesloten is, dan haalt `BringBack` het terug in beeld.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        MainActor.assumeIsolated {
            if !BringBack.show() {
                Hotkey.openMain?()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { MainActor.assumeIsolated { BringBack.rescue() } }
            }
            sender.activate()
            return false
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        !UserDefaults.standard.bool(forKey: "keepRunning")
    }
}

struct MeterkastApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    // @State, niet @StateObject: de App zelf hoeft niet elke 2 s opnieuw (anders worden alle vensters en menubalk-plekjes herbouwd)
    @State private var meter = Meter()
    @AppStorage("menubarStyle") private var style: MenubarStyle = .text
    @AppStorage("menubarMetrics") private var menubarMetrics = "cpu"
    @AppStorage("menubarSplit") private var split = false
    @AppStorage("menuStyle") private var menuStyle: MenuStyle = .panel
    @AppStorage("setupDone") private var setupDone = false
    @AppStorage("appearanceMode") private var mode: AppearanceMode = .system

    var body: some Scene {
        Window("Fusebox", id: "main") {
            RootView(meter: meter).environmentObject(meter)
        }
        .windowToolbarStyle(.unifiedCompact(showsTitle: false))
        .windowBackgroundDragBehavior(.enabled)
        .defaultSize(width: 300, height: 340)
        // Altijd openen bij de start (ook als het venster de vorige keer dicht was); grootte/plek regelt RootView zelf.
        // Behalve na een automatische update terwijl het venster dicht was: dan blijft het dicht.
        .defaultLaunchBehavior(Updater.quietStart == "closed" ? .suppressed : .presented)
        .restorationBehavior(.disabled)

        Settings { SettingsView().environmentObject(meter) }

        Window("Set up Fusebox", id: "setup") { SetupView().environmentObject(meter).preferredColorScheme(mode.scheme) }
            .windowResizability(.contentSize)
            .defaultLaunchBehavior(setupDone ? .suppressed : .presented)
            .restorationBehavior(.disabled)

        extra(0)
        extra(1)
        extra(2)
    }

    /// Menubalk-plekje `i` (1 en 2 alleen bij "elke meting een eigen plekje"), als menu of als paneel.
    @SceneBuilder private func extra(_ i: Int) -> some Scene {
        // Verborgen plekjes volgen de meter niet (scheelt elke 2 s werk voor niets)
        let menu = shown(i, panel: false), panel = shown(i, panel: true)
        MenuBarExtra(isInserted: menu) {
            if menu.wrappedValue { MenuContent().environmentObject(meter) }
        } label: { MenuLabel(index: i, live: menu.wrappedValue).environmentObject(meter) }
        .menuBarExtraStyle(.menu)

        MenuBarExtra(isInserted: panel) {
            if panel.wrappedValue { MenuPanel().environmentObject(meter) }
        } label: { MenuLabel(index: i, live: panel.wrappedValue).environmentObject(meter) }
        .menuBarExtraStyle(.window)
    }

    private func shown(_ i: Int, panel: Bool) -> Binding<Bool> {
        let count = min(Metric.enabled(menubarMetrics).count, 3)
        return Binding(
            get: { style != .off && (menuStyle == .panel) == panel && (i == 0 || (split && style != .icon && i < count)) },
            // macOS zet dit bij het aanmaken soms even op false; dat is geen keuze van de gebruiker, dus niets opslaan.
            set: { _ in })   // weggesleept met ⌘
    }
}

// MARK: - Start (+ zelftest: Meterkast --selftest)

@main enum Entry {
    static func main() {
        Prefs.register()
        LaunchOnce.launched = Date()
        if CommandLine.arguments.contains("--check-docked") { PortReader.check(); return }   // scripts/check-docked.sh: alleen lezen, geen venster
        guard CommandLine.arguments.contains("--selftest") else {
            Updater.takeQuietStart()
            Updater.rollBackIfNeverConfirmed()   // update die nooit goed startte: vorige versie terug, vóór er iets van UI is
            NotificationCenter.default.addObserver(forName: NSApplication.didFinishLaunchingNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { Prefs.applyDock(activate: Updater.quietStart == nil) }
            }
            MeterkastApp.main()
            return
        }
        Prefs.selfTest()
        Alert.selfTest()
        LowImpact.selfTest()
        WifiNearby.selfTest()
        WhatsNew.selfTest()
        Logs.selfTest()
        DDC.selfTest()
        BrightnessMenu.Levels.selfTest()
        RefreshMax.selfTest()
        PadGesture.selfTest()
        SettingsPlacement.selfTest()
        SettingsItem.selfTest()
        RootView.fitSelfTest()
        BringBack.selfTest()
        DockIconRefresh.selfTest()
        LiveLayout.selfTest()
        ReportPDF.selfTest()
        LogRowTest.selfTest()
        Analysis.selfTest()
        DiskScan.selfTest()
        Diag.selfTest()
        Diag.healthSelfTest()
        Updates.selfTest()
        FanController.selfTest()
        FanDust.selfTest()
        ChargeLimit.selfTest()
        SSDHealth.selfTest()
        SSDBench.selfTest()
        LearnedBattery.selfTest()
        NetScanner.selfTest()
        NetScanner.storeSelfTest()
        InternetStats.findSelfTest()
        Installer.selfTest()
        Updater.selfTest()
        Hotkey.selfTest()
        precondition(Meter.watched(statusBar: false, clickThrough: false, label: false) && !Meter.watched(statusBar: false, clickThrough: true, label: true)
                     && !Meter.watched(statusBar: true, clickThrough: false, label: false) && Meter.watched(statusBar: true, clickThrough: false, label: true), "wie kijkt er")
        // Uitgeworpen schijf / herstarte netwerkteller: geen crash, geen absurde waarde in de log
        precondition(Sampler.plausible(1_000_000, 2) && !Sampler.plausible(UInt64(UInt32.max), 2), "herstarte teller")
        var weird = Sample(); weird.diskRead = 9.2e18; weird.down = .infinity
        precondition(weird.csv.contains(",1000000000000000,"), "csv begrensd")
        // Wi-Fi-signaal en accuvermogen (Metrics.swift, Meten.swift)
        precondition(LinkRate.signalText(-52, 36) == "Excellent · −52 dBm · ch 36" && LinkRate.signalText(-70, 0) == "Fair · −70 dBm", "wifi-signaal")
        precondition(NSNumber(value: UInt64(18446744073709551122)).int64Value == -494, "accustroom met teken")
        Ports.selfTest()
        PortTree.describeSelfTest()
        SelfLog.selfTest()
        Spark.selfTest()
        Peaks.selfTest()
        PeakAlert.selfTest()
        Installed.selfTest()
        AppAbout.selfTest()
        Efficiency.selfTest()
        AppMonitor.selfTest()
        NetConnection.selfTest()
        EtherMedia.selfTest()
        MoreInfo.selfTest()
        Power.selfTest()
        let s = Sampler()
        _ = s.sample()
        let m = AppMonitor()
        _ = m.measure(totalCPU: 0, totalMemGB: 0)
        sleep(1)
        let x = s.sample()
        precondition((0...100).contains(x.cpu), "cpu \(x.cpu)")   // 0 kan bij een stille seconde
        precondition((1...100).contains(x.ram), "ram \(x.ram)")
        precondition([1, 2, 4].contains(x.pressure), "druk \(x.pressure)")
        precondition((0...100).contains(x.gpu), "gpu \(x.gpu)")
        precondition(x.temp.map { (10...130).contains($0) } ?? true, "temp \(String(describing: x.temp))")
        precondition(x.down >= 0 && x.up >= 0 && x.diskFreeGB > 0, "net/schijf")
        let avg = Sample.average([x, x])
        precondition(abs(avg.cpu - x.cpu) < 0.001, "gemiddelde")
        var p0 = Sample(), p1 = Sample(); p0.down = 100; p1.down = 300; p1.time = p0.time.addingTimeInterval(5)
        precondition(total([p0, p1], \.down) == 2000 && total([], \.down) == 0, "bytes over een reeks: snelheid × echte tijd")
        precondition(Sampler.coreLoad([30, 10, 60, 0, 5, 0, 15, 0], [10, 0, 40, 0, UInt32.max, 0, 5, 0]) == [60, 37.5]
                     && Sampler.coreLoad([1, 2, 3, 4], []) == [], "per kern")   // incl. teller-wrap en lege nulmeting
        precondition(downsample(Array(repeating: 2.0, count: 1000), to: 10) == Array(repeating: 2.0, count: 10), "downsample")
        precondition(short(1_000_000, bits: true) == "\(one(8)) Mbit/s" && Color(hex: "#FF8000")?.hex == "#FF8000", "eenheden/kleur")
        precondition(Metric.allCases.allSatisfy { (0...1).contains($0.fraction(x)) }, "menubalk-fractie")
        let t0 = Date()
        let apps = m.measure(totalCPU: x.cpu, totalMemGB: x.ramUsedGB)
        let ms = Int(-t0.timeIntervalSinceNow * 1000)
        precondition(apps.count > 5 && apps.contains { $0.id == "macos" }, "apps \(apps.count)")
        precondition(apps.allSatisfy { $0.cpu >= 0 && $0.memGB >= 0 }, "apps negatief")
        let nt = AppMonitor.parseNettop(",bytes_in,bytes_out,\nlaunchd.1,0,0,\nSome App, Helper.v2.4321,1500,200,\nkapot.x,1,2,\n")
        precondition(nt.count == 2 && nt[4321].map { $0 == (1500, 200) } == true && nt[1].map { $0 == (0, 0) } == true, "nettop \(nt)")
        let nr = AppMonitor.netRates([4321: (500, 100), 7: (900, 9)], [4321: (1500, 200), 7: (10, 9), 8: (5, 5)], dt: 2)
        precondition(nr.count == 1 && nr[4321].map { $0 == (500, 50) } == true, "nettop-delta \(nr)")
        let top = apps.prefix(5).map { "\($0.name) \(String(format: "%.1f", $0.cpu))% \(String(format: "%.2f", $0.memGB)) GB" }
        print("apps: \(apps.count) groepen in \(ms) ms; top: \(top.joined(separator: " | "))")
        print("ok:", x.csv, terminator: "")
    }
}

/// Na een update met een nieuw icoon bleef de Dock het oude tonen: hij bewaart iconen in een eigen cache
/// (`com.apple.dock.iconcache` in de gebruikerscache) en ververst die niet als een app zichzelf vervangt.
/// Eén keer per icoonbestand (`CFBundleIconFile` krijgt per ontwerp een eigen naam, zie build.sh): de Dock-tegel van
/// de draaiende app meteen goed zetten, macOS het nieuwe icoon laten registreren, de Dock-cache weggooien en de Dock
/// en het Berichtencentrum herstarten (die komen binnen een seconde vanzelf terug; vensters en meldingen blijven). Nooit bij een verse installatie
/// (dan staat er nog geen oud icoon). Ook zonder Dock-icoon: meldingen, Launchpad en Finder tonen het icoon toch. Sinds ·4 ook de
/// icoonbuffer per gebruiker (`com.apple.iconservices`). Sinds ·5 pas nadat de updater de kopie van de vorige versie heeft gewist (die heeft
/// dezelfde bundle-id en het oude icoon), andere kopieën met het oude icoon worden bij macOS afgemeld, en het merkteken komt pas als het werk
/// gedaan is. Finder ververst zichzelf (getest met een open venster) en wordt niet herstart: dat kan een lopende kopie afbreken.
@MainActor enum DockIconRefresh {
    static let key = "dockIconRefreshed"
    /// Ophogen als de verversing zelf iets nieuws doet: dan draait hij ook bij wie hem al eens had.
    static func mark(_ icon: String?) -> String? { icon.map { $0 + "·5" } }   // ·2: Berichtencentrum; ·3: ook zonder Dock-icoon; ·4: icoonbuffer; ·5: na het wissen van de vorige versie

    static func needed(done: String?, icon: String?, setupDone: Bool) -> Bool {
        guard let icon, !icon.isEmpty, done != mark(icon) else { return false }
        return setupDone || done != nil   // een eerdere versie draaide hier al: er kan een oud icoon in een cache staan
    }

    static func afterLaunch() {
        let d = UserDefaults.standard, icon = Bundle.main.object(forInfoDictionaryKey: "CFBundleIconFile") as? String
        let bundle = Bundle.main.bundleURL
        guard Installer.isInApplications(bundle.resolvingSymlinksInPath()) else { return }   // geen testbuild elders
        let go = needed(done: d.string(forKey: key), icon: icon, setupDone: d.bool(forKey: "setupDone"))
        guard go else { d.set(mark(icon), forKey: key); return }
        if let img = NSImage(contentsOf: bundle.appendingPathComponent("Contents/Resources/\(icon ?? "").icns")) { NSApp.applicationIconImage = img }
        LSRegisterURL(bundle as CFURL, true)
        NSWorkspace.shared.noteFileSystemChanged(bundle.path)
        // Wachten: Updater.confirm wist na 3 s de kopie van de vorige versie, en de Dock moet de app eerst zien draaien
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) {
            unregisterOldCopies(except: bundle)
            var buf = [CChar](repeating: 0, count: Int(PATH_MAX))
            if confstr(_CS_DARWIN_USER_CACHE_DIR, &buf, buf.count) > 0 {
                let cache = String(cString: buf)
                // Dock-tegels, en de icoonbuffer van Finder, Spotlight en Launchpad (beide per gebruiker; macOS bouwt ze vanzelf opnieuw op)
                for name in ["com.apple.dock.iconcache", "com.apple.iconservices"] { try? FileManager.default.removeItem(atPath: cache + name) }
            }
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: bundle.path)   // Finder kijkt opnieuw naar de app
            // Dock, Berichtencentrum en de icoondienst houden het oude icoon in hun geheugen; macOS start ze meteen opnieuw
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/killall")
            p.arguments = ["Dock", "NotificationCenter", "iconservicesagent"]
            do { try p.run(); d.set(mark(icon), forKey: key) } catch {}   // mislukt of eerder gestopt: volgende start opnieuw
        }
    }

    /// Een oude kopie elders (Downloads, Prullenmand) met dezelfde bundle-id: macOS kan daar het icoon van meldingen vandaan halen.
    /// Alleen afmelden bij LaunchServices; het bestand zelf blijft staan.
    static func unregisterOldCopies(except bundle: URL) {
        guard let id = Bundle.main.bundleIdentifier else { return }
        let own = bundle.resolvingSymlinksInPath().path
        let old = NSWorkspace.shared.urlsForApplications(withBundleIdentifier: id).filter {
            $0.resolvingSymlinksInPath().path != own && isOldIcon(NSDictionary(contentsOf: $0.appendingPathComponent("Contents/Info.plist"))?["CFBundleIconFile"] as? String)
        }
        for u in old {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister")
            p.arguments = ["-u", u.path]
            do { try p.run(); p.waitUntilExit() } catch {}
        }
    }
    static func isOldIcon(_ name: String?) -> Bool { name?.hasPrefix("AppIcon") ?? false }

    static func selfTest() {
        precondition(isOldIcon("AppIcon") && isOldIcon("AppIcon.icns") && !isOldIcon("FuseboxBars") && !isOldIcon(nil), "oud icoon herkennen")
        precondition(needed(done: "AppIcon", icon: "FuseboxBars", setupDone: true), "nieuw icoon: verversen")
        precondition(!needed(done: "FuseboxBars·5", icon: "FuseboxBars", setupDone: true), "al gedaan")
        precondition(needed(done: "FuseboxBars·3", icon: "FuseboxBars", setupDone: true), "0.16.9 liet Finder en Spotlight staan")
        precondition(needed(done: "FuseboxBars·2", icon: "FuseboxBars", setupDone: true), "0.16.8 sloeg hem over zonder Dock-icoon")
        precondition(needed(done: "FuseboxBars", icon: "FuseboxBars", setupDone: true), "0.16.7 deed alleen de Dock")
        precondition(needed(done: nil, icon: "FuseboxBars", setupDone: true), "oudere versie zonder vlag")
        precondition(!needed(done: nil, icon: "FuseboxBars", setupDone: false), "verse installatie: niets")
        precondition(needed(done: "FuseboxBars·2", icon: "FuseboxBars", setupDone: false), "draaide eerder, setup nooit afgerond")
        print("dock-icoon verversen: ok")
    }
}
