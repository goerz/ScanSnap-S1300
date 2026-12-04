// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT

import Foundation
import IOKit
import IOUSBHost

/// Watches the USB bus for the scanner. The paper chute is its power switch,
/// so opening the chute is a hotplug arrival and closing it a removal.
public final class DeviceWatcher: @unchecked Sendable {
    public enum Event: Sendable {
        /// A retained `IOUSBHostDevice` service; the receiver releases it.
        case arrived(io_service_t)
        case removed
    }

    public static let vendorID = 0x04c5
    public static let productID = 0x11ed

    private let port: IONotificationPortRef
    private let queue = DispatchQueue(label: "scansnap.hotplug")
    private var iterators: [io_iterator_t] = []
    private let continuation: AsyncStream<Event>.Continuation
    public let events: AsyncStream<Event>

    /// Starts watching. An already connected scanner arrives at once.
    public init() {
        (events, continuation) = AsyncStream.makeStream(of: Event.self, bufferingPolicy: .unbounded)
        port = IONotificationPortCreate(kIOMainPortDefault)
        queue.setSpecific(key: Self.queueKey, value: true)
        IONotificationPortSetDispatchQueue(port, queue)
        queue.sync {
            arm(kIOFirstMatchNotification) { watcher, service in watcher.continuation.yield(.arrived(service)) }
            arm(kIOTerminatedNotification) { watcher, service in
                IOObjectRelease(service)
                watcher.continuation.yield(.removed)
            }
        }
    }

    deinit {
        // On the notification queue: a callback that is running (the
        // scanner leaving as the session ends) finishes first, and none
        // runs after, since the callbacks hold the watcher unowned.
        let teardown = { [port, iterators] in
            for iterator in iterators { IOObjectRelease(iterator) }
            IONotificationPortDestroy(port)
        }
        if DispatchQueue.getSpecific(key: Self.queueKey) != nil {
            teardown()
        } else {
            queue.sync(execute: teardown)
        }
        continuation.finish()
    }

    private static let queueKey = DispatchSpecificKey<Bool>()

    public static func matchingDictionary() -> CFMutableDictionary {
        IOUSBHostDevice.__createMatchingDictionary(
            withVendorID: NSNumber(value: vendorID), productID: NSNumber(value: productID),
            bcdDevice: nil, deviceClass: nil, deviceSubclass: nil, deviceProtocol: nil,
            speed: nil, productIDArray: nil
        ).takeRetainedValue()
    }

    /// The scanner if it is on the bus now, retained.
    public static func currentDevice() -> io_service_t? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, matchingDictionary())
        return service == 0 ? nil : service
    }

    private final class Box {
        unowned let watcher: DeviceWatcher
        let handle: (DeviceWatcher, io_service_t) -> Void
        init(_ watcher: DeviceWatcher, _ handle: @escaping (DeviceWatcher, io_service_t) -> Void) {
            self.watcher = watcher
            self.handle = handle
        }
    }

    private var boxes: [Box] = []

    private func arm(_ type: String, _ handle: @escaping (DeviceWatcher, io_service_t) -> Void) {
        let box = Box(self, handle)
        boxes.append(box)
        var iterator: io_iterator_t = 0
        let callback: IOServiceMatchingCallback = { refcon, iterator in
            let box = Unmanaged<Box>.fromOpaque(refcon!).takeUnretainedValue()
            DeviceWatcher.drain(iterator, box)
        }
        // IOServiceAddMatchingNotification consumes the dictionary.
        let result = IOServiceAddMatchingNotification(
            port, type, Self.matchingDictionary(), callback,
            Unmanaged.passUnretained(box).toOpaque(), &iterator
        )
        guard result == KERN_SUCCESS else { return }
        iterators.append(iterator)
        // Arm the notification by draining what already matches.
        Self.drain(iterator, box)
    }

    private static func drain(_ iterator: io_iterator_t, _ box: Box) {
        while case let service = IOIteratorNext(iterator), service != 0 {
            box.handle(box.watcher, service)
        }
    }
}
