import IOKit
import Foundation

struct USBStartPolicy {
    private var seenConnection = false
    private var pending = false

    mutating func update(connected: Bool, enabled: Bool, idle: Bool) -> Bool {
        if !connected || !enabled { pending = false }
        if connected && enabled && !seenConnection { pending = true }
        seenConnection = connected
        guard pending, idle else { return false }
        pending = false
        return true
    }

    mutating func reconsider() { seenConnection = false }
}

enum USBPortal {
    static var connected: Bool {
        guard let matching = IOServiceMatching("IOUSBHostDevice") else { return false }
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS else { return false }
        defer { IOObjectRelease(iterator) }
        while case let device = IOIteratorNext(iterator), device != 0 {
            let vendor = IORegistryEntryCreateCFProperty(device, "idVendor" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? NSNumber
            let product = IORegistryEntryCreateCFProperty(device, "USB Product Name" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? String
            IOObjectRelease(device)
            if vendor?.intValue == 11974 && product?.localizedCaseInsensitiveContains("Portal") == true { return true }
        }
        return false
    }
}
