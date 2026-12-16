import Foundation
import IOKit.hid

let matching: [String: Any] = [
    kIOHIDVendorIDKey as String: 0x05ac,
    kIOHIDProductIDKey as String: 0x1114,
    kIOHIDPrimaryUsagePageKey as String: 0x20,
    kIOHIDPrimaryUsageKey as String: 0x41,
]

let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
IOHIDManagerSetDeviceMatching(manager, matching as CFDictionary)
IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))

guard let devices = IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice>, !devices.isEmpty else {
    fputs("No matching Studio Display ambient light HID devices found.\n", stderr)
    exit(1)
}

for device in devices {
    let product = IOHIDDeviceGetProperty(device, kIOHIDProductKey as CFString) as? String ?? "Unknown"
    let locationID = IOHIDDeviceGetProperty(device, kIOHIDLocationIDKey as CFString) as? Int ?? 0
    print("Device: \(product) @ 0x\(String(locationID, radix: 16))")

    guard let elements = IOHIDDeviceCopyMatchingElements(device, nil, IOOptionBits(kIOHIDOptionsTypeNone)) as? [IOHIDElement] else {
        print("  No elements")
        continue
    }

    for element in elements {
        let usagePage = IOHIDElementGetUsagePage(element)
        let usage = IOHIDElementGetUsage(element)
        let reportID = IOHIDElementGetReportID(element)
        let reportSize = IOHIDElementGetReportSize(element)
        let reportCount = IOHIDElementGetReportCount(element)
        let elementType = IOHIDElementGetType(element).rawValue
        let unitExponent = IOHIDElementGetUnitExponent(element)
        let logicalMin = IOHIDElementGetLogicalMin(element)
        let logicalMax = IOHIDElementGetLogicalMax(element)
        let physicalMin = IOHIDElementGetPhysicalMin(element)
        let physicalMax = IOHIDElementGetPhysicalMax(element)

        var line = "  type=\(elementType) usagePage=0x\(String(usagePage, radix: 16)) usage=0x\(String(usage, radix: 16)) reportID=\(reportID) size=\(reportSize) count=\(reportCount) unitExp=\(unitExponent) logical=[\(logicalMin),\(logicalMax)] physical=[\(physicalMin),\(physicalMax)]"

        let valuePointer = UnsafeMutablePointer<Unmanaged<IOHIDValue>>.allocate(capacity: 1)
        defer { valuePointer.deallocate() }

        let status = IOHIDDeviceGetValueWithOptions(
            device,
            element,
            valuePointer,
            0x00020000
        )

        if status == kIOReturnSuccess {
            let value = valuePointer.pointee.takeUnretainedValue()
            let integerValue = IOHIDValueGetIntegerValue(value)
            let scaled = IOHIDValueGetScaledValue(value, IOHIDValueScaleType(kIOHIDValueScaleTypePhysical))
            line += " value=\(integerValue) scaled=\(scaled)"
        } else {
            line += " valueStatus=0x\(String(status, radix: 16))"
        }

        print(line)
    }
}
