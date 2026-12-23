import Foundation
import NotificationProtocol

private let appsKey = "apps"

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

  let copyValue: CopyValue
  let setValue: SetValue
  let synchronize: Synchronize

  init() throws {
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
}

private func readBitPattern(_ value: Any?, label: String) throws -> UInt64 {
  // NSNumber also bridges booleans and integral-looking floating-point values
  guard let number = value as? NSNumber, CFGetTypeID(number) == CFNumberGetTypeID() else {
    throw NotificationsError("Invalid \(label) type")
  }
  guard !CFNumberIsFloatType(number), let signed = Int64(exactly: number) else {
    throw NotificationsError("\(label) must be a signed 64-bit integer bit pattern")
  }
  return UInt64(bitPattern: signed)
}

private struct NotificationApp {
  // Keep the original plist, including keys and values the policy doesn't know
  let value: NSDictionary
  let identifier: String
  let flags: UInt64
  let auth: UInt64

  func replacingFlags(with flags: UInt64) throws -> NSDictionary {
    if flags == self.flags { return value }
    guard let updated = value.mutableCopy() as? NSMutableDictionary else {
      throw NotificationsError("Cannot copy app dictionary")
    }
    updated["flags"] = NSNumber(value: Int64(bitPattern: flags))
    return updated
  }
}

private func parseApps(_ value: Any?, source: String) throws -> [NotificationApp] {
  guard let value else { return [] }
  guard let apps = value as? NSArray else {
    throw NotificationsError("Invalid \(source) apps type")
  }
  var identifiers = Set<String>()
  return try apps.enumerated().map { index, item in
    let label = "\(source) apps[\(index)]"
    guard let entry = item as? NSDictionary else {
      throw NotificationsError("Invalid \(label) type")
    }
    guard let identifier = entry["bundle-id"] as? String else {
      throw NotificationsError("Invalid \(label) bundle-id type")
    }
    try validateCString(identifier, label: "\(label) bundle-id")
    guard identifiers.insert(identifier).inserted else {
      throw NotificationsError("\(label) has a duplicate bundle-id")
    }
    let flags = try readBitPattern(entry["flags"], label: "\(label) flags")
    let auth = try entry["auth"].map { try readBitPattern($0, label: "\(label) auth") } ?? 0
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
  return try parseApps(preferences[appsKey], source: source)
}

private func printJSON(_ value: some Encodable) throws {
  var data = try JSONEncoder().encode(value)
  data.append(0x0A)
  try FileHandle.standardOutput.write(contentsOf: data)
}

func runVerify(_ input: NotificationInput) throws {
  guard let baseline = input.baseline else {
    throw NotificationsError("verify requires a baseline path")
  }
  let currentURL = URL(filePath: input.container, directoryHint: .isDirectory)
    .appending(path: "Library/Preferences/\(input.suite).plist")
  let before = try readApps(at: URL(filePath: baseline), source: "Baseline")
  let after = try readApps(at: currentURL, source: "Current")

  let selected = Set(input.identifiers)
  var outOfScopeChanges = abs(before.count - after.count)
  var managedChanges = 0
  for (original, current) in zip(before, after) {
    if original.identifier != current.identifier {
      outOfScopeChanges += 1
      continue
    }
    if !selected.contains(original.identifier) {
      if !CFEqual(original.value, current.value) {
        outOfScopeChanges += 1
      }
      continue
    }
    if original.flags != current.flags {
      managedChanges += 1
    }
    let expected = input.wantedFlags(flags: original.flags, auth: original.auth)
    if !CFEqual(try original.replacingFlags(with: expected), current.value) {
      outOfScopeChanges += 1
    }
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
  // The domain methods select by-host storage only for CurrentHost and take
  // the container root, not a plist path
  guard input.container.hasPrefix("/") else {
    throw NotificationsError("Preference container must be an absolute path")
  }
  let preferences = try ContainerPreferences()
  let key = appsKey as CFString
  let suite = input.suite as CFString
  let container = input.container as CFString

  func synchronize() throws {
    let status = preferences.synchronize(
      suite, kCFPreferencesCurrentUser, kCFPreferencesAnyHost, container)
    if status == 1 { return }
    if status == 0 {
      throw NotificationsError("Cannot synchronize preferences for \(input.suite)")
    }
    throw NotificationsError(
      "Unexpected preferences synchronization status \(status) for \(input.suite)")
  }

  // Caller stops usernoted and awaits its old PID before synchronize or apply
  if action == .synchronize {
    try synchronize()
  }
  guard
    let copied = preferences.copyValue(
      key, suite, kCFPreferencesCurrentUser, kCFPreferencesAnyHost, container)
  else {
    // NULL can't distinguish a missing key from an unreadable domain
    throw NotificationsError(
      "No \(appsKey) value returned for \(input.suite) (missing or unreadable)"
    )
  }

  let current = try parseApps(copied.takeRetainedValue(), source: "Current")
  var unregistered = Set(input.identifiers)
  var changes: [NotificationReport.Change] = []
  var updated: [NSDictionary]?
  for (index, app) in current.enumerated() {
    if unregistered.remove(app.identifier) == nil { continue }
    let flags = input.wantedFlags(flags: app.flags, auth: app.auth)
    if flags == app.flags { continue }
    changes.append(
      NotificationReport.Change(
        identifier: app.identifier,
        beforeFlags: String(app.flags),
        afterFlags: String(flags)
      )
    )
    if action == .apply {
      if updated == nil { updated = current.map(\.value) }
      updated?[index] = try app.replacingFlags(with: flags)
    }
  }

  if let updated {
    // _CFPrefsValidateValueForKey checks the binary property-list format
    let apps = updated as NSArray
    guard PropertyListSerialization.propertyList(apps, isValidFor: .binary) else {
      throw NotificationsError("Invalid property-list value for \(input.suite):\(appsKey)")
    }
    preferences.setValue(
      key, apps, suite, kCFPreferencesCurrentUser, kCFPreferencesAnyHost, container)
    // Neither call proves cfprefsd wrote the plist. The parent checks a fresh
    // client and the file before starting usernoted
    try synchronize()
  }

  try printJSON(
    NotificationReport(
      pending: changes.count,
      registered: input.identifiers.count - unregistered.count,
      unregistered: input.identifiers.filter(unregistered.contains),
      changes: changes
    )
  )
}
