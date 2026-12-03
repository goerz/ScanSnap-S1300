// SPDX-FileCopyrightText: 2026 Michael Goerz
// SPDX-License-Identifier: MIT

import Foundation
import IOKit
import IOUSBHost
import ScanSnapCore
import Synchronization

/// Why the scanner could not be opened.
public enum OpenError: Error, CustomStringConvertible, Sendable {
    /// Another program holds the device, named by the `UsbExclusiveOwner`
    /// registry property when macOS records one.
    case busy(owner: String?)
    case gone
    case failed(String)

    public var description: String {
        switch self {
        case let .busy(owner?):
            "the scanner is in use by another program (\(owner)). Quit it and try again"
        case .busy(nil):
            "the scanner is in use by another program (ScanSnap Manager, usually). Quit it and try again"
        case .gone: "the scanner disconnected while opening it"
        case let .failed(why): why
        }
    }
}

/// The scanner's bulk pipes through IOUSBHost. One instance owns the device
/// for the whole session: it opens
/// the `IOUSBHostDevice`, sets configuration 1 only if the device has none,
/// opens the interface and the pipes OUT `0x02` and IN `0x81`, and never
/// clears a halt or resets the device.
public final class IOUSBHostTransport: USBTransport, @unchecked Sendable {
    public static let outEndpoint = 0x02
    public static let inEndpoint = 0x81

    private let device: IOUSBHostDevice
    private let interface: IOUSBHostInterface
    private let outPipe: IOUSBHostPipe
    private let inPipe: IOUSBHostPipe
    private let state: State

    /// Whether this open sent SET_CONFIGURATION, for `-v`.
    public let configured: Bool

    final class State: Sendable {
        let terminated = Atomic<Bool>(false)
        let closed = Atomic<Bool>(false)
    }

    private init(device: IOUSBHostDevice, interface: IOUSBHostInterface, outPipe: IOUSBHostPipe,
                 inPipe: IOUSBHostPipe, state: State, configured: Bool) {
        self.device = device
        self.interface = interface
        self.outPipe = outPipe
        self.inPipe = inPipe
        self.state = state
        self.configured = configured
    }

    deinit { close() }

    /// Opens the device behind `service` (an `IOUSBHostDevice` node).
    public static func open(service: io_service_t, trace: ((String) -> Void)? = nil) throws(OpenError) -> IOUSBHostTransport {
        let state = State()
        let handler: IOUSBHostInterestHandler = { _, messageType, _ in
            if messageType == kIOMessageServiceIsTerminatedValue {
                state.terminated.store(true, ordering: .sequentiallyConsistent)
            }
        }
        let device: IOUSBHostDevice
        do {
            device = try IOUSBHostDevice(__ioService: service, options: [], queue: nil, interestHandler: handler)
        } catch {
            if let owner = exclusiveOwner(of: service) { throw .busy(owner: owner) }
            let code = Self.code(of: error)
            trace?("open failed: \(describe(error))")
            if code == kIOReturnExclusiveAccessValue || code == kIOReturnNotPermittedValue { throw .busy(owner: nil) }
            if code == kIOReturnNoDeviceValue || code == kIOReturnNotFoundValue { throw .gone }
            throw .failed("cannot open the scanner: \(describe(error))")
        }

        var configured = false
        var opened: (IOUSBHostInterface, IOUSBHostPipe, IOUSBHostPipe)?
        do {
            if device.configurationDescriptor == nil {
                trace?("device unconfigured, setting configuration 1")
                try device.__configure(withValue: 1, matchInterfaces: true)
                configured = true
            } else {
                trace?("device already configured")
            }
            guard let interfaceService = waitForInterface(of: service, seconds: 3) else {
                throw OpenError.failed("the scanner's USB interface did not appear")
            }
            defer { IOObjectRelease(interfaceService) }
            let interface: IOUSBHostInterface
            do {
                interface = try IOUSBHostInterface(__ioService: interfaceService, options: [], queue: nil, interestHandler: handler)
            } catch {
                if let owner = exclusiveOwner(of: interfaceService) { throw OpenError.busy(owner: owner) }
                throw OpenError.failed("cannot open the scanner's interface: \(describe(error))")
            }
            do {
                let outPipe = try interface.copyPipe(withAddress: outEndpoint)
                let inPipe = try interface.copyPipe(withAddress: inEndpoint)
                opened = (interface, outPipe, inPipe)
            } catch {
                interface.destroy()
                throw OpenError.failed("the scanner's interface has no bulk pipes 0x02 and 0x81: \(describe(error))")
            }
        } catch let error as OpenError {
            device.destroy()
            throw error
        } catch {
            device.destroy()
            if state.terminated.load(ordering: .sequentiallyConsistent) { throw .gone }
            throw .failed("cannot configure the scanner: \(describe(error))")
        }
        let (interface, outPipe, inPipe) = opened!
        return IOUSBHostTransport(device: device, interface: interface, outPipe: outPipe, inPipe: inPipe,
                                  state: state, configured: configured)
    }

    /// Opens the device, retrying for a few seconds while it is busy without
    /// a named owner: right after the chute opens, macOS is still setting the
    /// new device up, and the first open can fail (seen on 2026-12-03).
    public static func open(service: io_service_t, retryFor seconds: TimeInterval,
                            trace: ((String) -> Void)? = nil) throws(OpenError) -> IOUSBHostTransport {
        let deadline = Date().addingTimeInterval(seconds)
        while true {
            do {
                return try open(service: service, trace: trace)
            } catch .busy(owner: nil) where Date() < deadline {
                Thread.sleep(forTimeInterval: 0.25)
            } catch .failed(_) where Date() < deadline {
                Thread.sleep(forTimeInterval: 0.25)
            }
        }
    }

    public var isTerminated: Bool { state.terminated.load(ordering: .sequentiallyConsistent) }

    public func write(_ data: [UInt8], timeout: TimeInterval) throws(TransportError) {
        guard !state.closed.load(ordering: .sequentiallyConsistent) else { throw .failed("the device is closed") }
        let buffer = NSMutableData(bytes: data, length: data.count)
        var transferred = 0
        do {
            try outPipe.__sendIORequest(with: buffer, bytesTransferred: &transferred, completionTimeout: timeout)
        } catch {
            throw map(error)
        }
        guard transferred == data.count else {
            throw .failed("short write: \(transferred) of \(data.count) bytes")
        }
    }

    public func read(length: Int, timeout: TimeInterval) throws(TransportError) -> [UInt8] {
        guard !state.closed.load(ordering: .sequentiallyConsistent) else { throw .failed("the device is closed") }
        let buffer = NSMutableData(length: length)!
        var transferred = 0
        do {
            try inPipe.__sendIORequest(with: buffer, bytesTransferred: &transferred, completionTimeout: timeout)
        } catch {
            throw map(error)
        }
        return [UInt8](UnsafeRawBufferPointer(start: buffer.bytes, count: transferred))
    }

    public func close() {
        guard !state.closed.exchange(true, ordering: .sequentiallyConsistent) else { return }
        interface.destroy()
        device.destroy()
    }

    private func map(_ error: any Error) -> TransportError {
        let code = Self.code(of: error)
        if code == kIOReturnTimeoutValue { return .timeout }
        // When the chute closes, the transfer fails (kIOReturnNotReady, seen
        // on 2026-12-03) a moment before the termination notice arrives.
        let deadline = Date().addingTimeInterval(0.5)
        while !isTerminated, Date() < deadline { Thread.sleep(forTimeInterval: 0.01) }
        if isTerminated { return .disconnected }
        switch code {
        case kIOReturnNoDeviceValue, kIOReturnOfflineValue, kIOReturnNotAttachedValue: return .disconnected
        case kIOUSBPipeStalledValue, kUSBHostReturnPipeStalledValue: return .stalled
        default: return .failed(Self.describe(error))
        }
    }

    // MARK: Registry helpers

    static func code(of error: any Error) -> Int32 {
        Int32(truncatingIfNeeded: (error as NSError).code)
    }

    static func describe(_ error: any Error) -> String {
        String(format: "%@ (0x%08x)", (error as NSError).localizedDescription, UInt32(bitPattern: code(of: error)))
    }

    /// The `UsbExclusiveOwner` property of a service or its children.
    static func exclusiveOwner(of service: io_service_t) -> String? {
        if let owner = stringProperty("UsbExclusiveOwner", of: service) { return owner }
        var iterator: io_iterator_t = 0
        guard IORegistryEntryGetChildIterator(service, kIOServicePlane, &iterator) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(iterator) }
        while case let child = IOIteratorNext(iterator), child != 0 {
            defer { IOObjectRelease(child) }
            if let owner = stringProperty("UsbExclusiveOwner", of: child) { return owner }
        }
        return nil
    }

    static func stringProperty(_ key: String, of entry: io_registry_entry_t) -> String? {
        IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? String
    }

    /// The device's `IOUSBHostInterface` child. After SET_CONFIGURATION it
    /// can take a moment to appear.
    static func waitForInterface(of device: io_service_t, seconds: Double) -> io_service_t? {
        let deadline = Date().addingTimeInterval(seconds)
        repeat {
            var iterator: io_iterator_t = 0
            if IORegistryEntryGetChildIterator(device, kIOServicePlane, &iterator) == KERN_SUCCESS {
                defer { IOObjectRelease(iterator) }
                while case let child = IOIteratorNext(iterator), child != 0 {
                    if IOObjectConformsTo(child, "IOUSBHostInterface") != 0 { return child }
                    IOObjectRelease(child)
                }
            }
            Thread.sleep(forTimeInterval: 0.05)
        } while Date() < deadline
        return nil
    }
}

// IOReturn constants are macros that Swift imports as Int or not at all.
let kIOMessageServiceIsTerminatedValue: UInt32 = 0xe000_0010
let kIOReturnTimeoutValue = Int32(bitPattern: 0xe000_02d6)
let kIOReturnNoDeviceValue = Int32(bitPattern: 0xe000_02c0)
let kIOReturnNotFoundValue = Int32(bitPattern: 0xe000_02f0)
let kIOReturnOfflineValue = Int32(bitPattern: 0xe000_02d7)
let kIOReturnNotAttachedValue = Int32(bitPattern: 0xe000_02d9)
let kIOReturnExclusiveAccessValue = Int32(bitPattern: 0xe000_02c5)
let kIOReturnNotPermittedValue = Int32(bitPattern: 0xe000_02e2)
let kIOUSBPipeStalledValue = Int32(bitPattern: 0xe000_404f)
let kUSBHostReturnPipeStalledValue = Int32(bitPattern: 0xe000_5000)
