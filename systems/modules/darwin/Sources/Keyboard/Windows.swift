import AppKit
import AXSwift6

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

extension UIElement {
  fileprivate static func focusedWindow(pid: pid_t) -> UIElement? {
    let timeout: Float = 1
    let app = UIElement(AXUIElementCreateApplication(pid))
    try? app.setMessagingTimeout(timeout)
    guard let window: UIElement = try? app.attribute(.focusedWindow) else { return nil }
    try? window.setMessagingTimeout(timeout)
    return window
  }

  fileprivate var frame: CGRect? {
    guard let position: CGPoint = try? attribute(.position),
      let size: CGSize = try? attribute(.size)
    else { return nil }
    return CGRect(origin: position, size: size)
  }

  fileprivate func apply(_ target: CGRect, from current: CGRect) throws {
    let resize = !current.size.matches(target.size)
    // Apps can constrain size based on position and vice versa
    func setFrame() throws {
      if resize { try setAttribute(.size, value: target.size) }
      try setAttribute(.position, value: target.origin)
      if resize { try setAttribute(.size, value: target.size) }
    }
    try setFrame()
    if let actual = frame, !actual.matches(target) { try setFrame() }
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

  let window: UIElement
  let layout: Layout
  let time: ContinuousClock.Instant
  let step: Int

  static func apply(_ request: Request, after previous: Cycle?) -> Cycle? {
    guard request.time.duration(to: .now) < maxRequestAge,
      let window = UIElement.focusedWindow(pid: request.pid), let current = window.frame,
      let display = request.displays.max(by: { $0.score(for: current) < $1.score(for: current) })
    else { return nil }
    // The app can still be animating the last resize, so don't use its frame to track the cycle
    let step =
      if let previous, previous.layout == request.layout, previous.window == window,
        previous.time.duration(to: request.time) <= repeatInterval
      {
        previous.step + 1
      } else {
        0
      }
    let target = request.layout.frame(step: step, in: display.workArea, current: current)
    guard (try? window.apply(target, from: current)) != nil else { return nil }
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
