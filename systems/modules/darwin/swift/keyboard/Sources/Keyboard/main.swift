import AppKit
import IOKit.hidsystem
import SessionTap

private func pressMediaKey(_ key: Int32) {
  // Auxiliary events pack the key in the high word and state in the next byte
  let keyCode = Int(key) << UInt16.bitWidth
  for state in [NX_KEYDOWN, NX_KEYUP] {
    let flags = Int(state) << UInt8.bitWidth
    NSEvent.otherEvent(
      with: .systemDefined, location: .zero, modifierFlags: .init(rawValue: UInt(flags)),
      timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0, context: nil,
      subtype: Int16(NX_SUBTYPE_AUX_CONTROL_BUTTONS), data1: keyCode | flags, data2: -1
    )?.cgEvent?.post(tap: .cghidEventTap)
  }
}

@MainActor private final class VolumeButton {
  private static let repeatInterval: Duration = .milliseconds(200)
  private static let muteDelay: Duration = .seconds(1)
  private let key: Int32
  private var hold: Task<Void, Never>?
  private var lastTap: ContinuousClock.Instant?

  init(_ key: Int32) { self.key = key }

  func down() {
    cancel()
    if let lastTap, lastTap.duration(to: .now) < Self.repeatInterval {
      tap()
      return
    }
    hold = Task {
      do { try await Task.sleep(for: Self.muteDelay) } catch { return }
      hold = nil
      pressMediaKey(NX_KEYTYPE_MUTE)
    }
  }

  func up() {
    guard hold != nil else { return }
    cancel()
    tap()
  }

  private func tap() {
    lastTap = .now
    pressMediaKey(key)
  }

  func cancel() {
    hold?.cancel()
    hold = nil
  }
}

private let volumeButtons: [Int64: VolumeButton] = [
  3: VolumeButton(NX_KEYTYPE_SOUND_DOWN),  // Back
  4: VolumeButton(NX_KEYTYPE_SOUND_UP),  // Forward
]
private let hyper: CGEventFlags = [.maskCommand, .maskControl, .maskAlternate, .maskShift]
private var suppressed: Set<Int64> = []

@MainActor private func reset() {
  for button in volumeButtons.values { button.cancel() }
  suppressed.removeAll()
}

@MainActor private func consume(_ type: CGEventType, _ event: CGEvent) -> Bool {
  switch type {
  case .otherMouseDown, .otherMouseUp:
    let number = event.getIntegerValueField(.mouseEventButtonNumber)
    guard let button = volumeButtons[number] else { return false }
    if type == .otherMouseDown { button.down() } else { button.up() }
    return true
  case .keyUp:
    // Hyper can be released before its shortcut key
    return suppressed.remove(event.getIntegerValueField(.keyboardEventKeycode)) != nil
  case .keyDown:
    let code = event.getIntegerValueField(.keyboardEventKeycode)
    if event.getIntegerValueField(.keyboardEventAutorepeat) != 0 {
      return suppressed.contains(code)
    }
    guard event.flags.contains(hyper), let layout = Layout(key: code) else { return false }
    suppressed.insert(code)
    Windows.submit(layout)
    return true
  default: return false
  }
}

runSessionTap(
  events: [.keyDown, .keyUp, .otherMouseDown, .otherMouseUp], reset: reset, consume: consume)
