import AppKit
import CoreAudio
import HID
import IOKit.hidsystem

private func headsetIsOutput() -> Bool {
  guard let uid = try? AudioHardwareSystem.shared.defaultOutputDevice?.uid else { return false }
  return uid.hasPrefix("AppleUSBAudioEngine:SteelSeries:Arctis Nova Pro Wireless:")
}

// Re-enumerate on each press and require exactly one matching interface
private func openHeadset() -> HIDDevice? {
  let interfaces = HIDInterface.matching(vendor: 0x1038, product: 0x225d)
  var matches = interfaces.lazy.filter { $0.usagePage == 0xffc0 }.makeIterator()
  guard let interface = matches.next(), matches.next() == nil else { return nil }
  return try? HIDDevice(interface)
}

private struct Headset {
  let device: HIDDevice
  private static let reportID: UInt8 = 6

  private func send(_ command: UInt8, brightness: UInt8 = 0, attenuation: UInt8 = 0) throws {
    try device.write(size: 64) { packet in
      packet[0] = Self.reportID
      packet[1] = command
      packet[2] = brightness
      packet[3] = attenuation
    }
  }

  private func read(_ command: UInt8) throws -> UInt8? {
    // Draining stale input and waiting for the matching reply share a deadline
    let deadline = DispatchTime.now() + .milliseconds(150)
    return try device.request(until: deadline) {
      if .now() < deadline { try send(command) }
    } matching: { reply in
      guard reply.count >= 4, reply[0] == Self.reportID, reply[1] == command else { return nil }
      return reply[3]
    }
  }

  func adjust(by delta: Int) throws {
    // The station reports attenuation, so zero is loudest
    let maxAttenuation: UInt8 = 56
    guard let current = try read(0x20), current <= maxAttenuation else { return }
    let next = min(maxAttenuation, UInt8(clamping: Int(current) + delta))
    let actual: UInt8
    if current == next {
      actual = current
    } else {
      try send(0x21, attenuation: next)
      guard let reported = try read(0x20), reported <= maxAttenuation else { return }
      actual = reported
    }
    let level = Double(maxAttenuation - actual) / Double(maxAttenuation)
    DispatchQueue.main.async { VolumeBanner.shared?.show(level) }
    guard current != next else { return }
    // Wake the OLED without changing the configured brightness or timer
    if let level = try read(0x80), (1...10).contains(level) {
      try send(0x85, brightness: level)
    }
  }
}

private func volumeDelta(for key: NSEvent) -> Int? {
  guard key.type == .systemDefined, key.subtype.rawValue == NX_SUBTYPE_AUX_CONTROL_BUTTONS
  else { return nil }
  switch key.data1 >> 16 {
  case Int(NX_KEYTYPE_SOUND_UP): return -2
  case Int(NX_KEYTYPE_SOUND_DOWN): return 2
  default: return nil
  }
}

// Keep HID waits off the event tap and serialize read-modify-write operations
private let volume = DispatchQueue(label: "dev.4evy.arctis-volume-keys")
private func handle(
  _ proxy: CGEventTapProxy, _ type: CGEventType, _ event: CGEvent,
  _ context: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
  if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
    MainActor.assumeIsolated { CGEvent.tapEnable(tap: tap, enable: true) }
  } else if let key = NSEvent(cgEvent: event), let delta = volumeDelta(for: key),
    headsetIsOutput()
  {
    if key.data1 >> 8 & 0xff == NX_KEYDOWN {
      volume.async {
        guard let device = openHeadset() else { return }
        try? Headset(device: device).adjust(by: delta)
      }
    }
    // Don't let Control Center also show its disabled USB volume slider
    return nil
  }
  return Unmanaged.passUnretained(event)
}

private let tap: CFMachPort = {
  guard
    let tap = CGEvent.tapCreate(
      tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
      eventsOfInterest: NSEvent.EventTypeMask.systemDefined.rawValue,
      callback: handle, userInfo: nil)
  else { fatalError("Could not create volume key event tap") }
  return tap
}()
guard let source = CFMachPortCreateRunLoopSource(nil, tap, 0) else {
  fatalError("Could not schedule volume key event tap")
}
let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
CFRunLoopAddSource(CFRunLoopGetCurrent(), source, .commonModes)
app.run()
