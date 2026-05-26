import Foundation
import IOKit
import CDDCBridge

/// DDC/CI communication over the Apple Silicon I2C bus, talking to external
/// displays through `IOAVServiceWriteI2C` / `IOAVServiceReadI2C`.
///
/// The wire-level protocol (packet framing, checksum, retry loop) is ported
/// from MonitorControl's Arm64DDC.swift (MIT). What's *not* ported is the
/// EDID-based service matching — we don't try to map specific
/// CGDirectDisplayIDs to specific IOAVServices, because for a single
/// external monitor (the common Mac mini setup) it's enough to apply the
/// brightness change to every external service we find.
enum Arm64DDC {
    private static let DDC_7BIT_ADDRESS: UInt8 = 0x37
    private static let DDC_DATA_ADDRESS: UInt8 = 0x51

    /// Brightness/luminance DDC/CI VCP code.
    static let VCP_LUMINANCE: UInt8 = 0x10

    /// Discover IOAVServices for every external display attached. Each
    /// returned service can be passed to `read` / `write` below.
    ///
    /// We deliberately do NOT `IOObjectRelease` each per-entry handle
    /// during iteration. MonitorControl's original code doesn't either,
    /// and adding it caused a real bug here: writes succeeded (IOReturn=0)
    /// but the physical monitor never dimmed — apparently the IOAVService
    /// returned by `IOAVServiceCreateWithService` doesn't survive the
    /// underlying io_service_t being released. Leaking a handful of
    /// io_service_t handles per discover call is fine; we discover at
    /// most a few times per blank/restore.
    static func discoverExternalServices() -> [IOAVService] {
        var services: [IOAVService] = []

        let root = IORegistryGetRootEntry(kIOMainPortDefault)
        defer { IOObjectRelease(root) }

        var iterator = io_iterator_t()
        guard IORegistryEntryCreateIterator(
            root,
            "IOService",
            IOOptionBits(kIORegistryIterateRecursively),
            &iterator
        ) == KERN_SUCCESS else {
            return services
        }
        defer { IOObjectRelease(iterator) }

        while true {
            let entry = IOIteratorNext(iterator)
            guard entry != IO_OBJECT_NULL else { break }

            guard entryName(entry) == "DCPAVServiceProxy" else { continue }
            guard isExternal(entry: entry) else { continue }

            if let service = IOAVServiceCreateWithService(kCFAllocatorDefault, entry)?
                .takeRetainedValue() {
                services.append(service)
            }
        }
        return services
    }

    static func setBrightness(service: IOAVService, value: UInt16) -> Bool {
        write(service: service, command: VCP_LUMINANCE, value: value)
    }

    static func getBrightness(service: IOAVService) -> (current: UInt16, max: UInt16)? {
        read(service: service, command: VCP_LUMINANCE)
    }

    // MARK: - Wire protocol (ported from MonitorControl)

    static func read(service: IOAVService, command: UInt8,
                     numOfRetryAttempts: Int = 1) -> (current: UInt16, max: UInt16)? {
        var send: [UInt8] = [command]
        var reply = [UInt8](repeating: 0, count: 11)
        if performCommunication(service: service, send: &send, reply: &reply,
                                numOfRetryAttempts: numOfRetryAttempts) {
            let maxValue = UInt16(reply[6]) << 8 | UInt16(reply[7])
            let current = UInt16(reply[8]) << 8 | UInt16(reply[9])
            return (current, maxValue)
        }
        return nil
    }

    static func write(service: IOAVService, command: UInt8, value: UInt16,
                      numOfRetryAttempts: Int = 4) -> Bool {
        var send: [UInt8] = [command, UInt8(value >> 8), UInt8(value & 0xFF)]
        var reply: [UInt8] = []
        return performCommunication(service: service, send: &send, reply: &reply,
                                    numOfRetryAttempts: numOfRetryAttempts)
    }

    private static func performCommunication(service: IOAVService,
                                             send: inout [UInt8],
                                             reply: inout [UInt8],
                                             writeSleepTime: UInt32 = 10000,
                                             numOfWriteCycles: Int = 2,
                                             readSleepTime: UInt32 = 50000,
                                             numOfRetryAttempts: Int = 4,
                                             retrySleepTime: UInt32 = 20000) -> Bool {
        let dataAddress = DDC_DATA_ADDRESS
        var packet: [UInt8] = [UInt8(0x80 | (send.count + 1)), UInt8(send.count)] + send + [0]
        let chkInit: UInt8 = send.count == 1
            ? DDC_7BIT_ADDRESS << 1
            : (DDC_7BIT_ADDRESS << 1) ^ dataAddress
        packet[packet.count - 1] = checksum(chk: chkInit, data: &packet,
                                            start: 0, end: packet.count - 2)

        var success = false
        for _ in 0...numOfRetryAttempts {
            for _ in 0..<max(numOfWriteCycles, 1) {
                usleep(writeSleepTime)
                success = IOAVServiceWriteI2C(
                    service,
                    UInt32(DDC_7BIT_ADDRESS),
                    UInt32(dataAddress),
                    &packet,
                    UInt32(packet.count)
                ) == 0
            }
            if !reply.isEmpty {
                usleep(readSleepTime)
                if IOAVServiceReadI2C(
                    service,
                    UInt32(DDC_7BIT_ADDRESS),
                    0,
                    &reply,
                    UInt32(reply.count)
                ) == 0 {
                    success = checksum(chk: 0x50, data: &reply,
                                       start: 0, end: reply.count - 2)
                              == reply[reply.count - 1]
                }
            }
            if success { return true }
            usleep(retrySleepTime)
        }
        return success
    }

    private static func checksum(chk: UInt8, data: inout [UInt8],
                                 start: Int, end: Int) -> UInt8 {
        var c: UInt8 = chk
        for i in start...end { c ^= data[i] }
        return c
    }

    // MARK: - IORegistry helpers

    private static func entryName(_ entry: io_service_t) -> String {
        let buf = UnsafeMutablePointer<CChar>.allocate(capacity: MemoryLayout<io_name_t>.size)
        defer { buf.deallocate() }
        guard IORegistryEntryGetName(entry, buf) == KERN_SUCCESS else { return "" }
        return String(cString: buf)
    }

    private static func isExternal(entry: io_service_t) -> Bool {
        guard let raw = IORegistryEntryCreateCFProperty(
            entry, "Location" as CFString,
            kCFAllocatorDefault,
            IOOptionBits(kIORegistryIterateRecursively)
        ) else { return false }
        let location = raw.takeRetainedValue() as? String
        return location == "External"
    }
}
