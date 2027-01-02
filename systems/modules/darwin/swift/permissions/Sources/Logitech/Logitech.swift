import ArgumentParser
import Foundation
import HID
import IOKit.hid

private func report(_ message: String) {
  print("logitech-platform: \(message)")
}

private func integer<T: FixedWidthInteger>(_ text: String) throws -> T {
  let hex = text.hasPrefix("0x") || text.hasPrefix("0X")
  let digits = text.dropFirst(hex ? 2 : 0)
  guard digits.first?.isHexDigit == true, let value = T(digits, radix: hex ? 16 : 10) else {
    throw ValidationError("Expected an integer between 0 and \(T.max).")
  }
  return value
}

private enum HostOS: String, CaseIterable, ExpressibleByArgument {
  case windows, linux, chrome, android, macos, ios, webos

  var mask: UInt16 {
    switch self {
    case .windows: 0x0100
    case .linux: 0x0400
    case .chrome: 0x0800
    case .android: 0x1000
    case .macos: 0x2000
    case .ios: 0x4000
    case .webos: 0x8000
    }
  }
}

private struct KeyboardError: Error, CustomStringConvertible {
  let description: String

  init(_ message: String) { description = message }
}

private enum Command {
  case findMultiplatform
  case info(UInt8)
  case descriptor(UInt8, index: UInt8)
  case setCurrentHost(UInt8, platform: UInt8)

  var fields: (feature: UInt8, function: UInt8, first: UInt8, second: UInt8) {
    switch self {
    case .findMultiplatform: (0, 0, 0x45, 0x31)  // Root.GetFeature(0x4531)
    case .info(let feature): (feature, 0, 0, 0)
    case .descriptor(let feature, let index): (feature, 1, index, 0)
    case .setCurrentHost(let feature, let platform): (feature, 3, 0xff, platform)
    }
  }
}

private struct PlatformInfo {
  let writable: Bool
  let descriptorCount: UInt8
  let current: UInt8

  init(_ payload: Span<UInt8>) {
    writable = payload[0] & 0x02 != 0
    descriptorCount = payload[2]
    current = payload[6]
  }
}

private struct PlatformDescriptor: CustomStringConvertible {
  let id: UInt8
  let flags: UInt16

  init(_ payload: Span<UInt8>) {
    id = payload[0]
    flags = UInt16(bigEndian: payload.bytes.load(fromByteOffset: 2, as: UInt16.self))
  }

  func supports(_ os: HostOS) -> Bool { flags & os.mask != 0 }

  var description: String {
    let names = HostOS.allCases.lazy.filter(supports).map(\.rawValue).joined(separator: "/")
    return "\(id):" + (names.isEmpty ? String(format: "0x%x", flags) : names)
  }
}

private struct Keyboard {
  let device: HIDDevice

  // Only accept HID++ long replies matching the feature, function and software ID
  private func request<T>(_ operation: Command, decode: @escaping (Span<UInt8>) throws -> T) throws
    -> T
  {
    let fields = operation.fields
    let feature = fields.feature
    let softwareID: UInt8 = 0x0b
    let command = (fields.function << 4) | softwareID
    let size = 20
    let reportID: UInt8 = 0x11
    let deviceID: UInt8 = 0xff
    let errorFeature: UInt8 = 0xff
    let response: T? = try device.request(until: .now() + .seconds(4)) {
      try device.write(size: size) { frame in
        frame[0] = reportID
        frame[1] = deviceID
        frame[2] = feature
        frame[3] = command
        frame[4] = fields.first
        frame[5] = fields.second
      }
    } matching: { reply in
      guard reply.count == size, reply[0] == reportID, reply[1] == deviceID || reply[1] == 0
      else { return nil }
      if reply[2] == errorFeature && reply[3] == feature && reply[4] == command {
        throw KeyboardError(
          String(
            format: "HID++ feature request 0x%02x%02x failed with error 0x%02x", feature, command,
            reply[5]))
      }
      guard reply[2] == feature, reply[3] == command else { return nil }
      return try decode(reply.extracting(4...))
    }
    guard let response else {
      throw KeyboardError(
        String(format: "timed out waiting for HID++ request 0x%02x%02x", feature, command))
    }
    return response
  }

  func configure(platform: UInt8?, os: HostOS?) throws {
    let feature = try request(.findMultiplatform) { $0[0] }
    guard feature != 0 else { return report("MULTIPLATFORM feature is not available") }
    let info = try request(.info(feature), decode: PlatformInfo.init)
    guard info.writable else { return report("keyboard reports MULTIPLATFORM as read-only") }
    let descriptors = try (0..<info.descriptorCount).map { index in
      try request(.descriptor(feature, index: index), decode: PlatformDescriptor.init)
    }
    let desired = platform ?? os.flatMap { os in descriptors.first { $0.supports(os) }?.id }
    guard let desired else {
      guard let os else { throw ValidationError("Either --platform or --os is required.") }
      throw KeyboardError("keyboard does not advertise an OS platform for \(os.rawValue)")
    }
    let summary = descriptors.lazy.map(\.description).joined(separator: ", ")
    report("current=\(info.current) desired=\(desired) descriptors=[\(summary)]")
    guard info.current != desired else { return report("already configured") }
    try request(.setCurrentHost(feature, platform: desired)) { _ in () }
    try request(.info(feature)) { payload in
      guard PlatformInfo(payload).current == desired else {
        let bytes = payload.withUnsafeBufferPointer { buffer in
          buffer.lazy.map { String(format: "%02x", $0) }.joined()
        }
        throw KeyboardError("MULTIPLATFORM write did not stick: " + bytes)
      }
    }
    report("updated current host platform")
  }
}

@main
private struct Logitech: ParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "dotfiles-logitech", abstract: "Set a Logitech keyboard's MULTIPLATFORM host mode."
  )

  @Option(name: .customLong("vendor-id"), help: "USB vendor ID.", transform: integer)
  var vendor: UInt16 = 0x046d
  @Option(name: .customLong("product-id"), help: "USB product ID.", transform: integer)
  var product: UInt16
  @Option(help: "Match this product name exactly.") var productName = ""
  @Option(help: "Select a platform number instead of matching an OS.", transform: integer)
  var platform: UInt8?
  @Option(help: "Select the first advertised platform for this OS.") var os: HostOS?
  @Flag(help: "Fail if no matching device is connected.") var strict = false

  func run() throws {
    let devices = HIDInterface.matching(vendor: vendor, product: product, name: productName)
    // Prefer HID++, vendor, generic desktop and consumer interfaces, in order
    let pages = [0xff43, 0xff0c, Int(kHIDPage_GenericDesktop), Int(kHIDPage_Consumer)]
    func rank(_ interface: HIDInterface) -> Int {
      pages.firstIndex(of: interface.usagePage) ?? pages.count
    }
    guard let best = devices.min(by: { rank($0) < rank($1) }) else {
      report(String(format: "no matching Logitech device 0x%04x is connected", product))
      if strict { throw ExitCode.failure }
      return
    }
    try Keyboard(device: HIDDevice(best)).configure(platform: platform, os: os)
  }
}
