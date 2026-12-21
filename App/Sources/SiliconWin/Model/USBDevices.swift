import Foundation
import IOKit

/// A USB device of the Mac that a VM takes over while it runs.
///
/// QEMU matches it by vendor and product ID. If several connected devices
/// share both IDs, QEMU takes the first one it finds.
struct USBDeviceSelection: Codable, Hashable, Identifiable {
    var vendorID: UInt16
    var productID: UInt16
    /// Shown in the settings while the device isn't connected.
    var name: String

    var id: String { USBDeviceSelection.idString(vendorID, productID) }

    static func idString(_ vendorID: UInt16, _ productID: UInt16) -> String {
        String(format: "%04x:%04x", vendorID, productID)
    }
}

/// A USB device that is connected to the Mac right now.
struct HostUSBDevice: Identifiable, Hashable {
    var vendorID: UInt16
    var productID: UInt16
    var name: String
    var vendorName: String?
    /// A macOS driver has claimed one of its interfaces (drives, keyboards,
    /// audio, ...). QEMU usually can't take such a device over.
    var inUseByMac: Bool

    var id: String { USBDeviceSelection.idString(vendorID, productID) }
    var selection: USBDeviceSelection { .init(vendorID: vendorID, productID: productID, name: name) }

    /// The USB devices connected to the Mac, without hubs, one entry per
    /// vendor and product ID, sorted by name.
    static func connected() -> [HostUSBDevice] {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOUSBHostDevice"), &iterator) == KERN_SUCCESS else {
            return []
        }
        defer { IOObjectRelease(iterator) }

        var devices: [String: HostUSBDevice] = [:]
        while true {
            let service = IOIteratorNext(iterator)
            if service == 0 { break }
            defer { IOObjectRelease(service) }

            guard let vendor = (property(service, "idVendor") as? NSNumber)?.uint16Value,
                  let product = (property(service, "idProduct") as? NSNumber)?.uint16Value else { continue }
            if (property(service, "bDeviceClass") as? NSNumber)?.intValue == 9 { continue }  // hub

            let vendorName = trimmed(property(service, "USB Vendor Name") as? String)
            let name = trimmed(property(service, "USB Product Name") as? String)
                ?? "USB device \(USBDeviceSelection.idString(vendor, product))"
            let device = HostUSBDevice(vendorID: vendor, productID: product, name: name,
                                       vendorName: vendorName, inUseByMac: hasClaimedInterface(service))
            devices[device.id] = devices[device.id] ?? device
        }
        return devices.values.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private static func property(_ entry: io_registry_entry_t, _ key: String) -> Any? {
        IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
    }

    private static func trimmed(_ text: String?) -> String? {
        guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        return text
    }

    /// Whether any interface of the device has a driver attached below it.
    private static func hasClaimedInterface(_ device: io_registry_entry_t) -> Bool {
        var children: io_iterator_t = 0
        guard IORegistryEntryGetChildIterator(device, kIOServicePlane, &children) == KERN_SUCCESS else { return false }
        defer { IOObjectRelease(children) }
        while true {
            let child = IOIteratorNext(children)
            if child == 0 { return false }
            defer { IOObjectRelease(child) }
            guard IOObjectConformsTo(child, "IOUSBHostInterface") != 0 else { continue }
            var drivers: io_iterator_t = 0
            guard IORegistryEntryGetChildIterator(child, kIOServicePlane, &drivers) == KERN_SUCCESS else { continue }
            defer { IOObjectRelease(drivers) }
            let driver = IOIteratorNext(drivers)
            if driver != 0 {
                IOObjectRelease(driver)
                return true
            }
        }
    }
}
