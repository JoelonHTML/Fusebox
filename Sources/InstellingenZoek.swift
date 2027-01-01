import SwiftUI

// MARK: - Instellingen: groepen in de zijbalk en zoeken

extension SettingsTab {
    enum Group: CaseIterable {
        case top, see, extra, app
        var title: String? {
            switch self { case .top: nil; case .see: L("What you see"); case .extra: L("Extra features"); case .app: "Fusebox" }
        }
        var tabs: [SettingsTab] {
            let all: [SettingsTab] = switch self {
            case .top: [.general, .look, .alerts]
            case .see: [.menubar, .live, .processes, .checkup, .network, .docked]
            case .extra: [.brightness, .trackpad, .battery, .fans]
            case .app: [.data, .about]
            }
            return all.filter(SettingsTab.shown.contains)
        }
    }
}

/// Waar de trackpadpagina open staat. Gedeeld, zodat zoeken en het plaatje er naartoe kunnen springen.
@MainActor final class PadSpot: ObservableObject {
    enum Part: String, CaseIterable {
        case keys, edges, shapes, screen
        var title: String {
            switch self { case .keys: L("Keys"); case .edges: L("Edges"); case .shapes: L("Shapes"); case .screen: L("On screen") }
        }
    }
    static let shared = PadSpot()
    @Published var part = Part.keys
    @Published var edge = PadZone.left
    @Published var all = false    // het tabblad "Alle randen"
    @Published var fine = false   // "Fijner afstellen" open
    /// `.middle` = alle randen samen.
    func show(_ z: PadZone) { all = z == .middle; if !all { edge = z } }
}

/// Eén vindbare instelling. De titel is dezelfde tekst als op de pagina zelf, dus ook in elke taal hetzelfde.
/// `also` zijn synoniemen in alle talen door elkaar (en, nl, de, fr, es): je vindt iets ook in een andere taal dan die van Fusebox.
struct SettingsItem: Identifiable {
    let tab: SettingsTab, title: String, also: String
    var part: PadSpot.Part? = nil, edge: PadZone? = nil, fine = false
    private let own: [String], extra: [String], page: [String]
    var id: String { "\(tab.rawValue).\(part?.rawValue ?? "").\(title)" }

    init(_ tab: SettingsTab, _ title: String, _ also: String = "", part: PadSpot.Part? = nil, edge: PadZone? = nil, fine: Bool = false) {
        self.tab = tab; self.title = title; self.also = also; self.part = part; self.edge = edge; self.fine = fine
        own = Self.words(title); extra = Self.words(also); page = Self.words(tab.title)
    }

    // MARK: Zoeken

    /// Kleine letters, zonder accenten, los per woord: "Größe" en "grosse" zijn hetzelfde.
    static func words(_ s: String) -> [String] {
        s.replacingOccurrences(of: "ß", with: "ss").folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }
    /// Woorden die niets zeggen over wat je zoekt: "hoe zet ik de taal om".
    private static let filler: Set<String> = Set(words("""
        hoe wat waar kan ik je mijn de het een van op in uit aan met voor om zet zetten maak maken stel instellen instelling instellingen wil verander veranderen wijzig wijzigen
        how what where can i my the a an of on in to set make change setting settings want do
        wie was wo kann ich mein meine der die das ein eine und zu einstellung einstellungen andern
        comment ou je mon ma mes le la les un une des du de et reglage reglages changer
        como donde mi mis el los las una uno del y en ajuste ajustes cambiar
        """))

    /// Beste punten voor één zoekwoord in een rij woorden; 0 = niets.
    private static func points(_ q: String, _ list: [String], typos: Bool) -> Int {
        var best = 0
        for w in list {
            if w == q { return 4 }
            if w.hasPrefix(q) { best = max(best, 3) }
            else if q.count >= 3, w.contains(q) { best = max(best, 2) }
            else if typos, close(q, w) { best = max(best, 2) }
            else if typos, w.count >= 5, q.contains(w) { best = max(best, 1) }   // samenstelling: "schermhelderheid" vindt "helderheid"
        }
        return best
    }

    /// Eén tikfout verschil (vanaf 4 letters), twee vanaf 8. Verwisselde letters tellen als één; een half getypt woord mag ook.
    static func close(_ q: String, _ w: String) -> Bool {
        let a = Array(q), most = a.count >= 8 ? 2 : 1
        guard a.count >= 4, w.count >= a.count - most else { return false }
        return Set([w.count, a.count - 1, a.count, a.count + 1].filter { $0 > 2 && $0 <= w.count && $0 <= a.count + most }).contains { distance(a, Array(w.prefix($0))) <= most }
    }
    private static func distance(_ a: [Character], _ b: [Character]) -> Int {
        var d = (0...a.count).map { i in (0...b.count).map { i == 0 ? $0 : $0 == 0 ? i : 0 } }
        for i in 1...a.count { for j in 1...b.count {
            d[i][j] = min(d[i - 1][j] + 1, d[i][j - 1] + 1, d[i - 1][j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1))
            if i > 1, j > 1, a[i - 1] == b[j - 2], a[i - 2] == b[j - 1] { d[i][j] = min(d[i][j], d[i - 2][j - 2] + 1) }
        } }
        return d[a.count][b.count]
    }

    /// Elk zoekwoord moet ergens in zitten: titel telt het zwaarst, dan synoniemen, dan de naam van de pagina.
    private func score(_ query: [String], typos: Bool) -> Int {
        var sum = 0
        for q in query {
            let p = max(Self.points(q, own, typos: typos) * 100, Self.points(q, extra, typos: typos) * 40, Self.points(q, page, typos: typos) * 5)
            if p == 0 { return 0 }
            sum += p
        }
        return sum
    }

    /// Eerst letterlijk; pas als dat niets geeft met tikfouten en samenstellingen erbij, anders komt er ruis tussen.
    static func find(_ query: String, in items: [SettingsItem] = all) -> [SettingsItem] {
        let typed = words(query), useful = typed.filter { !filler.contains($0) }, ask = useful.isEmpty ? typed : useful
        guard !ask.isEmpty else { return [] }
        for typos in [false, true] {
            let hits = items.enumerated().map { ($0.offset, $0.element, $0.element.score(ask, typos: typos)) }.filter { $0.2 > 0 }
            if !hits.isEmpty { return hits.sorted { ($1.2, $0.0) < ($0.2, $1.0) }.map(\.1) }
        }
        return []
    }

    @MainActor func open() {
        if let part { PadSpot.shared.part = part }
        // Zonder eigen rand (knoppen, breedte): de rand die al gekozen is, niet het tabblad van allemaal
        if part == .edges { PadSpot.shared.show(edge ?? PadSpot.shared.edge) }
        if fine { PadSpot.shared.fine = true }
    }

    // MARK: Alles wat te vinden is

    static let all: [SettingsItem] = {
        func pad(_ part: PadSpot.Part, _ title: String, _ also: String = "", edge: PadZone? = nil, fine: Bool = false) -> SettingsItem {
            SettingsItem(.trackpad, title, also, part: part, edge: edge, fine: fine)
        }
        let shot = "screenshot screen shot capture print printscreen schermafbeelding schermafdruk schermopname knipsel foto scherm bildschirmfoto capture ecran captura pantalla"
        let sound = "volume sound audio loudness louder quieter speaker geluid luid harder zachter speaker luidspreker ton lautstarke lautsprecher son haut parleur sonido altavoz"
        let light = "brightness light dim bright backlight helderheid licht dimmen feller zon helligkeit luminosite lumiere brillo luz"
        let l: [SettingsItem] = [
            // Pagina's
            .init(.general, SettingsTab.general.title, "general basic main profile algemeen basis profiel allgemein profil general profil general perfil preferences voorkeuren"),
            .init(.look, SettingsTab.look.title, "appearance design look theme style layout uiterlijk vormgeving weergave thema stijl aussehen design apparence theme aspecto apariencia tema"),
            .init(.alerts, SettingsTab.alerts.title, "notifications alerts warnings messages push meldingen notificaties waarschuwingen berichten alarm mitteilungen warnungen notifications alertes avertissements notificaciones avisos alertas"),
            .init(.menubar, SettingsTab.menubar.title, "menu bar menubar tray top icon status menubalk bovenaan bovenbalk icoon menuleiste barre des menus barra de menus"),
            .init(.live, SettingsTab.live.title, "live page overview home dashboard startscherm overzicht meters graphs grafieken ubersicht apercu resumen"),
            .init(.processes, SettingsTab.processes.title, "processes apps programs tasks activity task manager processen programma's taken taakbeheer activiteitenweergave prozesse programme processus applications procesos aplicaciones"),
            .init(.checkup, SettingsTab.checkup.title, "checkup advice health report analysis tips advies gezondheid rapport analyse diagnose pdf ratschlage gesundheit conseils sante consejos salud informe"),
            .init(.network, SettingsTab.network.title, "network internet wifi wi-fi lan router ethernet netwerk netzwerk wlan reseau red"),
            .init(.docked, SettingsTab.docked.title, "docked ports usb usb-c hdmi thunderbolt dock hub monitor display cable poorten kabel beeldscherm anschlusse ports cables puertos cable"),
            .init(.brightness, SettingsTab.brightness.title, light),
            .init(.trackpad, SettingsTab.trackpad.title, "trackpad touchpad mouse pad gestures swipe finger control zincwolf muispad gebaren vegen vinger bedienen gesten geste mausfeld pave tactile gestes panel tactil gestos"),
            .init(.battery, SettingsTab.battery.title, "battery charge power energy accu batterij laden opladen stroom batterie akku aufladen charge bateria carga"),
            .init(.fans, SettingsTab.fans.title, "fans cooling noise rpm ventilator ventilatoren koeling lawaai toeren lufter kuhlung ventilateurs refroidissement ventiladores"),
            .init(.data, SettingsTab.data.title, "privacy data logs files security gegevens bestanden veiligheid beveiliging datenschutz daten confidentialite donnees privacidad datos"),
            .init(.about, SettingsTab.about.title, "about info version credits maker developer over informatie versie makers ontwikkelaar uber version a propos acerca de version"),
            // Algemeen
            .init(.general, L("Language"), "language translate english dutch german french spanish taal vertaling engels nederlands duits frans spaans sprache deutsch englisch langue francais anglais idioma espanol ingles"),
            .init(.general, L("Always on top"), "always on top float pin front floating window altijd bovenop voorgrond vastzetten zwevend venster immer vordergrund fenster toujours premier plan siempre encima ventana"),
            .init(.general, L("Keep measuring when the window is closed"), "background keep running quit close window achtergrond blijven draaien doorgaan sluiten afsluiten venster hintergrund beenden fermer arriere plan segundo plano cerrar"),
            .init(.general, L("Shortcut to show or hide Fusebox"), "shortcut hotkey key combination keyboard sneltoets toets toetsencombinatie toetsenbord openen verbergen tastenkurzel tastatur raccourci clavier atajo teclado"),
            .init(.general, L("Icon in the Dock"), "dock icon hide app icoon pictogram verbergen symbol icone icono"),
            .init(.general, L("Open at login"), "login startup start boot autostart launch automatically inloggen opstarten starten automatisch aanzetten anmelden autostart demarrage connexion ouverture inicio arranque sesion"),
            .init(.general, L("Low impact"), "low impact light eco power saving energy performance battery cpu animations zuinig energie besparen licht prestaties animaties traag sparsam sparen economie leger ahorro ligero rendimiento"),
            .init(.general, L("Share with friends"), "share import export backup file settings friends copy transfer delen importeren exporteren reservekopie vrienden overzetten bestand teilen importieren sichern partager importer sauvegarde compartir importar copia"),
            .init(.general, L("Run setup again"), "setup wizard first run welcome start over instellen stappenplan installatie wizard welkom opnieuw einrichten assistent configuration assistant configuracion asistente"),
            .init(.general, L("Reset everything…"), "reset default restore factory clear terugzetten herstellen standaard fabrieksinstellingen wissen zurucksetzen standard reinitialiser defaut restablecer predeterminado"),
            // Weergave
            .init(.look, L("Mode"), "dark mode light mode night day donker licht donkere modus nacht dag dunkel hell nachtmodus sombre clair nuit oscuro claro noche"),
            .init(.look, L("Style"), "theme skin instrument terminal minimal color blocks liquid glass glas thema stijl kleurblokken farbe glas verre tema vidrio"),
            .init(.look, L("Text size"), "text size bigger smaller large font zoom scale tekstgrootte letters groter kleiner leesbaar textgrosse grosser schrift taille texte plus grand tamano texto grande"),
            .init(.look, L("Font"), "font typeface letter typography montserrat ubuntu lettertype letters schriftart schrift police caractere fuente tipografia letra"),
            .init(.look, L("Accent color"), "color colour tint accent highlight kleur accentkleur tint farbe akzentfarbe couleur accentuation color acento"),
            .init(.look, L("Number changes"), "number animation fade roll digits cijfers getallen animatie overgang zahlen animation chiffres nombres numeros animacion"),
            // Meldingen
            .init(.alerts, L("Show notifications"), "notifications alerts on off sound disturb meldingen aan uit waarschuwing storen mitteilungen anzeigen afficher notificaciones mostrar"),
            .init(.alerts, L("Processor busy"), "cpu processor usage load high druk belasting prozessor auslastung processeur charge procesador uso"),
            .init(.alerts, L("Mac too hot"), "temperature heat hot warm overheating degrees temperatuur hitte heet warmte oververhit graden temperatur heiss chaud chaleur caliente calor"),
            .init(.alerts, L("Memory full"), "memory ram swap geheugen vol werkgeheugen speicher voll arbeitsspeicher memoire pleine memoria llena"),
            .init(.alerts, L("Storage almost full"), "storage disk space ssd full opslag schijf ruimte vol speicherplatz festplatte stockage disque plein almacenamiento disco lleno"),
            .init(.alerts, L("Internet slow or down"), "internet connection offline latency ping slow outage verbinding storing traag weg langsam verbindung ausfall connexion lent panne conexion lento caida"),
            .init(.alerts, L("Battery low"), "battery empty percentage accu batterij leeg bijna laag akku leer schwach batterie faible bateria baja"),
            .init(.alerts, L("One app hogging"), "app process heavy hogging frozen programma zwaar vreet vastgelopen slurpt anwendung application gourmande aplicacion consumo"),
            .init(.alerts, L("Sustained peak"), "peak spike average long piek uitschieter langdurig aanhoudend spitze pic pico"),
            .init(.alerts, L("Send test notification"), "test try example proberen voorbeeld proef testen essai prueba"),
            // Menubalk
            .init(.menubar, L("In the menu bar"), "show hide icon values label tonen verbergen icoon waarden anzeigen symbol afficher mostrar"),
            .init(.menubar, L("Each measurement in its own spot (max. 3)"), "separate items split own apart los eigen plek getrennt separe separado"),
            .init(.menubar, L("Measurements in the menu bar (max. 4)"), "cpu gpu ram temperature speed battery values metingen waarden temperatuur snelheid werte messwerte mesures medidas"),
            .init(.menubar, L("When you click it"), "click panel menu popup klik klikken paneel menu klick clic panneau panel"),
            // Live
            .init(.live, L("Measurements (drag to change the order)"), "order hide show rows sort cpu gpu ram ssd net fan metingen volgorde verbergen rijen slepen reihenfolge messwerte ordre mesures orden medidas"),
            .init(.live, L("Graphs show the last"), "graph chart history minutes period grafiek geschiedenis minuten periode diagramm verlauf graphique historique grafico historial"),
            .init(.live, L("Smooth large graphs"), "smooth curve line fps vloeiend lijn grafiek glatt kurve lisse courbe suave curva"),
            .init(.live, L("Per-core CPU"), "cpu cores processor threads kernen per kern kerne coeurs nucleos"),
            .init(.live, L("Response time next to NET"), "ping latency ms response vertraging reactietijd latentie latenz antwortzeit latence latencia"),
            .init(.live, L("Internet speed next to NET"), "speed download upload bandwidth internet snelheid bandbreedte geschwindigkeit debit vitesse velocidad"),
            .init(.live, L("Battery time"), "battery remaining hours time left accu batterij resterend uren tijd over akku restzeit autonomie restante tiempo bateria"),
            .init(.live, L("Learn battery time from my use"), "learn estimate prediction battery leren schatting voorspelling accu lernen schatzung apprendre estimation aprender estimacion"),
            .init(.live, L("Units"), "units mb mbit megabyte bits bytes celsius eenheid eenheden einheiten unites unidades"),
            .init(.live, L("Thresholds: orange from here, red 10 higher"), "threshold limit warning color orange red drempel grens limiet kleur oranje rood waarschuwing schwelle grenze warnung seuil limite umbral"),
            // Processen, Checkup, Netwerk, Docked
            .init(.processes, L("When you open Processes"), "filter start show all apps background standaard tonen achtergrond anzeigen hintergrund filtre inicio"),
            .init(.processes, L("Sort by"), "sort order cpu memory energy name sorteren volgorde naam geheugen sortieren reihenfolge trier ordenar"),
            .init(.processes, L("Columns"), "columns table fields kolommen tabel velden spalten tabelle colonnes tableau columnas tabla"),
            .init(.processes, L("Small items"), "hide small idle quiet verbergen klein inactief ruhig ausblenden masquer petits ocultar pequenos"),
            .init(.checkup, L("When you open Checkup"), "period today yesterday week periode vandaag gisteren zeitraum heute gestern aujourd'hui hier hoy ayer"),
            .init(.checkup, L("Sections"), "sections order hide parts health score crashes disk onderdelen secties verbergen volgorde schijf abschnitte sections secciones"),
            .init(.checkup, L("Suggest a restart after"), "restart reboot reminder uptime days herstart herstarten opnieuw opstarten herinnering neustart erinnerung redemarrage rappel reinicio recordatorio"),
            .init(.network, L("Scan when you open Network"), "scan devices lan search automatic scannen apparaten zoeken gerate suchen appareils analyser dispositivos escanear"),
            .init(.network, L("Notify me about new devices"), "new device intruder unknown wifi security nieuw apparaat onbekend indringer beveiliging neues gerat unbekannt nouvel appareil inconnu nuevo dispositivo desconocido"),
            .init(.network, L("Columns"), "mac address vendor type ip kolommen adres merk fabrikant spalten hersteller colonnes fabricant columnas fabricante"),
            .init(.network, L("Speed test"), "speedtest mbit mb/s download upload unit bandwidth snelheidstest snelheid eenheid geschwindigkeit vitesse debit velocidad"),
            .init(.network, L("Internet check"), "ping connection online internet controle verbinding prufung verbindung verification connexion comprobacion conexion"),
            .init(.docked, L("Show hubs & internals"), "hub usb internal hidden intern verborgen apparaten versteckt interne caches interno"),
            .init(.docked, L("List empty ports"), "empty unused free port lege vrije poort ongebruikt leere anschlusse ports vides puertos vacios"),
            .init(.docked, L("Show displays"), "monitor screen display external scherm beeldscherm monitor extern bildschirm ecran moniteur pantalla monitor"),
            .init(.docked, L("Always the highest refresh rate"), "refresh rate hz hertz 120 144 60 fps monitor smooth verversing verversingssnelheid beeldverversing vloeiend bildwiederholrate frequence rafraichissement frecuencia actualizacion"),
            .init(.docked, L("Show wireless"), "bluetooth wifi wireless headphones draadloos oortjes koptelefoon kabellos drahtlos kopfhorer sans fil casque inalambrico auriculares"),
            .init(.docked, L("Link speed"), "gbit gb/s usb speed cable snelheid kabel geschwindigkeit vitesse velocidad"),
            // Helderheid
            .init(.brightness, L("Brightness in the menu bar"), light + " sun slider monitor ddc schuifregelaar schieberegler curseur control"),
            .init(.brightness, L("Look"), "style system fusebox stijl uiterlijk systeem stil style estilo"),
            .init(.brightness, L("Lowest level"), "minimum lowest darkest percent minimaal laagste donkerste procent minimum dunkelste minimum minimo"),
            .init(.brightness, L("Screens"), "monitor external display ddc overlay dim scherm beeldscherm extern dimmen bildschirm ecran externe pantalla externa"),
            // Batterij en ventilatoren
            .init(.battery, L("Limit charging"), "charge limit 80 percent stop charging maximum aldente health laadlimiet oplaadlimiet batterijlimiet limiet begrenzen procent stoppen accu sparen ladelimit begrenzen limite charge limite carga"),
            .init(.battery, L("Pause charging when the battery is hot"), "hot heat temperature warm heet hitte temperatuur pauze heiss warme pause chaud caliente calor pausa"),
            .init(.battery, L("Fusebox helper"), "helper admin password uninstall install hulpprogramma wachtwoord beheerder verwijderen hilfsprogramm passwort mot de passe contrasena administrador"),
            .init(.fans, L("Control"), "speed curve automatic full rpm snelheid curve automatisch vol geschwindigkeit kurve vitesse courbe velocidad curva"),
            .init(.fans, L("Fusebox helper"), "helper admin password uninstall install hulpprogramma wachtwoord beheerder verwijderen hilfsprogramm passwort mot de passe contrasena administrador"),
            // Privacy en over
            .init(.data, L("Keep logs"), "history retention days storage log bewaren geschiedenis dagen logboek aufbewahren verlauf protokoll conserver historique conservar historial registros"),
            .init(.data, L("Open log folder"), "folder files csv finder map bestanden openen ordner dateien dossier fichiers carpeta archivos"),
            .init(.data, L("Delete all logs…"), "delete clear erase history remove wissen verwijderen geschiedenis leegmaken loschen verlauf supprimer effacer borrar eliminar"),
            .init(.data, L("Measure internet latency (ping)"), "ping latency server 1.1.1.1 internet host latentie vertraging server latenz latence serveur latencia servidor"),
            .init(.about, L("Update automatically"), "update automatic upgrade install bijwerken automatisch updaten nieuwe versie aktualisieren mise a jour automatique actualizar automatico"),
            .init(.about, L("Check for updates"), "update new version latest download zoeken updates nieuwste versie bijwerken suchen aktualisierung neueste rechercher mise a jour buscar actualizacion"),
            .init(.about, L("What's new"), "changelog release notes news history nieuw wijzigingen versies vernieuwd neu anderungen nouveautes novedades cambios"),
            .init(.about, L("Beta test"), "performance report share usage prestaties rapport verbruik delen leistung bericht rapport rendimiento informe"),
            // Trackpad
            pad(.keys, L("Hold one of these"), "key hold modifier fn control option command shift combination toets vasthouden ingedrukt toetsen combinatie taste halten touche maintenir tecla mantener"),
            pad(.edges, L("Left edge"), "left side links linkerkant zijkant rand linker rand gauche bord izquierda borde " + light + " " + sound, edge: .left),
            pad(.edges, L("Right edge"), "right side rechts rechterkant zijkant rand rechter rand droite bord derecha borde " + sound + " " + light, edge: .right),
            pad(.edges, L("Top edge"), "top upper boven bovenkant bovenrand rand oben haut bord arriba borde scrub video music muziek schuiven", edge: .top),
            pad(.edges, L("Bottom edge"), "bottom lower onder onderkant onderrand rand unten bas bord abajo borde", edge: .bottom),
            pad(.edges, L("When it works"), "without key no key always tap slide zonder toets altijd los wanneer tikken schuiven ohne taste immer sans touche toujours sin tecla siempre"),
            pad(.edges, L("Edge width"), "width size mm millimetre border breedte maat grootte grens breite grosse largeur taille ancho tamano", fine: true),
            pad(.edges, L("Speed"), "speed fast slow sensitivity snelheid sneller langzamer gevoeligheid geschwindigkeit schnell langsam vitesse rapide lent velocidad rapido lento", fine: true),
            pad(.edges, L("Reverse direction"), "reverse invert flip direction omdraaien omkeren richting andersom umkehren richtung inverser sens invertir direccion", fine: true),
            pad(.edges, L("Buttons"), "button tap click action edge music play pause next previous spotify skip split two three knop knoppen tik tikken muziek afspelen pauze volgende vorige nummer rand twee drie boven onder taste tasten tippen musik wiedergabe nachster bouton boutons toucher musique lecture suivant boton botones tocar musica reproducir siguiente"),
            pad(.edges, L("Width of all edges"), "width all same breedte alle gelijk breite alle largeur toutes ancho todos", edge: .middle),
            pad(.edges, L("Top corners belong to"), "corner corners top bottom hoek hoeken boven onder ecke ecken coin coins esquina esquinas", edge: .middle),
            pad(.edges, L("Video or music: one full slide is"), "scrub seek video youtube music timeline minutes spoelen doorspoelen schuiven muziek minuten tijdlijn vorspulen avancer rembobiner adelantar", edge: .middle),
            pad(.edges, L("Steps"), "step percent precision stap stappen stapgrootte procent nauwkeurig schritte pas precision paso precision", edge: .middle),
            pad(.edges, L("Press down while sliding for bigger steps"), "press force click faster bigger indrukken harder drukken sneller groter klik drucken schneller appuyer rapide presionar rapido", edge: .middle),
            pad(.edges, L("Small taps under your finger"), "haptic vibration feedback vibrate tap trillen trilling tikjes voelen haptisch vibration haptique vibrations haptico vibracion", edge: .middle),
            pad(.shapes, L("Draw in the middle"), "draw shape gesture circle tick drawing scribble teken tekenen tekening vorm vormen krabbel cirkel vinkje gebaar zeichnen form kreis dessiner forme cercle dibujar forma circulo"),
            pad(.shapes, L("Screenshot"), shot),
            pad(.shapes, L("Open an app…"), "launch start app open program starten openen programma app offnen ouvrir application abrir aplicacion"),
            pad(.screen, L("Show on screen what you do"), "hud osd overlay display popup popover on screen melding scherm beeld tonen einblendung bildschirm afficher ecran mostrar pantalla"),
            pad(.screen, L("Fusebox display"), "position place size corner pointer glass shape plek plaats positie formaat grootte hoek muis glas position grosse taille verre posicion tamano"),
            pad(.screen, L("Percentage"), "percent number value procent getal cijfer waarde prozent zahl pourcentage porcentaje numero"),
        ]
        return l.filter { SettingsTab.shown.contains($0.tab) }
    }()

    static func selfTest() {
        precondition(Set(all.map(\.id)).count == all.count, "elke instelling één keer in het zoeken")
        let grouped = SettingsTab.Group.allCases.flatMap(\.tabs)
        precondition(grouped.count == SettingsTab.shown.count && Set(grouped) == Set(SettingsTab.shown), "elke pagina in precies één groep")
        precondition(SettingsTab.shown.allSatisfy { t in all.contains { $0.tab == t && $0.title == t.title } }, "elke pagina zelf te vinden")
        precondition(SettingsTab(rawValue: "profile") == .general, "oude keuze van tabblad blijft werken")
        precondition(find("").isEmpty && find(" … ").isEmpty && find("xqzwvk").isEmpty, "niets of onzin")
        precondition(close("volme", "volume") && close("spraceh", "sprache") && !close("ram", "rand") && !close("dock", "disk drive"), "tikfout")
        // Wat iemand intikt → wat bovenaan hoort te staan (zonder vertalingen, dus de Engelse titels)
        for (q, want) in [("donker", "Mode"), ("DARK", "Mode"), ("taal", "Language"), ("sprache", "Language"), ("hoe zet ik de taal om", "Language"), ("idioma", "Language"),
                          ("sneltoets", "Shortcut to show or hide Fusebox"), ("opstarten", "Open at login"), ("terugzetten", "Reset everything…"), ("lettertype", "Font"),
                          ("schermafbeelding", "Screenshot"), ("schermafbeeling", "Screenshot"), ("trillen", "Small taps under your finger"), ("hoeken", "Top corners belong to"),
                          ("schermhelderheid", "Brightness"), ("batterijlimiet", "Limit charging"), ("hertz", "Always the highest refresh rate"), ("grösse", "Text size"), ("changelog", "What's new"), ("spotify", "Buttons"), ("knoppen", "Buttons")] {
            let got = find(q).prefix(3).map(\.title)
            precondition(got.contains(want) && (q != "schermafbeeling" && q != "donker" || got.first == want), "zoeken: \(q) → \(got)")
        }
        precondition(find("trackpad").count > 15 && find("trackpad").first?.title == SettingsTab.trackpad.title, "paginanaam geeft de hele pagina")
    }
}
