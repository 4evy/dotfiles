import AppKit
import SwiftUI

// MenuBarAgent requires com.apple.private.menubar.system-banners. Host the
// same SystemBannerUI volume view locally instead of using the legacy OSD
@MainActor
final class VolumeBanner {
  static let shared = VolumeBanner()

  private let panel = NSPanel(
    contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
    defer: true)
  private let present: (Double) -> Bool
  private let makeView: () -> AnyView?
  private var dismiss: DispatchWorkItem?

  // Swift methods take self in the closure context register. Keep the
  // signatures concrete so Swift doesn't reabstract their arguments
  private struct Create { let call: () -> AnyObject }
  private struct Present { let call: (UnsafeRawPointer, Any.Type, UnsafeRawPointer) -> Bool }
  private struct MakeView<V> { let call: (Int) -> V }

  private init?() {
    guard
      let image = dlopen(
        "/System/Library/PrivateFrameworks/SystemBannerUI.framework/SystemBannerUI", RTLD_NOW)
    else { return nil }
    let prefix = "$s14SystemBannerUI"
    let presenter = prefix + "0aB9PresenterC"
    let banner = presenter + "04makeB4View3forQrSi_tF"
    let volume =
      prefix + "0aB7ContentPA2A06VolumeabD0VRszrlE6volume5value5range11deviceImage11displayName"
      + "27displaysDetailedInformation8duration9isEnabled14onValueChanged0s7EditingU0AESd_SNySdG"
      + "05SwiftC00J0VSgSSSgSbSdSgSbySd_SdtcSgySbcSgtFZ"
    guard let constructor = dlsym(image, presenter + "ACycfC"),
      let presenterType: AnyClass = NSClassFromString("SystemBannerUI.SystemBannerPresenter"),
      let presentMethod = dlsym(image, presenter + "7presentySbxAA0aB7ContentRzlFTj"),
      let makeMethod = dlsym(image, banner + "Tj"),
      let descriptor = dlsym(image, banner + "QOMQ"),
      let factory = dlsym(image, volume),
      let metadata = dlsym(image, prefix + "06VolumeaB7ContentVN"),
      let contentProtocol = dlsym(image, prefix + "0aB7ContentMp"),
      let conforms = dlsym(image, "swift_conformsToProtocol"),
      let opaque = dlsym(image, "swift_getOpaqueTypeMetadata")
    else { return nil }

    // Resolve the generic content and opaque View through Swift metadata;
    // neither private struct has a fixed layout
    typealias Conforms = @convention(thin) (Any.Type, UnsafeRawPointer) -> UnsafeRawPointer?
    typealias Opaque =
      @convention(thin) (
        Int, UnsafeRawPointer?, UnsafeRawPointer, Int
      ) -> (Any.Type, Int)
    let contentType = unsafeBitCast(metadata, to: Any.Type.self)
    guard let witness = unsafeBitCast(conforms, to: Conforms.self)(contentType, contentProtocol)
    else { return nil }
    let viewType = unsafeBitCast(opaque, to: Opaque.self)(0, nil, descriptor, 0).0
    let instance = unsafeBitCast((constructor, presenterType), to: Create.self).call()
    let method = unsafeBitCast((presentMethod, instance), to: Present.self)
    func bindContent<T>(_: T.Type) -> (Double) -> Bool {
      typealias Factory =
        @convention(thin) (
          Double, ClosedRange<Double>, Image?, String?, Bool, Double?, Bool,
          ((Double, Double) -> Void)?, ((Bool) -> Void)?
        ) -> T
      let make = unsafeBitCast(factory, to: Factory.self)
      return { level in
        let content = make(level, 0...1, nil, nil, false, nil, true, nil, nil)
        return withUnsafePointer(to: content) { method.call($0, T.self, witness) }
      }
    }
    func bindView<V>(_: V.Type) -> () -> AnyView? {
      let make = unsafeBitCast((makeMethod, instance), to: MakeView<V>.self)
      return {
        // SliderSystemBannerContent.kind is 1 for the menu bar banner
        guard let view = make.call(1) as? any View else { return nil }
        return AnyView(view)
      }
    }
    present = _openExistential(contentType, do: bindContent)
    makeView = _openExistential(viewType, do: bindView)
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hasShadow = false
    panel.ignoresMouseEvents = true
    panel.level = .statusBar
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
  }

  func show(_ level: Double) {
    guard let screen = NSScreen.main, present(level) else { return }
    if !(panel.contentView is NSHostingView<AnyView>) {
      guard let view = makeView() else { return }
      let host = NSHostingView(rootView: view)
      panel.contentView = host
      panel.setContentSize(host.fittingSize)
    }
    // The system view includes its own transparent shadow margins
    let frame = screen.visibleFrame
    panel.setFrameTopLeftPoint(NSPoint(x: frame.maxX - panel.frame.width + 20, y: frame.maxY))
    panel.orderFrontRegardless()
    dismiss?.cancel()
    let work = DispatchWorkItem { [panel] in panel.orderOut(nil) }
    dismiss = work
    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: work)
  }
}
