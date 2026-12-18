import AppKit
import CoreAudio
import IOKit.hidsystem

private func audioProperty<T>(
  _ selector: AudioObjectPropertySelector, of object: AudioObjectID, into value: inout T
) -> Bool {
  var address = AudioObjectPropertyAddress(
    mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
    mElement: kAudioObjectPropertyElementMain)
  var size = UInt32(MemoryLayout<T>.size)
  return withUnsafeMutablePointer(to: &value) {
    AudioObjectGetPropertyData(object, &address, 0, nil, &size, $0) == noErr
  }
}

private func headsetIsOutput() -> Bool {
  var device = AudioDeviceID()
  var uid: Unmanaged<CFString>?
  guard
    audioProperty(
      kAudioHardwarePropertyDefaultOutputDevice, of: AudioObjectID(kAudioObjectSystemObject),
      into: &device),
    audioProperty(kAudioDevicePropertyDeviceUID, of: device, into: &uid),
    let identifier = uid?.takeRetainedValue()
  else { return false }
  return (identifier as String).hasPrefix(
    "AppleUSBAudioEngine:SteelSeries:Arctis Nova Pro Wireless:")
}

// Re-enumerate on each press and require exactly one matching interface
private func openHeadset() -> OpaquePointer? {
  guard let devices = hid_enumerate(0x1038, 0x225d) else { return nil }
  defer { hid_free_enumeration(devices) }
  var matches = sequence(first: devices, next: \.pointee.next)
    .lazy.filter { $0.pointee.usage_page == 0xffc0 }
    .makeIterator()
  guard let path = matches.next()?.pointee.path, matches.next() == nil else { return nil }
  return hid_open_path(path)
}

private struct Headset {
  let device: OpaquePointer
  private static let reportSize = 64
  private static let reportID: UInt8 = 6

  private func send(_ command: UInt8, brightness: UInt8 = 0, attenuation: UInt8 = 0) -> Bool {
    withUnsafeTemporaryAllocation(of: UInt8.self, capacity: Self.reportSize) { packet in
      packet.initialize(repeating: 0)
      packet[0] = Self.reportID
      packet[1] = command
      packet[2] = brightness
      packet[3] = attenuation
      return hid_write(device, packet.baseAddress, packet.count) == packet.count
    }
  }

  private func read(_ command: UInt8) -> UInt8? {
    // Draining stale input and waiting for the matching reply share a deadline
    let deadline = SuspendingClock.now + .milliseconds(150)
    return withUnsafeTemporaryAllocation(of: UInt8.self, capacity: Self.reportSize) { reply in
      var count: Int32
      repeat {
        guard .now < deadline else { return nil }
        count = hid_read_timeout(device, reply.baseAddress, reply.count, 0)
      } while count > 0
      guard count == 0, send(command) else { return nil }

      while true {
        let remaining = deadline - .now
        guard remaining > .zero else { return nil }
        let timeout = Int32((remaining / .milliseconds(1)).rounded(.up))
        count = hid_read_timeout(device, reply.baseAddress, reply.count, timeout)
        guard count > 0, .now < deadline else { return nil }
        if count >= 4, reply[0] == Self.reportID, reply[1] == command { return reply[3] }
      }
    }
  }

  func adjust(by delta: Int) {
    // The station reports attenuation, so zero is loudest
    let maxAttenuation: UInt8 = 56
    guard let current = read(0x20), current <= maxAttenuation else { return }
    let next = min(maxAttenuation, UInt8(clamping: Int(current) + delta))
    guard current != next, send(0x21, attenuation: next) else { return }
    // Wake the OLED without changing the configured brightness or timer
    if let level = read(0x80), (1...10).contains(level) { _ = send(0x85, brightness: level) }
  }
}

private func volumeDelta(for event: CGEvent) -> Int? {
  guard let key = NSEvent(cgEvent: event), key.type == .systemDefined,
    key.subtype.rawValue == NX_SUBTYPE_AUX_CONTROL_BUTTONS,
    key.data1 >> 8 & 0xff == NX_KEYDOWN
  else { return nil }
  switch key.data1 >> 16 {
  case Int(NX_KEYTYPE_SOUND_UP): return -2
  case Int(NX_KEYTYPE_SOUND_DOWN): return 2
  default: return nil
  }
}

// Keep HID waits off the event tap and serialize read-modify-write operations
private let volume = DispatchQueue(label: "dev.4evy.arctis-volume-keys")
private var tap: CFMachPort?
private func handle(
  _ proxy: CGEventTapProxy, _ type: CGEventType, _ event: CGEvent,
  _ context: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
  if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput, let tap {
    CGEvent.tapEnable(tap: tap, enable: true)
  } else if let delta = volumeDelta(for: event) {
    volume.async {
      guard headsetIsOutput(), let device = openHeadset() else { return }
      defer { hid_close(device) }
      Headset(device: device).adjust(by: delta)
    }
  }
  return Unmanaged.passUnretained(event)
}

guard hid_init() == 0 else { fatalError("Could not initialize hidapi") }
hid_darwin_set_open_exclusive(0)
tap = CGEvent.tapCreate(
  tap: .cgSessionEventTap, place: .headInsertEventTap, options: .listenOnly,
  eventsOfInterest: NSEvent.EventTypeMask.systemDefined.rawValue,
  callback: handle, userInfo: nil)
guard let tap, let source = CFMachPortCreateRunLoopSource(nil, tap, 0) else {
  fatalError("Could not create volume key event tap")
}
CFRunLoopAddSource(CFRunLoopGetCurrent(), source, .defaultMode)
CFRunLoopRun()
