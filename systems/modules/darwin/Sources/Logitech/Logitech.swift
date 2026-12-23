import ArgumentParser
import Foundation
import HID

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

private struct Keyboard {
  let device: HIDDevice

  // Only accept HID++ long replies matching the feature, function and software ID
  func request(_ feature: UInt8, _ function: UInt8, _ a: UInt8 = 0, _ b: UInt8 = 0) throws
    -> ArraySlice<UInt8>
  {
    let command = (function << 4) | 0x0b
    let size = 20
    let reportID: UInt8 = 0x11
    let response: ArraySlice<UInt8>? = try device.request(until: .now() + .seconds(4)) {
      try device.write(size: size) { frame in
        frame[0] = reportID
        frame[1] = 0xff
        frame[2] = feature
        frame[3] = command
        frame[4] = a
        frame[5] = b
      }
    } matching: { reply in
      guard reply.count == size, reply[0] == reportID, reply[1] == 0xff || reply[1] == 0
      else { return nil }
      if reply[2] == 0xff && reply[3] == feature && reply[4] == command {
        throw KeyboardError(
          String(
            format: "HID++ feature request 0x%02x%02x failed with error 0x%02x", feature, command,
            reply[5]))
      }
      guard reply[2] == feature, reply[3] == command else { return nil }
      return reply.withUnsafeBufferPointer { Array($0)[4...] }
    }
    if let response { return response }
    throw KeyboardError(
      String(format: "timed out waiting for HID++ request 0x%02x%02x", feature, command))
  }

  func configure(platform: UInt8?, os: HostOS?) throws {
    let index = try request(0, 0, 0x45, 0x31).first!  // Root.GetFeature(MULTIPLATFORM)
    guard index != 0 else { return report("MULTIPLATFORM feature is not available") }
    let info = try request(index, 0)
    guard info[4] & 0x02 != 0 else { return report("keyboard reports MULTIPLATFORM as read-only") }
    let current = info[10]
    var desired = platform
    var descriptors: [String] = []
    for i in 0..<info[6] {
      let descriptor = try request(index, 1, i)
      let flags = UInt16(descriptor[6]) << 8 | UInt16(descriptor[7])
      let systems = HostOS.allCases.filter { flags & $0.mask != 0 }
      if desired == nil, let os, systems.contains(os) { desired = descriptor[4] }
      let names =
        systems.isEmpty
        ? String(format: "0x%x", flags) : systems.map(\.rawValue).joined(separator: "/")
      descriptors.append("\(descriptor[4]):\(names)")
    }
    guard let desired else {
      guard let os else { throw ValidationError("Either --platform or --os is required.") }
      throw KeyboardError("keyboard does not advertise an OS platform for \(os.rawValue)")
    }
    report(
      "current=\(current) desired=\(desired) descriptors=[\(descriptors.joined(separator: ", "))]")
    guard current != desired else { return report("already configured") }
    _ = try request(index, 3, 0xff, desired)  // Current host only
    let updated = try request(index, 0)
    guard updated[10] == desired else {
      throw KeyboardError(
        "MULTIPLATFORM write did not stick: " + updated.map { String(format: "%02x", $0) }.joined())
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
    let pages = [0xff43, 0xff0c, 0x0001, 0x000c]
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
