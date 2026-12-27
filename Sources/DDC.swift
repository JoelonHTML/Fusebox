import Foundation
import IOKit
import CoreGraphics

// MARK: - DDC/CI: helderheid van externe monitors via de I²C-lijn van de kabel (Apple silicon, geen root, geen losse binary).
// Werkwijze zoals m1ddc (MIT, waydabber): IOAVService van de DCP-poort, schrijven naar adres 0x37 (register 0x51).
// Niet elke monitor/adapter geeft DDC door (DisplayLink nooit, sommige USB-C-hubs niet): dan geeft `read` nil.

enum DDC {
    private typealias Create = @convention(c) (CFAllocator?, io_service_t) -> Unmanaged<CFTypeRef>?
    private typealias Read = @convention(c) (CFTypeRef, UInt32, UInt32, UnsafeMutableRawPointer, UInt32) -> IOReturn
    private typealias Write = @convention(c) (CFTypeRef, UInt32, UInt32, UnsafeRawPointer, UInt32) -> IOReturn
    private static let kit = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY)
    private static let create = dlsym(kit, "IOAVServiceCreateWithService").map { unsafeBitCast($0, to: Create.self) }
    private static let readI2C = dlsym(kit, "IOAVServiceReadI2C").map { unsafeBitCast($0, to: Read.self) }
    private static let writeI2C = dlsym(kit, "IOAVServiceWriteI2C").map { unsafeBitCast($0, to: Write.self) }

    /// Eén externe aansluiting met wat de DCP over het scherm erachter weet.
    struct Port { let service: CFTypeRef; let vendor: Int?, product: Int?, serial: Int? }

    /// Alle externe DCP-poorten, in registervolgorde. Het scherm (AppleCLCD2/IOMobileFramebufferShim) staat vóór zijn AV-proxy.
    static func ports() -> [Port] {
        guard let create else { return [] }
        var it: io_iterator_t = 0
        guard IORegistryCreateIterator(kIOMainPortDefault, kIOServicePlane, IOOptionBits(kIORegistryIterateRecursively), &it) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(it) }
        var out: [Port] = [], attrs: [String: Any]?
        while case let e = IOIteratorNext(it), e != 0 {
            defer { IOObjectRelease(e) }
            var name = [CChar](repeating: 0, count: 128)
            IORegistryEntryGetName(e, &name)
            let n = String(cString: name)
            if n == "AppleCLCD2" || n == "IOMobileFramebufferShim" {
                let d = IORegistryEntryCreateCFProperty(e, "DisplayAttributes" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? [String: Any]
                attrs = d?["ProductAttributes"] as? [String: Any]
            } else if n == "DCPAVServiceProxy" {
                let loc = IORegistryEntryCreateCFProperty(e, "Location" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? String
                guard loc == "External", let s = create(kCFAllocatorDefault, e)?.takeRetainedValue() else { continue }
                out.append(Port(service: s, vendor: attrs?["LegacyManufacturerID"] as? Int, product: attrs?["ProductID"] as? Int, serial: attrs?["SerialNumber"] as? Int))
                attrs = nil
            }
        }
        return out
    }

    struct Model: Equatable { let vendor: Int?, product: Int?, serial: Int? }

    /// De poort van scherm `id` (zie `match`).
    static func port(for id: CGDirectDisplayID, in ports: [Port], externals: [CGDirectDisplayID]) -> Port? {
        func model(_ d: CGDirectDisplayID) -> Model {
            Model(vendor: Int(CGDisplayVendorNumber(d)), product: Int(CGDisplayModelNumber(d)), serial: Int(CGDisplaySerialNumber(d)))
        }
        return match(model(id), externals: externals.map(model),
                     ports: ports.map { Model(vendor: $0.vendor, product: $0.product, serial: $0.serial) }).map { ports[$0] }
    }

    /// Op fabrikant + model. Zijn er meer dezelfde schermen of poorten, dan alleen op een uniek serienummer: liever dimmen dan
    /// het verkeerde scherm regelen. Eén extern scherm en één poort over: die.
    static func match(_ m: Model, externals: [Model], ports: [Model]) -> Int? {
        func same(_ o: Model) -> Bool { o.vendor == m.vendor && o.product == m.product }
        let hits = ports.indices.filter { same(ports[$0]) }, twins = externals.filter(same)
        if hits.count == 1, twins.count == 1 { return hits[0] }
        let exact = hits.filter { ports[$0].serial == m.serial }
        if m.serial != 0, exact.count == 1, twins.filter({ $0.serial == m.serial }).count == 1 { return exact[0] }
        return externals.count == 1 && ports.count == 1 ? 0 : nil
    }

    /// Monitors tellen niet altijd tot 100: percentage ↔ ruwe waarde met het maximum van de monitor zelf.
    static func percent(_ raw: Int, max: Int) -> Int { (raw * 100 + max / 2) / Swift.max(max, 1) }
    static func raw(_ percent: Int, max: Int) -> Int { Swift.max(1, (percent * max + 50) / 100) }

    /// Pakket voor de monitor: lengte-byte, opdracht, data, controlegetal (XOR met het adres 0x6E en het register 0x51).
    static func packet(_ body: [UInt8]) -> [UInt8] {
        let p = [UInt8(0x80 | body.count)] + body
        return p + [p.reduce(UInt8(0x6E ^ 0x51), ^)]
    }

    /// Antwoord op "VCP lezen": (huidig, maximum), of nil als het niet klopt.
    static func parse(_ b: [UInt8], vcp: UInt8) -> (current: Int, max: Int)? {
        // [bron, 0x88, 0x02, resultaat, vcp, type, max hoog, max laag, huidig hoog, huidig laag, controle]
        guard b.count >= 10, b[2] == 0x02, b[3] == 0x00, b[4] == vcp else { return nil }
        let mx = Int(b[6]) << 8 | Int(b[7]), cur = Int(b[8]) << 8 | Int(b[9])
        return mx > 0 && cur <= mx ? (cur, mx) : nil
    }

    /// VCP 0x10 = helderheid. Tot 4 pogingen; elke poging ~60 ms. Altijd buiten de hoofdthread aanroepen.
    static func read(_ port: Port, vcp: UInt8 = 0x10) -> (current: Int, max: Int)? {
        guard let readI2C, let writeI2C else { return nil }
        let ask = packet([0x01, vcp])
        for _ in 0..<4 {
            usleep(10_000)
            guard ask.withUnsafeBytes({ writeI2C(port.service, 0x37, 0x51, $0.baseAddress!, UInt32(ask.count)) }) == kIOReturnSuccess else { continue }
            usleep(50_000)
            var reply = [UInt8](repeating: 0, count: 12)
            guard reply.withUnsafeMutableBytes({ readI2C(port.service, 0x37, 0x51, $0.baseAddress!, UInt32($0.count)) }) == kIOReturnSuccess else { continue }
            if let r = parse(reply, vcp: vcp) { return r }
        }
        return nil
    }

    @discardableResult static func write(_ port: Port, value: Int, vcp: UInt8 = 0x10) -> Bool {
        guard let writeI2C else { return false }
        let v = UInt16(clamping: max(value, 0)), set = packet([0x03, vcp, UInt8(v >> 8), UInt8(v & 0xff)])
        for _ in 0..<2 {   // de monitor bevestigt een schrijfopdracht niet; twee keer sturen vangt een gemiste op
            if set.withUnsafeBytes({ writeI2C(port.service, 0x37, 0x51, $0.baseAddress!, UInt32(set.count)) }) == kIOReturnSuccess { return true }
            usleep(20_000)
        }
        return false
    }

    static func selfTest() {
        precondition(packet([0x01, 0x10]) == [0x82, 0x01, 0x10, 0x6E ^ 0x51 ^ 0x82 ^ 0x01 ^ 0x10], "ddc lezen")
        precondition(packet([0x03, 0x10, 0x00, 0x32]) == [0x84, 0x03, 0x10, 0x00, 0x32, 0x6E ^ 0x51 ^ 0x84 ^ 0x03 ^ 0x10 ^ 0x32], "ddc schrijven")
        precondition(parse([0x6E, 0x88, 0x02, 0x00, 0x10, 0x00, 0x00, 0x64, 0x00, 0x46, 0x00], vcp: 0x10)! == (70, 100), "ddc antwoord")
        precondition(parse([0x6E, 0x88, 0x02, 0x01, 0x10, 0, 0, 0x64, 0, 0x46, 0], vcp: 0x10) == nil, "ddc niet ondersteund")
        precondition((1...100).allSatisfy { raw($0, max: 100) == $0 && percent(raw($0, max: 255), max: 255) == $0 } && raw(100, max: 255) == 255, "ddc maximum")
        let a = Model(vendor: 1, product: 2, serial: 7), b = Model(vendor: 1, product: 2, serial: 8), zero = Model(vendor: 1, product: 2, serial: 0)
        let other = Model(vendor: 3, product: 4, serial: 0)
        precondition(match(a, externals: [a, other], ports: [other, a]) == 1 && match(other, externals: [a, other], ports: [other, a]) == 0, "ddc poort op model")
        precondition(match(b, externals: [a, b], ports: [a, b]) == 1 && match(b, externals: [a, b], ports: [a]) == nil, "ddc tweeling met serienummer")
        precondition(match(zero, externals: [zero, zero], ports: [zero, zero]) == nil && match(a, externals: [a, a], ports: [a, a]) == nil
                     && match(zero, externals: [zero, zero], ports: [zero]) == nil, "ddc tweeling niet te onderscheiden")
        precondition(match(a, externals: [a], ports: [other]) == 0, "ddc één scherm, één poort")
    }
}
