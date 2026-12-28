import AppKit

@MainActor
package func runSessionTap(
  events: NSEvent.EventTypeMask, reset: @escaping @MainActor () -> Void = {},
  consume: @escaping @MainActor (CGEventType, CGEvent) -> Bool
) {
  let app = NSApplication.shared
  app.setActivationPolicy(.prohibited)
  let agent = InputAgent(events: events, reset: reset, consume: consume)
  app.delegate = agent
  withExtendedLifetime(agent) { app.run() }
}

@MainActor
private final class InputAgent: NSObject, NSApplicationDelegate {
  private let events: NSEvent.EventTypeMask
  private let reset: @MainActor () -> Void
  private let consume: @MainActor (CGEventType, CGEvent) -> Bool
  private var recovering = false

  init(
    events: NSEvent.EventTypeMask, reset: @escaping @MainActor () -> Void,
    consume: @escaping @MainActor (CGEventType, CGEvent) -> Bool
  ) {
    self.events = events
    self.reset = reset
    self.consume = consume
  }

  private lazy var tap: CFMachPort = {
    guard
      let port = CGEvent.tapCreate(
        tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
        eventsOfInterest: events.rawValue,
        callback: { _, type, event, context in
          let agent = Unmanaged<InputAgent>.fromOpaque(context!).takeUnretainedValue()
          // The tap runs synchronously on the main run loop
          nonisolated(unsafe) let event = event
          let consumed = MainActor.assumeIsolated { agent.handle(type, event) }
          return consumed ? nil : Unmanaged.passUnretained(event)
        }, userInfo: Unmanaged.passUnretained(self).toOpaque())
    else {
      NSLog("Cannot create session event tap; check input permissions")
      exit(EXIT_FAILURE)
    }
    return port
  }()

  // Don't start intercepting input while AppKit is still launching at login
  func applicationDidFinishLaunching(_ notification: Notification) {
    guard let source = CFMachPortCreateRunLoopSource(nil, tap, 0) else {
      fatalError("Could not schedule session event tap")
    }
    CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
    CGEvent.tapEnable(tap: tap, enable: true)

    let timer = Timer(timeInterval: 2, repeats: true) { [self] _ in
      MainActor.assumeIsolated { checkTap() }
    }
    timer.tolerance = 0.5
    RunLoop.main.add(timer, forMode: .common)
  }

  // WindowServer can stop forwarding events after a permission recheck
  // without invalidating the local port or sending a disabled callback
  private func hasEnabledTap() -> Bool? {
    var count: UInt32 = 0
    guard CGGetEventTapList(0, nil, &count) == .success else { return nil }
    return withUnsafeTemporaryAllocation(of: CGEventTapInformation.self, capacity: Int(count)) { taps in
      var written: UInt32 = 0
      guard CGGetEventTapList(count, taps.baseAddress, &written) == .success, written <= count
      else { return nil }
      let pid = getpid()
      return taps.prefix(Int(written)).contains { $0.tappingProcess == pid && $0.enabled }
    }
  }

  private func checkTap() {
    guard let enabled = hasEnabledTap() else { return }
    if enabled {
      recovering = false
      return
    }
    guard !recovering else {
      NSLog("Session event tap still disabled; asking launchd for a fresh process")
      exit(EXIT_FAILURE)
    }
    recovering = true
    recover()
  }

  private func recover() {
    reset()
    CGEvent.tapEnable(tap: tap, enable: true)
  }

  private func handle(_ type: CGEventType, _ event: CGEvent) -> Bool {
    switch type {
    case .tapDisabledByTimeout, .tapDisabledByUserInput:
      recover()
      return false
    default:
      return consume(type, event)
    }
  }
}
