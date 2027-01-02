import Darwin
import Foundation
import NotificationProtocol

let launchctlPath = "/bin/launchctl"
private let notificationHelperTimeout: Duration = .seconds(30)

private func waitForProcessExit(_ pid: pid_t) async throws {
  let deadline = ContinuousClock.now + .seconds(10)
  while kill(pid, 0) == 0 {
    guard ContinuousClock.now < deadline else {
      throw PermissionsError("Old notification daemon did not exit")
    }
    try await Task.sleep(for: .milliseconds(50))
  }
  guard errno == ESRCH else {
    throw PermissionsError(
      "Could not observe usernoted PID \(pid): \(String(cString: strerror(errno)))")
  }
}

private func resolveNotificationsHelper() -> String {
  if let helper = ProcessInfo.processInfo.environment["DOTFILES_NOTIFICATIONS_HELPER"],
    !helper.isEmpty
  {
    return helper
  }
  return executableDirectory.appending(path: notificationHelperName).path
}

private struct NotificationAgent {
  let uid: String
  let settings: PermissionsPolicy.Notifications

  private var domain: String { "gui/\(uid)" }
  private var service: String { "\(domain)/\(settings.service)" }

  func stop() async throws {
    try await runCommand([launchctlPath, "bootout", service])
    let remaining = try await runCommand(
      ["/usr/bin/pgrep", "-u", uid, "-x", settings.processName], check: false)
    guard remaining.status.isSuccess || remaining.status == .exited(1) else {
      throw PermissionsError("Cannot verify notification daemon shutdown")
    }
    for token in remaining.stdout.split(whereSeparator: \.isWhitespace) {
      if let pid = pid_t(token) { try await waitForProcessExit(pid) }
    }
  }

  func restart() async throws {
    let loaded = try await runCommand([launchctlPath, "print", service], check: false)
    if !loaded.status.isSuccess {
      try await runCommand([launchctlPath, "bootstrap", domain, settings.agent])
    }
    try await runCommand([launchctlPath, "kickstart", service])
  }
}

private func backupPreferences(_ source: URL, in directory: String) throws -> URL {
  let files = FileManager.default
  let backup = URL(filePath: directory).appending(path: isoBackupTimestamp())
  let permissions: [FileAttributeKey: Any] = [.posixPermissions: 0o700]
  try files.createDirectory(at: backup, withIntermediateDirectories: true, attributes: permissions)
  try files.setAttributes(permissions, ofItemAtPath: backup.path)
  let baseline = backup.appending(path: "settings.plist")
  try files.copyItem(at: source, to: baseline)
  try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: baseline.path)
  print("Notification settings backup: \(backup.path)")
  return baseline
}

// The notification plist format is private. The major-version gate limits
// exposure, but does not establish that every macOS 27 build uses these masks
// Run CoreFoundation in the target user's GUI bootstrap, not as root
func notificationPermissions(
  identifiers: [String], account: LocalAccount, mode: ReconcileMode,
  policy: PermissionsPolicy
) async throws -> Int {
  let settings = policy.notifications
  let system = ProcessInfo.processInfo
  guard system.operatingSystemVersion.majorVersion == settings.majorVersion else {
    throw PermissionsError(
      "Notification encoding is not verified for \(system.operatingSystemVersionString)")
  }
  let helper = resolveNotificationsHelper()
  guard FileManager.default.isExecutableFile(atPath: helper) else {
    throw PermissionsError("Native notification helper is missing. Run just dotfiles permissions")
  }

  let container = settings.container.replacingOccurrences(of: "{home}", with: account.home)
  let request = NotificationRequest(
    suite: settings.suite, container: container, identifiers: Set(identifiers).sorted(),
    grants: settings.grants.sorted(by: { $0.key < $1.key }).map(\.value))
  let input = try JSONEncoder().encode(request)
  let command = account.guiCommand(helper)
  func runHelper(_ action: NotificationAction) async throws -> NotificationReport {
    let result = try await runCommand(
      command + [action.rawValue], input: input, timeout: notificationHelperTimeout)
    return try JSONDecoder().decode(NotificationReport.self, from: result.output)
  }

  let initial = try await runHelper(.inspect)
  print(
    "Notifications: \(initial.pending) grants differ, \(initial.registered) registered apps, "
      + "\(initial.unregistered.count) apps have no registered notification source")
  if mode == .dryRun {
    for change in initial.changes { print("Notification grant: \(change.identifier)") }
    for identifier in initial.unregistered { print("No notification source: \(identifier)") }
  }
  guard mode == .apply, initial.pending > 0 else { return initial.pending }
  guard FileManager.default.fileExists(atPath: settings.agent) else {
    throw PermissionsError("Cannot stop usernoted without its original launch-agent plist")
  }

  let agent = NotificationAgent(uid: account.uid, settings: settings)
  // Bootout can unload the job even when it reports failure
  do {
    try await agent.stop()
    // Check the preferences source before taking a physical backup
    _ = try await runHelper(.synchronize)
    let baseline = try backupPreferences(request.preferencesURL, in: settings.backups)

    _ = try await runHelper(.apply)
    guard try await runHelper(.inspect).pending == 0 else {
      throw PermissionsError("Notification authorization did not persist")
    }
    var verification = request
    verification.baseline = baseline.path
    let verified = try await runCommand(
      [helper, NotificationAction.verify.rawValue], input: JSONEncoder().encode(verification),
      timeout: notificationHelperTimeout)
    let report = try JSONDecoder().decode(NotificationVerification.self, from: verified.output)
    guard report.outOfScopeChanges == 0 else {
      throw PermissionsError("Unrelated notification preferences changed")
    }
    print("Applied \(report.managedChanges) scoped notification grants")
  } catch let failure {
    do { try await agent.restart() } catch { writeStderr("Could not restart usernoted: \(error)") }
    throw failure
  }
  try await agent.restart()
  guard try await runHelper(.inspect).pending == 0 else {
    throw PermissionsError("Notification grants changed after daemon restart")
  }
  return 0
}
