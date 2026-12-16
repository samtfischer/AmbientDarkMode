import ApplicationServices
import Darwin
import Foundation
import IOKit
import IOKit.hid
import IOKit.graphics

struct AmbientLightReading {
    let normalizedLevel: Double
    let rawValue: Double
    let rawUnit: String
    let rawDescription: String
    let sourceDescription: String
}

protocol AmbientLightSource {
    var sourceName: String { get }
    func currentReading() -> AmbientLightReading?
}

enum AmbientLightSourceFactory {
    static func bestAvailableSource() -> AmbientLightSource? {
        if let studioDisplaySource = StudioDisplayAmbientLightHIDSource(),
           studioDisplaySource.currentReading() != nil {
            return studioDisplaySource
        }

        let lmuSource = LMUAmbientLightSource()
        if lmuSource.currentReading() != nil {
            return lmuSource
        }

        if let appleSiliconSource = AppleSiliconAmbientLightHIDSource(),
           appleSiliconSource.currentReading() != nil {
            return appleSiliconSource
        }

        if let appleDisplaySource = DisplayBrightnessAmbientProxySource(preferredDisplayNameContains: "Apple"),
           appleDisplaySource.currentReading() != nil {
            return appleDisplaySource
        }

        return nil
    }
}

final class StudioDisplayAmbientLightHIDSource: AmbientLightSource {
    private static let vendorID = 0x05ac
    private static let productID = 0x1114
    private static let sensorUsagePage = 0x20
    private static let ambientLightUsage = 0x41
    private static let illuminanceUsage = 0x04D1
    private static let getValueWithUpdateOption: UInt32 = 0x0002_0000

    let sourceName = "Studio Display Ambient Light Sensor"

    private let manager: IOHIDManager
    private let device: IOHIDDevice
    private let illuminanceElement: IOHIDElement

    init?() {
        let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        let matching: [String: Any] = [
            kIOHIDVendorIDKey as String: Self.vendorID,
            kIOHIDProductIDKey as String: Self.productID,
            kIOHIDPrimaryUsagePageKey as String: Self.sensorUsagePage,
            kIOHIDPrimaryUsageKey as String: Self.ambientLightUsage,
        ]

        IOHIDManagerSetDeviceMatching(manager, matching as CFDictionary)
        guard IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone)) == kIOReturnSuccess,
              let devices = IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice> else {
            return nil
        }

        for device in devices {
            _ = IOHIDDeviceOpen(device, IOOptionBits(kIOHIDOptionsTypeNone))

            guard let elements = IOHIDDeviceCopyMatchingElements(device, nil, IOOptionBits(kIOHIDOptionsTypeNone)) as? [IOHIDElement],
                  let illuminanceElement = elements.first(where: {
                      IOHIDElementGetUsagePage($0) == Self.sensorUsagePage
                          && IOHIDElementGetUsage($0) == Self.illuminanceUsage
                  }) else {
                continue
            }

            self.manager = manager
            self.device = device
            self.illuminanceElement = illuminanceElement
            return
        }

        IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone))
        return nil
    }

    deinit {
        IOHIDDeviceClose(device, IOOptionBits(kIOHIDOptionsTypeNone))
        IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone))
    }

    func currentReading() -> AmbientLightReading? {
        guard let rawValue = currentIntegerValue(for: illuminanceElement) else {
            return nil
        }

        let lux = Double(rawValue) * pow(10, Double(hidBase10Exponent(IOHIDElementGetUnitExponent(illuminanceElement))))
        let normalized = normalizedLevel(forLux: lux)

        return AmbientLightReading(
            normalizedLevel: normalized,
            rawValue: lux,
            rawUnit: "lux",
            rawDescription: String(format: "%.1f lux", lux),
            sourceDescription: sourceName
        )
    }

    private func currentIntegerValue(for element: IOHIDElement) -> Int? {
        let valuePointer = UnsafeMutablePointer<Unmanaged<IOHIDValue>>.allocate(capacity: 1)
        defer { valuePointer.deallocate() }

        let status = IOHIDDeviceGetValueWithOptions(
            device,
            element,
            valuePointer,
            Self.getValueWithUpdateOption
        )

        guard status == kIOReturnSuccess else {
            return nil
        }

        let value = valuePointer.pointee.takeUnretainedValue()
        return IOHIDValueGetIntegerValue(value)
    }

    private func hidBase10Exponent(_ rawExponent: UInt32) -> Int {
        let nibble = Int(rawExponent) & 0xF
        return nibble >= 8 ? nibble - 16 : nibble
    }

    private func normalizedLevel(forLux lux: Double) -> Double {
        let clampedLux = max(lux, 0)
        return min(max(log10(clampedLux + 1) / log10(2_000), 0), 1)
    }
}

final class LMUAmbientLightSource: AmbientLightSource {
    let sourceName = "Direct Ambient Light Sensor"

    func currentReading() -> AmbientLightReading? {
        guard let rawValue = readRawLuxLikeValue() else {
            return nil
        }

        let normalized = min(max(log10(rawValue + 1) / log10(65_535), 0), 1)
        return AmbientLightReading(
            normalizedLevel: normalized,
            rawValue: rawValue,
            rawUnit: "raw",
            rawDescription: String(format: "%.0f", rawValue),
            sourceDescription: sourceName
        )
    }

    private func readRawLuxLikeValue() -> Double? {
        let matching = IOServiceMatching("AppleLMUController")
        let service = IOServiceGetMatchingService(kIOMainPortDefault, matching)
        guard service != 0 else {
            return nil
        }
        defer { IOObjectRelease(service) }

        var connection: io_connect_t = 0
        let openResult = IOServiceOpen(service, mach_task_self_, 0, &connection)
        guard openResult == KERN_SUCCESS else {
            return nil
        }
        defer { IOServiceClose(connection) }

        var outputs = [UInt64](repeating: 0, count: 2)
        var outputCount = UInt32(outputs.count)
        let result = IOConnectCallMethod(
            connection,
            0,
            nil,
            0,
            nil,
            0,
            &outputs,
            &outputCount,
            nil,
            nil
        )

        guard result == KERN_SUCCESS, outputCount >= 2 else {
            return nil
        }

        return Double(outputs[0] + outputs[1]) / 2.0
    }
}

final class DisplayBrightnessAmbientProxySource: AmbientLightSource {
    let sourceName: String
    private let preferredDisplayNameContains: String
    private let displayServices = DisplayServicesLoader()

    init?(preferredDisplayNameContains: String) {
        guard displayServices.isAvailable else {
            return nil
        }

        self.preferredDisplayNameContains = preferredDisplayNameContains
        self.sourceName = "Display Brightness Proxy"
    }

    func currentReading() -> AmbientLightReading? {
        guard let display = DisplayInfo.onlineDisplays().first(where: { info in
            info.name.localizedCaseInsensitiveContains(preferredDisplayNameContains)
        }) ?? DisplayInfo.onlineDisplays().first(where: \.isBuiltInOrAppleDisplay) else {
            return nil
        }

        guard let brightness = displayServices.brightness(for: display.id) else {
            return nil
        }

        return AmbientLightReading(
            normalizedLevel: Double(brightness),
            rawValue: Double(brightness * 100),
            rawUnit: "%",
            rawDescription: String(format: "%.0f%%", brightness * 100),
            sourceDescription: "\(sourceName) (\(display.name))"
        )
    }
}

struct DisplayInfo {
    let id: CGDirectDisplayID
    let name: String
    let isBuiltInOrAppleDisplay: Bool

    static func onlineDisplays() -> [DisplayInfo] {
        var displayCount: UInt32 = 0
        guard CGGetOnlineDisplayList(0, nil, &displayCount) == .success else {
            return []
        }

        var ids = [CGDirectDisplayID](repeating: 0, count: Int(displayCount))
        guard CGGetOnlineDisplayList(displayCount, &ids, &displayCount) == .success else {
            return []
        }

        return ids.compactMap { id in
            displayInfo(for: id)
        }
    }

    private static func displayInfo(for id: CGDirectDisplayID) -> DisplayInfo? {
        let vendorID = CGDisplayVendorNumber(id)
        let productID = CGDisplayModelNumber(id)
        let serialNumber = CGDisplaySerialNumber(id)

        let matching = IOServiceMatching("IODisplayConnect")
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS else {
            return nil
        }
        defer { IOObjectRelease(iterator) }

        var service = IOIteratorNext(iterator)
        while service != 0 {
            defer { IOObjectRelease(service) }

            guard let info = IODisplayCreateInfoDictionary(service, IOOptionBits(kIODisplayOnlyPreferredName)).takeRetainedValue() as? [String: Any] else {
                service = IOIteratorNext(iterator)
                continue
            }

            let serviceVendorID = info[kDisplayVendorID as String] as? UInt32
            let serviceProductID = info[kDisplayProductID as String] as? UInt32
            let serviceSerialNumber = info[kDisplaySerialNumber as String] as? UInt32 ?? 0

            if serviceVendorID == vendorID, serviceProductID == productID,
               (serialNumber == 0 || serviceSerialNumber == serialNumber) {
                let names = info[kDisplayProductName as String] as? [String: String]
                let displayName = names?.values.first ?? "Display \(id)"
                let isApple = displayName.localizedCaseInsensitiveContains("Apple")
                    || displayName.localizedCaseInsensitiveContains("Studio Display")
                    || displayName.localizedCaseInsensitiveContains("Pro Display")
                    || CGDisplayIsBuiltin(id) != 0

                return DisplayInfo(id: id, name: displayName, isBuiltInOrAppleDisplay: isApple)
            }

            service = IOIteratorNext(iterator)
        }

        let fallbackName = CGDisplayIsBuiltin(id) != 0 ? "Built-in Display" : "Display \(id)"
        return DisplayInfo(id: id, name: fallbackName, isBuiltInOrAppleDisplay: CGDisplayIsBuiltin(id) != 0)
    }
}

final class DisplayServicesLoader {
    typealias GetBrightness = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32

    private let handle: UnsafeMutableRawPointer?
    private let getBrightnessSymbol: GetBrightness?

    var isAvailable: Bool {
        getBrightnessSymbol != nil
    }

    init() {
        let path = "/System/Library/PrivateFrameworks/DisplayServices.framework/Versions/A/DisplayServices"
        handle = dlopen(path, RTLD_NOW)

        if let handle, let symbol = dlsym(handle, "DisplayServicesGetBrightness") {
            getBrightnessSymbol = unsafeBitCast(symbol, to: GetBrightness.self)
        } else {
            getBrightnessSymbol = nil
        }
    }

    deinit {
        if let handle {
            dlclose(handle)
        }
    }

    func brightness(for displayID: CGDirectDisplayID) -> Float? {
        guard let getBrightnessSymbol else {
            return nil
        }

        var brightness: Float = 0
        let result = getBrightnessSymbol(displayID, &brightness)
        guard result == 0 else {
            return nil
        }

        return min(max(brightness, 0), 1)
    }
}

final class AppleSiliconAmbientLightHIDSource: AmbientLightSource {
    private static let sensorUsagePage = 0xFF00
    private static let ambientLightUsage = 0x0004
    private static let ambientLightEventType: Int64 = 12
    private static let fieldAmbientLightSensorLevel: UInt32 = 0x000C_0000
    private static let fieldAmbientLightSensorIlluminance: UInt32 = 0x000C_000B

    let sourceName = "Built-in Ambient Light Sensor"

    private let client: AnyObject
    private let service: AnyObject

    init?() {
        guard let clientUnmanaged = hidEventSystemClientCreate(kCFAllocatorDefault) else {
            return nil
        }
        let client = clientUnmanaged.takeRetainedValue()

        let matching: [String: Any] = [
            "PrimaryUsagePage": Self.sensorUsagePage,
            "PrimaryUsage": Self.ambientLightUsage,
        ]
        hidEventSystemClientSetMatching(client, matching as CFDictionary)

        guard let servicesArray = hidEventSystemClientCopyServices(client)?.takeRetainedValue() as? [AnyObject],
              let firstService = servicesArray.first else {
            return nil
        }

        self.client = client
        self.service = firstService
    }

    func currentReading() -> AmbientLightReading? {
        guard let event = hidServiceClientCopyEvent(service, Self.ambientLightEventType, 0, 0)?.takeRetainedValue() else {
            return nil
        }

        let illuminance = hidEventGetFloatValue(event, Self.fieldAmbientLightSensorIlluminance)
        let level = hidEventGetFloatValue(event, Self.fieldAmbientLightSensorLevel)
        let lux = illuminance > 0 ? illuminance : max(level, 0)
        guard lux.isFinite else {
            return nil
        }

        let normalized = min(max(log10(max(lux, 0) + 1) / log10(2_000), 0), 1)
        return AmbientLightReading(
            normalizedLevel: normalized,
            rawValue: lux,
            rawUnit: "lux",
            rawDescription: String(format: "%.1f lux", lux),
            sourceDescription: sourceName
        )
    }
}

@_silgen_name("IOHIDEventSystemClientCreate")
private func hidEventSystemClientCreate(_ allocator: CFAllocator?) -> Unmanaged<AnyObject>?

@_silgen_name("IOHIDEventSystemClientSetMatching")
private func hidEventSystemClientSetMatching(_ client: AnyObject, _ match: CFDictionary)

@_silgen_name("IOHIDEventSystemClientCopyServices")
private func hidEventSystemClientCopyServices(_ client: AnyObject) -> Unmanaged<CFArray>?

@_silgen_name("IOHIDServiceClientCopyEvent")
private func hidServiceClientCopyEvent(_ service: AnyObject, _ type: Int64, _ options: Int32, _ timeout: Int64) -> Unmanaged<AnyObject>?

@_silgen_name("IOHIDEventGetFloatValue")
private func hidEventGetFloatValue(_ event: AnyObject, _ field: UInt32) -> Double
