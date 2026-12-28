import AppKit

private let frameTolerance: CGFloat = 1

extension CGSize {
  fileprivate func matches(_ other: CGSize) -> Bool {
    abs(width - other.width) <= frameTolerance && abs(height - other.height) <= frameTolerance
  }
}

extension CGRect {
  fileprivate func matches(_ other: CGRect) -> Bool {
    abs(minX - other.minX) <= frameTolerance && abs(minY - other.minY) <= frameTolerance
      && size.matches(other.size)
  }
}

extension AXUIElement {
  fileprivate func attribute(_ name: String) -> CFTypeRef? {
    var result: CFTypeRef?
    guard AXUIElementCopyAttributeValue(self, name as CFString, &result) == .success else {
      return nil
    }
    return result
  }

  fileprivate static func focusedWindow(pid: pid_t) -> AXUIElement? {
    let timeout: Float = 1
    let app = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(app, timeout)
    guard let value = app.attribute(kAXFocusedWindowAttribute),
      CFGetTypeID(value) == AXUIElementGetTypeID()
    else { return nil }
    let window = value as! AXUIElement
    AXUIElementSetMessagingTimeout(window, timeout)
    return window
  }

  fileprivate var frame: CGRect? {
    var result = CGRect.zero
    guard let position = attribute(kAXPositionAttribute), let size = attribute(kAXSizeAttribute),
      CFGetTypeID(position) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID(),
      AXValueGetValue(position as! AXValue, .cgPoint, &result.origin),
      AXValueGetValue(size as! AXValue, .cgSize, &result.size)
    else { return nil }
    return result
  }

  fileprivate func apply(_ target: CGRect, from current: CGRect) -> Bool {
    var target = target
    let resize = !current.size.matches(target.size)
    guard let position = AXValueCreate(.cgPoint, &target.origin),
      let size = AXValueCreate(.cgSize, &target.size)
    else { return false }
    func setSize() -> Bool {
      !resize || AXUIElementSetAttributeValue(self, kAXSizeAttribute as CFString, size) == .success
    }
    // Apps can constrain size based on position and vice versa
    func setFrame() -> Bool {
      setSize()
        && AXUIElementSetAttributeValue(self, kAXPositionAttribute as CFString, position) == .success
        && setSize()
    }
    guard setFrame() else { return false }
    if let actual = frame, !actual.matches(target) { return setFrame() }
    return true
  }
}

private struct Request {
  let layout: Layout
  let pid: pid_t
  let displays: [Display]
  let time = ContinuousClock.now
}

private struct Cycle {
  private static let maxRequestAge: Duration = .seconds(2)
  private static let repeatInterval: Duration = .milliseconds(900)

  let window: AXUIElement
  let layout: Layout
  let time: ContinuousClock.Instant
  let step: Int

  static func apply(_ request: Request, after previous: Cycle?) -> Cycle? {
    guard request.time.duration(to: .now) < maxRequestAge,
      let window = AXUIElement.focusedWindow(pid: request.pid), let current = window.frame,
      let display = request.displays.max(by: { $0.score(for: current) < $1.score(for: current) })
    else { return nil }
    // The app can still be animating the last resize, so don't use its frame to track the cycle
    let step =
      if let previous, previous.layout == request.layout, CFEqual(previous.window, window),
        previous.time.duration(to: request.time) <= repeatInterval
      {
        previous.step + 1
      } else {
        0
      }
    let target = request.layout.frame(step: step, in: display.workArea, current: current)
    guard window.apply(target, from: current) else { return nil }
    return Cycle(window: window, layout: request.layout, time: request.time, step: step)
  }
}

@MainActor enum Windows {
  // AX calls can block for an unresponsive app. Never wait on the input tap
  private static let requests: AsyncStream<Request>.Continuation = {
    let (stream, continuation) = AsyncStream<Request>.makeStream(
      bufferingPolicy: .bufferingNewest(16))
    Task.detached(priority: .userInitiated) {
      var cycle: Cycle?
      for await request in stream {
        cycle = Cycle.apply(request, after: cycle)
      }
    }
    return continuation
  }()

  static func submit(_ layout: Layout) {
    guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier else { return }
    requests.yield(Request(layout: layout, pid: pid, displays: Display.current()))
  }
}
