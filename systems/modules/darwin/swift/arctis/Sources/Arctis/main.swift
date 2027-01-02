import AudioToolbox
import CAAudioHardware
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

private let volume = PropertyAddress(
  PropertySelector(kAudioHardwareServiceDeviceProperty_VirtualMainVolume), scope: .output)
private let mute = PropertyAddress(PropertySelector(kAudioDevicePropertyMute), scope: .output)

private func scalar(_ attenuation: UInt8) -> Float32 {
  Float32(maxAttenuation - attenuation) / Float32(maxAttenuation)
}

@MainActor
private struct Connection {
  let proxyID: AudioObjectID
  let headset: Headset
  let volumeObservation: PropertyObservation
  var lastAttenuation: UInt8

  mutating func synchronize(poll: Bool) throws {
    let level: Float32 = try AudioObject.getPropertyData(objectID: proxyID, property: volume)
    let requested = UInt8((Float32(maxAttenuation) * (1 - level)).rounded())
    if requested != lastAttenuation {
      try headset.setAttenuation(requested)
      lastAttenuation = requested
      return
    }
    guard poll else { return }
    let actual = try headset.attenuation()
    guard actual != lastAttenuation else { return }
    try AudioObject.setPropertyData(objectID: proxyID, property: volume, value: scalar(actual))
    lastAttenuation = actual
  }
}

@MainActor
private final class VolumeSync {
  private let system = AudioHardwareSystem.shared
  private var connection: Connection?
  private var systemObservations: [PropertyObservation] = []
  private lazy var changed: AudioObject.PropertyChangeNotificationBlock = { [weak self] _ in
    MainActor.assumeIsolated { self?.synchronize() }
  }

  func start() throws {
    systemObservations = try [
      kAudioHardwarePropertyDefaultOutputDevice, kAudioHardwarePropertyDevices,
      kAudioHardwarePropertyServiceRestarted,
    ].map { selector in
      try PropertyObservation(
        objectID: system.id, property: PropertyAddress(selector), queue: .main, perform: changed)
    }
    // The station doesn't publish wheel changes through Core Audio
    let timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [self] _ in
      MainActor.assumeIsolated { synchronize(poll: true) }
    }
    timer.tolerance = 0.1
    synchronize()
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
    try AudioObject.setPropertyData(objectID: bridge.id, property: volume, value: scalar(current))
    let muted: UInt32 = try AudioObject.getPropertyData(objectID: physical.id, property: mute)
    if muted != 0 {
      try AudioObject.setPropertyData(objectID: bridge.id, property: mute, value: muted)
      try AudioObject.setPropertyData(objectID: physical.id, property: mute, value: UInt32(0))
    }
    let observation = try PropertyObservation(
      objectID: bridge.id, property: volume, queue: .main, perform: changed)
    connection = Connection(
      proxyID: bridge.id, headset: station, volumeObservation: observation, lastAttenuation: current)
    if output.id != bridge.id { try system.setDefaultOutputDevice(bridge) }
  }

  func synchronize(poll: Bool = false) {
    do {
      guard let output = try system.defaultOutputDevice else {
        connection = nil
        return
      }
      guard connection?.proxyID == output.id else {
        connection = nil
        try connect(output)
        return
      }
      try connection?.synchronize(poll: poll)
    } catch {
      NSLog("Arctis volume sync: \(error)")
      connection = nil
    }
  }
}

private let sync = VolumeSync()
try sync.start()
RunLoop.main.run()
