import AppKit
import Carbon.HIToolbox

enum Layout {
  // Kanata's Hyper layer maps all physical backslash variants to one shortcut
  case top, left, bottom, right, almost, maximize

  init?(key: Int64) {
    switch Int(key) {
    case kVK_F13: self = .top
    case kVK_F14: self = .left
    case kVK_F15: self = .bottom
    case kVK_F16: self = .right
    case kVK_F17: self = .almost
    case kVK_F18: self = .maximize
    default: return nil
    }
  }

  private static let fractions: [CGFloat] = [1 / 2, 2 / 3, 1 / 3]
  private static let insetFraction: CGFloat = 0.05

  func frame(step: Int, in area: CGRect, current: CGRect) -> CGRect {
    func slice(from edge: CGRectEdge, along length: CGFloat) -> CGRect {
      let fraction = Self.fractions[step % Self.fractions.count]
      return area.divided(atDistance: length * fraction, from: edge).slice
    }
    switch self {
    case .top: return slice(from: .minYEdge, along: area.height)
    case .left: return slice(from: .minXEdge, along: area.width)
    case .bottom: return slice(from: .maxYEdge, along: area.height)
    case .right: return slice(from: .maxXEdge, along: area.width)
    case .maximize: return area
    case .almost:
      if step.isMultiple(of: 2) {
        return area.insetBy(dx: area.width * Self.insetFraction, dy: area.height * Self.insetFraction)
      }
      let width = min(area.width, current.width)
      let height = min(area.height, current.height)
      return CGRect(
        x: area.midX - width / 2, y: area.midY - height / 2, width: width, height: height)
    }
  }
}

struct Display {
  let frame: CGRect
  let workArea: CGRect

  @MainActor static func current() -> [Display] {
    let screens = NSScreen.screens
    guard let top = screens.first?.frame.maxY else { return [] }
    // Accessibility uses a top-left origin on the primary display
    func flip(_ rect: CGRect) -> CGRect {
      CGRect(x: rect.minX, y: top - rect.maxY, width: rect.width, height: rect.height)
    }
    return screens.map { screen in
      // In the user's session visibleFrame honors menu bar and Dock auto-hide
      let frame = screen.frame
      var area = screen.visibleFrame
      area.size.height = min(area.maxY, frame.maxY - screen.safeAreaInsets.top) - area.minY
      return Display(frame: flip(frame), workArea: flip(area))
    }
  }

  // Prefer greatest overlap, then the nearest display for off-screen windows
  func score(for window: CGRect) -> CGFloat {
    let overlap = frame.intersection(window)
    if !overlap.isEmpty { return overlap.width * overlap.height }
    let dx = max(0, frame.minX - window.midX, window.midX - frame.maxX)
    let dy = max(0, frame.minY - window.midY, window.midY - frame.maxY)
    return -(dx * dx + dy * dy)
  }
}
