import AppKit

extension CGSize {
  fileprivate func matches(_ other: CGSize) -> Bool {
    abs(width - other.width) <= 1 && abs(height - other.height) <= 1
  }
}

extension CGRect {
  fileprivate func matches(_ other: CGRect) -> Bool {
    abs(minX - other.minX) <= 1 && abs(minY - other.minY) <= 1 && size.matches(other.size)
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
    let app = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(app, 1)
    guard let value = app.attribute(kAXFocusedWindowAttribute),
      CFGetTypeID(value) == AXUIElementGetTypeID()
    else { return nil }
    let window = value as! AXUIElement
    AXUIElementSetMessagingTimeout(window, 1)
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

  fileprivate func apply(_ target: CGRect, from current: CGRect) -> CGRect? {
    var target = target
    let resize = !current.size.matches(target.size)
    guard let position = AXValueCreate(.cgPoint, &target.origin),
      let size = AXValueCreate(.cgSize, &target.size)
    else { return nil }
    func setSize() -> Bool {
      !resize || AXUIElementSetAttributeValue(self, kAXSizeAttribute as CFString, size) == .success
    }
    // Apps can constrain size based on position and vice versa
    for attempt in 0...1 {
      guard setSize(),
        AXUIElementSetAttributeValue(self, kAXPositionAttribute as CFString, position) == .success,
        setSize(), let actual = frame
      else { return nil }
      if attempt == 1 || actual.matches(target) { return actual }
    }
    return nil
  }
}

private struct Request {
  let layout: Layout
  let pid: pid_t
  let displays: [Display]
  let time = ContinuousClock.now
}

private struct Cycle {
  let window: AXUIElement
  let layout: Layout
  let time: ContinuousClock.Instant
  let frame: CGRect
  let step: Int

  static func apply(_ request: Request, after previous: Cycle?) -> Cycle? {
    guard request.time.duration(to: .now) < .seconds(2),
      let window = AXUIElement.focusedWindow(pid: request.pid), let current = window.frame,
      let display = request.displays.max(by: { $0.score(for: current) < $1.score(for: current) })
    else { return nil }
    let step =
      if let previous, previous.layout == request.layout, CFEqual(previous.window, window),
        previous.time.duration(to: request.time) <= .milliseconds(900),
        previous.frame.matches(current)
      {
        previous.step + 1
      } else {
        0
      }
    let target = request.layout.frame(step: step, in: display.workArea, current: current)
    guard let actual = window.apply(target, from: current) else { return nil }
    return Cycle(
      window: window, layout: request.layout, time: request.time, frame: actual, step: step)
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
