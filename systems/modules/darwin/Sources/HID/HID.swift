import Foundation
import IOKit.hid

private extension IOHIDDevice {
  func property<Value>(_ key: String) -> Value? {
    IOHIDDeviceGetProperty(self, key as CFString) as? Value
  }
}

package struct HIDInterface {
  fileprivate let device: IOHIDDevice
  package let usagePage: Int

  package static func matching(vendor: UInt16, product: UInt16, name: String = "") -> [Self] {
    var criteria: [String: UInt16] = [:]
    if vendor != 0 { criteria[kIOHIDVendorIDKey] = vendor }
    if product != 0 { criteria[kIOHIDProductIDKey] = product }
    let manager = IOHIDManagerCreate(nil, IOHIDManagerOptions.independentDevices.rawValue)
    IOHIDManagerSetDeviceMatching(manager, criteria as CFDictionary)
    guard let devices = IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice> else { return [] }
    var interfaces: [Self] = []
    for device in devices {
      guard name.isEmpty || device.property(kIOHIDProductKey) == name else { continue }
      let page = device.property(kIOHIDPrimaryUsagePageKey) ?? 0
      let usage = device.property(kIOHIDPrimaryUsageKey) ?? 0
      interfaces.append(Self(device: device, usagePage: page))
      // Composite interfaces may advertise additional top-level collections
      guard let pairs: [[String: Int]] = device.property(kIOHIDDeviceUsagePairsKey) else { continue }
      for pair in pairs {
        guard let otherPage = pair[kIOHIDDeviceUsagePageKey],
          let otherUsage = pair[kIOHIDDeviceUsageKey],
          (otherPage, otherUsage) != (page, usage)
        else { continue }
        interfaces.append(Self(device: device, usagePage: otherPage))
      }
    }
    return interfaces
  }
}

private struct HIDError: Error, CustomStringConvertible {
  let status: IOReturn

  var description: String {
    switch status {
    case kIOReturnNotPermitted:
      "not permitted; grant Input Monitoring to the terminal running dotfiles setup"
    case kIOReturnExclusiveAccess:
      "exclusive access; stop Kanata before changing Logitech platform mode"
    default: "HID: \(String(cString: mach_error_string(status)))"
    }
  }
}

package final class HIDDevice {
  private let device: IOHIDDevice
  private let queue = DispatchQueue(label: "dev.4evy.hid-input")
  private let cancelled = DispatchSemaphore(value: 0)
  private let buffer: UnsafeMutablePointer<UInt8>

  // Only the input queue accesses the current transaction
  private final class Input {
    var receive: ((IOReturn, Span<UInt8>) -> Void)?
  }
  private let input = Input()

  package init(_ interface: HIDInterface) throws {
    device = interface.device
    let status = IOHIDDeviceOpen(device, 0)
    guard status == kIOReturnSuccess else { throw HIDError(status: status) }
    let size = device.property(kIOHIDMaxInputReportSizeKey) ?? 64
    buffer = .allocate(capacity: size)
    IOHIDDeviceSetDispatchQueue(device, queue)
    IOHIDDeviceSetCancelHandler(device) { [cancelled] in cancelled.signal() }
    let context = Unmanaged.passUnretained(input).toOpaque()
    IOHIDDeviceRegisterInputReportCallback(
      device, buffer, size,
      { context, status, _, _, _, bytes, count in
        let input = Unmanaged<Input>.fromOpaque(context!).takeUnretainedValue()
        let report = UnsafeBufferPointer(start: bytes, count: count)
        input.receive?(status, report.span)
      }, context)
    IOHIDDeviceRegisterRemovalCallback(
      device,
      { context, _, _ in
        let input = Unmanaged<Input>.fromOpaque(context!).takeUnretainedValue()
        input.receive?(kIOReturnNoDevice, Span())
      }, context)
    IOHIDDeviceActivate(device)
  }

  deinit {
    IOHIDDeviceCancel(device)
    cancelled.wait()
    IOHIDDeviceClose(device, 0)
    buffer.deallocate()
  }

  package func write(size: Int, _ fill: (inout MutableSpan<UInt8>) -> Void) throws {
    let status = withUnsafeTemporaryAllocation(of: UInt8.self, capacity: size) { bytes in
      bytes.initialize(repeating: 0)
      var report = bytes.mutableSpan
      fill(&report)
      return IOHIDDeviceSetReport(
        device, kIOHIDReportTypeOutput, Int(bytes[0]), bytes.baseAddress!, bytes.count)
    }
    guard status == kIOReturnSuccess else { throw HIDError(status: status) }
  }

  package func request<T>(
    until deadline: @autoclosure () -> DispatchTime, send: () throws -> Void,
    matching match: @escaping (Span<UInt8>) throws -> T?
  ) throws -> T? {
    let ready = DispatchSemaphore(value: 0)
    var reply: Result<T, Error>?
    // Drain queued input before arming the matcher, but catch immediate replies
    queue.sync {
      input.receive = { status, bytes in
        guard reply == nil else { return }
        do {
          guard status == kIOReturnSuccess else { throw HIDError(status: status) }
          guard let value = try match(bytes) else { return }
          reply = .success(value)
        } catch { reply = .failure(error) }
        ready.signal()
      }
    }
    defer { queue.sync { input.receive = nil } }
    try send()
    let end = deadline()
    guard ready.wait(timeout: end) == .success, .now() < end else { return nil }
    return try reply?.get()
  }
}
