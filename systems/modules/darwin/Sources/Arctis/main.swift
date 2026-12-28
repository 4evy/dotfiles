import AudioToolbox
import CoreAudio
import Foundation
import HID

private let proxyUID = "dev.4evy.ArctisOutput"
private let headsetPrefix = "AppleUSBAudioEngine:SteelSeries:Arctis Nova Pro Wireless:"
private let maxAttenuation: UInt8 = 56

private enum HeadsetError: Error {
  case missingOrAmbiguousInterface
  case invalidVolumeReply
}

private struct Headset {
  private enum Command: UInt8 {
    case getAttenuation = 0x20
    case setAttenuation = 0x21
    case getBrightness = 0x80
    case setBrightness = 0x85
  }

  private let device: HIDDevice
  private static let reportID: UInt8 = 6
  private static let reportSize = 64
  private static let controlPage = 0xffc0
  private static let brightnessLevels: ClosedRange<UInt8> = 1...10

  init() throws {
    let interfaces = HIDInterface.matching(vendor: 0x1038, product: 0x225d)
    var matches = interfaces.lazy.filter { $0.usagePage == Self.controlPage }.makeIterator()
    guard let interface = matches.next(), matches.next() == nil
    else { throw HeadsetError.missingOrAmbiguousInterface }
    device = try HIDDevice(interface)
  }

  private func send(_ command: Command, brightness: UInt8 = 0, attenuation: UInt8 = 0) throws {
    try device.write(size: Self.reportSize) { packet in
      packet[0] = Self.reportID
      packet[1] = command.rawValue
      packet[2] = brightness
      packet[3] = attenuation
    }
  }

  private func read(_ command: Command) throws -> UInt8? {
    // Draining stale input and waiting for the matching reply share a deadline
    let deadline = DispatchTime.now() + .milliseconds(150)
    return try device.request(until: deadline) {
      if .now() < deadline { try send(command) }
    } matching: { reply in
      guard reply.count >= 4, reply[0] == Self.reportID, reply[1] == command.rawValue else {
        return nil
      }
      return reply[3]
    }
  }

  func attenuation() throws -> UInt8 {
    guard let value = try read(.getAttenuation), value <= maxAttenuation
    else { throw HeadsetError.invalidVolumeReply }
    return value
  }

  func setAttenuation(_ value: UInt8) throws {
    try send(.setAttenuation, attenuation: value)
    guard try attenuation() == value else { throw HeadsetError.invalidVolumeReply }
    // Wake the OLED without changing the configured brightness or timer
    guard let level = try read(.getBrightness), Self.brightnessLevels.contains(level) else { return }
    try send(.setBrightness, brightness: level)
  }
}

private func check(_ status: OSStatus) throws {
  guard status == noErr else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
}

private struct OutputProperty<Value: BitwiseCopyable & AdditiveArithmetic> {
  let address: AudioObjectPropertyAddress

  init(_ selector: AudioObjectPropertySelector) {
    address = AudioObjectPropertyAddress(
      mSelector: selector, mScope: kAudioObjectPropertyScopeOutput,
      mElement: kAudioObjectPropertyElementMain)
  }

  func read(from device: AudioHardwareDevice) throws -> Value {
    var address = address
    var size = UInt32(MemoryLayout<Value>.size)
    var value = Value.zero
    try check(AudioObjectGetPropertyData(device.id, &address, 0, nil, &size, &value))
    return value
  }

  func write(_ value: Value, to device: AudioHardwareDevice) throws {
    var address = address
    var value = value
    let size = UInt32(MemoryLayout<Value>.size)
    try check(AudioObjectSetPropertyData(device.id, &address, 0, nil, size, &value))
  }
}

private let volume = OutputProperty<Float32>(kAudioHardwareServiceDeviceProperty_VirtualMainVolume)
private let mute = OutputProperty<UInt32>(kAudioDevicePropertyMute)

private func scalar(_ attenuation: UInt8) -> Float32 {
  Float32(maxAttenuation - attenuation) / Float32(maxAttenuation)
}

@MainActor
private struct Connection {
  let proxy: AudioHardwareDevice
  let headset: Headset
  var lastAttenuation: UInt8

  mutating func synchronize(poll: Bool) throws {
    let level = try volume.read(from: proxy)
    let requested = UInt8((Float32(maxAttenuation) * (1 - level)).rounded())
    if requested != lastAttenuation {
      try headset.setAttenuation(requested)
      lastAttenuation = requested
      return
    }
    guard poll else { return }
    let actual = try headset.attenuation()
    guard actual != lastAttenuation else { return }
    try volume.write(scalar(actual), to: proxy)
    lastAttenuation = actual
  }
}

@MainActor
private final class VolumeSync {
  private let system = AudioHardwareSystem.shared
  private var connection: Connection?
  private var volumeAddress = volume.address
  private lazy var changed: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
    MainActor.assumeIsolated { self?.synchronize() }
  }

  func start() throws {
    for selector in [
      kAudioHardwarePropertyDefaultOutputDevice, kAudioHardwarePropertyDevices,
      kAudioHardwarePropertyServiceRestarted,
    ] {
      var address = AudioObjectPropertyAddress(
        mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain)
      try check(AudioObjectAddPropertyListenerBlock(system.id, &address, .main, changed))
    }
    // The station doesn't publish wheel changes through Core Audio
    let timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [self] _ in
      MainActor.assumeIsolated { synchronize(poll: true) }
    }
    timer.tolerance = 0.1
    synchronize()
  }

  private func disconnect() {
    guard let connection else { return }
    AudioObjectRemovePropertyListenerBlock(connection.proxy.id, &volumeAddress, .main, changed)
    self.connection = nil
  }

  private func connect(_ output: AudioHardwareDevice) throws {
    let uid = try output.uid
    guard uid == proxyUID || uid.hasPrefix(headsetPrefix) else { return }
    let devices = try system.devices
    guard let bridge = devices.first(where: { (try? $0.uid) == proxyUID }),
      try !bridge.isHidden,
      let physical = devices.first(where: {
        (try? $0.uid.hasPrefix(headsetPrefix)) == true && (try? $0.canBeDefaultOutputDevice) == true
      })
    else { return }

    // Seed from hardware, never from a saved or freshly created HAL level
    let station = try Headset()
    let current = try station.attenuation()
    guard try system.defaultOutputDevice?.id == output.id else { return }
    try volume.write(scalar(current), to: bridge)
    let muted = try mute.read(from: physical)
    if muted != 0 {
      try mute.write(muted, to: bridge)
      try mute.write(0, to: physical)
    }
    try check(AudioObjectAddPropertyListenerBlock(bridge.id, &volumeAddress, .main, changed))
    connection = Connection(proxy: bridge, headset: station, lastAttenuation: current)
    if output.id != bridge.id { try system.setDefaultOutputDevice(bridge) }
  }

  func synchronize(poll: Bool = false) {
    do {
      guard let output = try system.defaultOutputDevice else {
        disconnect()
        return
      }
      guard connection?.proxy.id == output.id else {
        disconnect()
        try connect(output)
        return
      }
      try connection?.synchronize(poll: poll)
    } catch {
      NSLog("Arctis volume sync: \(error)")
      disconnect()
    }
  }
}

private let sync = VolumeSync()
try sync.start()
RunLoop.main.run()
