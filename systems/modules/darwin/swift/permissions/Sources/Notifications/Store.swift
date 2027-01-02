import Foundation
import NotificationProtocol

private enum PlistKey {
  static let apps = "apps"
  static let bundleID = "bundle-id"
  static let flags = "flags"
  static let auth = "auth"
}

// These CoreFoundation exports select a container domain, not the app search list
private struct ContainerPreferences {
  typealias CopyValue =
    @convention(c) (CFString, CFString, CFString, CFString, CFString) ->
    Unmanaged<CFPropertyList>?
  typealias SetValue =
    @convention(c) (
      CFString, CFPropertyList, CFString, CFString, CFString, CFString
    ) -> Void
  typealias Synchronize = @convention(c) (CFString, CFString, CFString, CFString) -> UInt8

  private let copyValue: CopyValue
  private let setValue: SetValue
  private let synchronize: Synchronize
  private let suite: CFString
  private let container: CFString

  init(_ request: NotificationRequest) throws {
    // The domain methods take the container root, not a plist path
    guard request.container.hasPrefix("/") else {
      throw NotificationsError("Preference container must be an absolute path")
    }
    suite = request.suite as CFString
    container = request.container as CFString
    guard let bundle = CFBundleGetBundleWithIdentifier("com.apple.CoreFoundation" as CFString)
    else {
      throw NotificationsError("CoreFoundation unavailable")
    }
    func symbol<T>(_ name: String, as type: T.Type) throws -> T {
      guard let address = CFBundleGetFunctionPointerForName(bundle, name as CFString) else {
        throw NotificationsError("Unavailable CoreFoundation function: \(name)")
      }
      return unsafeBitCast(address, to: type)
    }
    copyValue = try symbol("_CFPreferencesCopyValueWithContainer", as: CopyValue.self)
    setValue = try symbol("_CFPreferencesSetValueWithContainer", as: SetValue.self)
    synchronize = try symbol("_CFPreferencesSynchronizeWithContainer", as: Synchronize.self)
  }

  func synchronizeDomain() throws {
    // Only CurrentHost selects by-host storage
    let status = synchronize(suite, kCFPreferencesCurrentUser, kCFPreferencesAnyHost, container)
    switch status {
    case 1: return
    case 0: throw NotificationsError("Cannot synchronize preferences for \(suite)")
    default:
      throw NotificationsError(
        "Unexpected preferences synchronization status \(status) for \(suite)")
    }
  }

  func readApps() throws -> [NotificationApp] {
    guard
      let copied = copyValue(
        PlistKey.apps as CFString, suite, kCFPreferencesCurrentUser, kCFPreferencesAnyHost, container)
    else {
      // NULL can't distinguish a missing key from an unreadable domain
      throw NotificationsError(
        "No \(PlistKey.apps) value returned for \(suite) (missing or unreadable)")
    }
    return try parseApps(copied.takeRetainedValue(), source: "Current")
  }

  func writeApps(_ updated: [NSDictionary]) throws {
    // _CFPrefsValidateValueForKey checks the binary property-list format
    let apps = updated as NSArray
    guard PropertyListSerialization.propertyList(apps, isValidFor: .binary) else {
      throw NotificationsError("Invalid property-list value for \(suite):\(PlistKey.apps)")
    }
    setValue(
      PlistKey.apps as CFString, apps, suite, kCFPreferencesCurrentUser, kCFPreferencesAnyHost,
      container)
    // Neither call proves cfprefsd wrote the plist. The parent checks a fresh
    // client and the file before starting usernoted
    try synchronizeDomain()
  }
}

private extension NotificationMask {
  init(plistValue value: Any?, label: String) throws {
    // NSNumber also bridges booleans and integral-looking floating-point values
    guard let number = value as? NSNumber, CFGetTypeID(number) == CFNumberGetTypeID() else {
      throw NotificationsError("Invalid \(label) type")
    }
    guard !CFNumberIsFloatType(number), let signed = Int64(exactly: number) else {
      throw NotificationsError("\(label) must be a signed 64-bit integer bit pattern")
    }
    self.init(rawValue: UInt64(bitPattern: signed))
  }

  var plistValue: NSNumber { NSNumber(value: Int64(bitPattern: rawValue)) }
}

private struct NotificationApp {
  // Keep the original plist, including keys and values the policy doesn't know
  let value: NSDictionary
  let identifier: String
  let flags: NotificationMask
  let auth: NotificationMask

  func replacingFlags(with flags: NotificationMask) throws -> NSDictionary {
    if flags == self.flags { return value }
    guard let updated = value.mutableCopy() as? NSMutableDictionary else {
      throw NotificationsError("Cannot copy app dictionary")
    }
    updated[PlistKey.flags] = flags.plistValue
    return updated
  }
}

private func parseApps(_ value: Any?, source: String) throws -> [NotificationApp] {
  guard let value else { return [] }
  guard let apps = value as? NSArray else {
    throw NotificationsError("Invalid \(source) \(PlistKey.apps) type")
  }
  var identifiers = Set<String>()
  return try apps.enumerated().map { index, item in
    let label = "\(source) \(PlistKey.apps)[\(index)]"
    guard let entry = item as? NSDictionary else {
      throw NotificationsError("Invalid \(label) type")
    }
    guard let identifier = entry[PlistKey.bundleID] as? String else {
      throw NotificationsError("Invalid \(label) \(PlistKey.bundleID) type")
    }
    try validateCString(identifier, label: "\(label) \(PlistKey.bundleID)")
    guard identifiers.insert(identifier).inserted else {
      throw NotificationsError("\(label) has a duplicate \(PlistKey.bundleID)")
    }
    let flags = try NotificationMask(
      plistValue: entry[PlistKey.flags], label: "\(label) \(PlistKey.flags)")
    let auth = try entry[PlistKey.auth].map {
      try NotificationMask(plistValue: $0, label: "\(label) \(PlistKey.auth)")
    } ?? []
    return NotificationApp(value: entry, identifier: identifier, flags: flags, auth: auth)
  }
}

private func readApps(at url: URL, source: String) throws -> [NotificationApp] {
  let data: Data
  do {
    data = try Data(contentsOf: url)
  } catch {
    throw NotificationsError("Cannot open \(source) preferences: \(error.localizedDescription)")
  }
  let root: Any
  do {
    root = try PropertyListSerialization.propertyList(from: data, format: nil)
  } catch {
    throw NotificationsError("Cannot decode \(source) preferences: \(error.localizedDescription)")
  }
  guard let preferences = root as? NSDictionary else {
    throw NotificationsError("Invalid \(source) preferences type")
  }
  return try parseApps(preferences[PlistKey.apps], source: source)
}

private func printJSON(_ value: some Encodable) throws {
  var data = try JSONEncoder().encode(value)
  data.append(UInt8(ascii: "\n"))
  try FileHandle.standardOutput.write(contentsOf: data)
}

func runVerify(_ input: NotificationInput) throws {
  guard let baseline = input.request.baseline else {
    throw NotificationsError("verify requires a baseline path")
  }
  let before = try readApps(at: URL(filePath: baseline), source: "Baseline")
  let after = try readApps(at: input.request.preferencesURL, source: "Current")

  let selected = Set(input.request.identifiers)
  var outOfScopeChanges = abs(before.count - after.count)
  var managedChanges = 0
  for (original, current) in zip(before, after) {
    guard original.identifier == current.identifier else {
      outOfScopeChanges += 1
      continue
    }
    var expected = original.value
    if selected.contains(original.identifier) {
      if original.flags != current.flags { managedChanges += 1 }
      let flags = input.wantedFlags(flags: original.flags, auth: original.auth)
      expected = try original.replacingFlags(with: flags)
    }
    if !CFEqual(expected, current.value) { outOfScopeChanges += 1 }
  }
  try printJSON(
    NotificationVerification(outOfScopeChanges: outOfScopeChanges, managedChanges: managedChanges)
  )
  if outOfScopeChanges != 0 {
    throw NotificationsError(
      "Verification found \(outOfScopeChanges) app entries outside the policy transform"
    )
  }
}

func runReconcile(action: NotificationAction, input: NotificationInput) throws {
  let preferences = try ContainerPreferences(input.request)
  // Caller stops usernoted and awaits its old PID before synchronize or apply
  if action == .synchronize { try preferences.synchronizeDomain() }

  let current = try preferences.readApps()
  let identifiers = input.request.identifiers
  var unregistered = Set(identifiers)
  var changes: [NotificationReport.Change] = []
  var updated: [NSDictionary]?
  for (index, app) in current.enumerated() {
    guard unregistered.remove(app.identifier) != nil else { continue }
    let flags = input.wantedFlags(flags: app.flags, auth: app.auth)
    guard flags != app.flags else { continue }
    changes.append(
      .init(
        identifier: app.identifier,
        beforeFlags: String(app.flags.rawValue),
        afterFlags: String(flags.rawValue)
      )
    )
    guard action == .apply else { continue }
    if updated == nil { updated = current.map(\.value) }
    updated?[index] = try app.replacingFlags(with: flags)
  }

  if let updated { try preferences.writeApps(updated) }
  try printJSON(
    NotificationReport(
      pending: changes.count,
      registered: identifiers.count - unregistered.count,
      unregistered: identifiers.filter(unregistered.contains),
      changes: changes
    )
  )
}
