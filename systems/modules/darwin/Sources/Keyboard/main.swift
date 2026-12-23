import AppKit
import IOKit.hidsystem

private func pressMediaKey(_ key: Int32) {
  // Enter before the session tap so Arctis can handle the volume keys too
  for state in [NX_KEYDOWN, NX_KEYUP] {
    let flags = Int(state) << 8
    NSEvent.otherEvent(
      with: .systemDefined, location: .zero, modifierFlags: .init(rawValue: UInt(flags)),
      timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0, context: nil,
      subtype: Int16(NX_SUBTYPE_AUX_CONTROL_BUTTONS), data1: Int(key) << 16 | flags, data2: -1
    )?.cgEvent?.post(tap: .cghidEventTap)
  }
}

@MainActor private final class VolumeButton {
  let key: Int32
  private var hold: Task<Void, Never>?
  private var lastTap: ContinuousClock.Instant?

  init(_ key: Int32) { self.key = key }

  func down() {
    cancel()
    if let lastTap, lastTap.duration(to: .now) < .milliseconds(200) {
      tap()
      return
    }
    hold = Task {
      do { try await Task.sleep(for: .seconds(1)) } catch { return }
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

private let back = VolumeButton(NX_KEYTYPE_SOUND_DOWN)
private let forward = VolumeButton(NX_KEYTYPE_SOUND_UP)
private let hyper: CGEventFlags = [.maskCommand, .maskControl, .maskAlternate, .maskShift]
private var suppressed: Set<Int64> = []

@MainActor private func consume(_ type: CGEventType, _ event: CGEvent) -> Bool {
  switch type {
  case .tapDisabledByTimeout, .tapDisabledByUserInput:
    back.cancel()
    forward.cancel()
    suppressed.removeAll()
    CGEvent.tapEnable(tap: tap, enable: true)
    return false
  case .otherMouseDown, .otherMouseUp:
    let button: VolumeButton
    switch event.getIntegerValueField(.mouseEventButtonNumber) {
    case 3: button = back
    case 4: button = forward
    default: return false
    }
    if type == .otherMouseDown { button.down() } else { button.up() }
    return true
  case .keyDown, .keyUp:
    let code = event.getIntegerValueField(.keyboardEventKeycode)
    // Hyper can be released before its shortcut key
    if type == .keyUp { return suppressed.remove(code) != nil }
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

private let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
private let events: NSEvent.EventTypeMask = [.keyDown, .keyUp, .otherMouseDown, .otherMouseUp]
private let tap: CFMachPort = {
  guard
    let tap = CGEvent.tapCreate(
      tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
      eventsOfInterest: events.rawValue,
      callback: { _, type, event, _ in
        let consumed = MainActor.assumeIsolated { consume(type, event) }
        return consumed ? nil : Unmanaged.passUnretained(event)
      }, userInfo: nil)
  else { fatalError("Could not create keyboard event tap") }
  return tap
}()
guard let source = CFMachPortCreateRunLoopSource(nil, tap, 0) else {
  fatalError("Could not schedule keyboard event tap")
}
CFRunLoopAddSource(CFRunLoopGetCurrent(), source, .commonModes)
app.run()
