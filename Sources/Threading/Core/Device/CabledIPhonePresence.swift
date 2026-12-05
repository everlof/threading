import Foundation
import IOKit

// MARK: - Presence

/// The trusted iPhones on a cable right now. The pane header's iPhone button follows this, and an
/// iPhone tab showing a phone by its broadcast hands it to the cable once it appears here.
///
/// A plug only gives a USB serial number. Whether that phone trusts this Mac, and what it is
/// called, comes from CoreDevice, so each change asks `devicectl` once. While a plugged phone is
/// still missing from that answer, it asks again on `confirmationSchedule`: CoreDevice takes a few
/// seconds after a plug, and longer while the person answers the phone's Trust prompt. An unplug
/// asks nothing. Nothing here opens the phone's screen; that waits until someone presses the button.
@MainActor
final class CabledIPhonePresence {
    static let didChange = Notification.Name("CabledIPhonePresenceDidChange")

    /// The app's one instance. Hosted tests never touch the USB registry or CoreDevice.
    static let shared = CabledIPhonePresence(
        watcher: StateManager.isHostedTest ? nil : USBIPhoneWatcher(),
        discover: { try await DevicectlPhysicalDeviceControl().availableDevices() }
    )

    /// The wait before each CoreDevice question after a plug. The waits add up to about a minute,
    /// enough to answer the Trust prompt, with at most seven `devicectl` runs per plug.
    static let confirmationSchedule: [Duration] = [
        .zero, .seconds(1), .seconds(2), .seconds(4), .seconds(8), .seconds(15), .seconds(30),
    ]

    /// Cabled, trusted iPhones in CoreDevice's order: by name.
    private(set) var devices: [PhysicalDevice] = []

    private let watcher: (any CabledIPhoneWatching)?
    private let discover: @Sendable () async throws -> [PhysicalDevice]
    private let schedule: [Duration]
    private var serials: Set<String> = []
    private var confirmation: Task<Void, Never>?
    private var started = false

    init(
        watcher: (any CabledIPhoneWatching)?,
        discover: @escaping @Sendable () async throws -> [PhysicalDevice],
        schedule: [Duration] = CabledIPhonePresence.confirmationSchedule
    ) {
        self.watcher = watcher
        self.discover = discover
        self.schedule = schedule
    }

    /// Starts watching the USB registry. Repeated calls do nothing.
    func start() {
        guard !started, let watcher else { return }
        started = true
        watcher.start { [weak self] serials in
            Task { @MainActor in self?.serialsChanged(serials) }
        }
    }

    /// The watcher's report: the serial numbers of the iPhones on a cable now.
    func serialsChanged(_ next: Set<String>) {
        guard next != serials else { return }
        serials = next
        confirmation?.cancel()
        confirmation = nil

        // An unplug needs no question: whatever left is gone.
        publish(devices.filter { next.contains($0.id.usbSerialNumber) })
        guard !next.isSubset(of: Set(devices.map(\.id.usbSerialNumber))) else { return }

        confirmation = Task { [weak self, discover, schedule] in
            for delay in schedule {
                if delay > .zero { try? await Task.sleep(for: delay) }
                guard !Task.isCancelled else { return }
                let catalogue = (try? await discover()) ?? []
                guard !Task.isCancelled, let self else { return }
                let cabled = catalogue.filter {
                    $0.connection == .usb && next.contains($0.id.usbSerialNumber)
                }
                self.publish(cabled)
                if Set(cabled.map(\.id.usbSerialNumber)) == next { return }
            }
        }
    }

    /// Waits for the current CoreDevice confirmation to finish.
    func confirmationForTesting() async {
        await confirmation?.value
    }

    private func publish(_ next: [PhysicalDevice]) {
        guard next != devices else { return }
        devices = next
        NotificationCenter.default.post(name: Self.didChange, object: self)
    }
}

extension PhysicalDeviceID {
    /// The serial number the phone gives over USB: its hardware UDID without the hyphen.
    var usbSerialNumber: String {
        rawValue.replacingOccurrences(of: "-", with: "").uppercased()
    }
}

// MARK: - USB registry

/// Reports the USB serial numbers of the iPhones on a cable whenever that set changes.
protocol CabledIPhoneWatching: AnyObject, Sendable {
    /// Starts reporting. The first report covers the phones already plugged in.
    func start(onChange: @escaping @Sendable (Set<String>) -> Void)
}

/// Watches macOS's USB registry through IOKit's matching notifications. It never polls, so an
/// idle Mac does no work here.
///
/// The match is narrowed twice: to Apple's vendor ID, and then to devices whose USB product name is
/// "iPhone". A keyboard, a trackpad or a display therefore never starts a CoreDevice question.
final class USBIPhoneWatcher: CabledIPhoneWatching, @unchecked Sendable {
    private enum USB {
        static let deviceClass = "IOUSBHostDevice"
        static let vendorIDKey = "idVendor"
        static let appleVendorID = 0x05AC
        static let productNameKey = "USB Product Name"
        static let serialNumberKey = "USB Serial Number"
        static let iPhoneProductName = "iPhone"
        static let queueLabel = "codes.threading.usb-iphones"
    }

    // Touched only on `queue`, which is also where IOKit delivers its notifications.
    private let queue = DispatchQueue(label: USB.queueLabel, qos: .utility)
    private var port: IONotificationPortRef?
    private var iterators: [io_iterator_t] = []
    private var serialsByEntry: [UInt64: String] = [:]
    private var onChange: (@Sendable (Set<String>) -> Void)?

    func start(onChange: @escaping @Sendable (Set<String>) -> Void) {
        queue.async { [self] in
            guard port == nil, let port = IONotificationPortCreate(kIOMainPortDefault) else { return }
            self.port = port
            self.onChange = onChange
            IONotificationPortSetDispatchQueue(port, queue)
            let context = Unmanaged.passUnretained(self).toOpaque()
            arm(port, kIOFirstMatchNotification, context) { context, iterator in
                guard let context else { return }
                Unmanaged<USBIPhoneWatcher>.fromOpaque(context).takeUnretainedValue()
                    .drain(iterator, plugged: true)
            }
            arm(port, kIOTerminatedNotification, context) { context, iterator in
                guard let context else { return }
                Unmanaged<USBIPhoneWatcher>.fromOpaque(context).takeUnretainedValue()
                    .drain(iterator, plugged: false)
            }
            report()
        }
    }

    /// Registers one notification. Draining its iterator both reads the devices already present
    /// and arms the notification; an undrained iterator never fires.
    private func arm(
        _ port: IONotificationPortRef,
        _ type: String,
        _ context: UnsafeMutableRawPointer,
        _ callback: IOServiceMatchingCallback
    ) {
        guard let matching = IOServiceMatching(USB.deviceClass) as NSMutableDictionary? else { return }
        // Through `IOPropertyMatch`, not as a top-level key: the USB host family matches a vendor
        // ID only together with a product ID, so `idVendor` alone at the top matched nothing,
        // even with a phone plugged in.
        matching[kIOPropertyMatchKey] = [USB.vendorIDKey: USB.appleVendorID]
        var iterator: io_iterator_t = 0
        guard IOServiceAddMatchingNotification(port, type, matching, callback, context, &iterator)
            == KERN_SUCCESS else { return }
        iterators.append(iterator)
        collect(iterator, plugged: type == kIOFirstMatchNotification)
    }

    private func drain(_ iterator: io_iterator_t, plugged: Bool) {
        collect(iterator, plugged: plugged)
        report()
    }

    private func collect(_ iterator: io_iterator_t, plugged: Bool) {
        while case let service = IOIteratorNext(iterator), service != IO_OBJECT_NULL {
            defer { IOObjectRelease(service) }
            var entryID: UInt64 = 0
            guard IORegistryEntryGetRegistryEntryID(service, &entryID) == KERN_SUCCESS else { continue }
            guard plugged else {
                serialsByEntry[entryID] = nil
                continue
            }
            guard string(USB.productNameKey, of: service) == USB.iPhoneProductName,
                  let serial = string(USB.serialNumberKey, of: service)?.uppercased(),
                  !serial.isEmpty else { continue }
            serialsByEntry[entryID] = serial
        }
    }

    private func string(_ key: String, of service: io_object_t) -> String? {
        IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? String
    }

    private func report() {
        onChange?(Set(serialsByEntry.values))
    }
}
