import Foundation
import OrderedCollections

private let lastAlertedKey = "kScreenCaptureApprovalLastAlerted"
private let lastUsedKey = "kScreenCaptureApprovalLastUsed"
private let privacyHintKey = "kScreenCapturePrivacyHintDate"
private let idleReminderSeconds: TimeInterval = 30 * 24 * 60 * 60

private func parseDefaultsDate(_ value: String) -> Date? {
  let formatter = DateFormatter()
  formatter.locale = Locale(identifier: "en_US_POSIX")
  formatter.timeZone = TimeZone(secondsFromGMT: 0)
  formatter.dateFormat = "yyyy-MM-dd HH:mm:ss Z"
  if let date = formatter.date(from: value) {
    return date
  }
  let iso = ISO8601DateFormatter()
  return iso.date(from: value)
}

func reconcileCaptureReminders(
  clients: [Client],
  home: String,
  uid: String,
  user: String,
  mode: ReconcileMode,
  policy: PermissionsPolicy
) async throws -> Int {
  // ReplayKit's canonical identity is not necessarily the TCC signing identity
  let keys = OrderedSet(
    clients.lazy.compactMap { policy.screenCapture[$0.identifier]?.reminderKey })
  if keys.isEmpty { return 0 }

  let domain = policy.replayKit.domain
  let suppressUntil = policy.replayKit.suppressUntil
  let path = (home as NSString).appendingPathComponent(domain)
  let defaults = [
    "/bin/launchctl",
    "asuser",
    uid,
    "/usr/bin/sudo",
    "-H",
    "-u",
    user,
    "/usr/bin/defaults",
  ]

  func isCurrent(_ key: String) async throws -> Bool {
    let result = try await runCommand(defaults + ["read", path, key], check: false)
    if result.status == .exited(1)
      && (result.stderr.hasPrefix("Error: Could not find key ")
        || result.stderr.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("does not exist"))
    {
      return false
    }
    if !result.status.isSuccess {
      throw PermissionsError(
        "Cannot read ReplayKit approval: \(result.stderr.trimmingCharacters(in: .whitespacesAndNewlines))"
      )
    }
    // On 27.3 (26C62), replayd uses LastUsed for the idle reminder and rewrites it
    // during capture. The other dates alone do not imply the reminder is quiet
    let text = result.stdout
    guard
      let match = text.firstMatch(of: #/(?m)^\s*kScreenCaptureApprovalLastUsed = "([^"]+)";$/#),
      let usedDate = parseDefaultsDate(String(match.1))
    else {
      return false
    }
    return usedDate.timeIntervalSince1970 > Date().timeIntervalSince1970 - idleReminderSeconds
      && text.contains("\(lastAlertedKey) = \"\(suppressUntil)\";")
      && text.contains("\(privacyHintKey) = \"\(suppressUntil)\";")
  }

  var pending: [String] = []
  for key in keys {
    if !(try await isCurrent(key)) {
      pending.append(key)
    }
  }
  for key in pending {
    writeStdout("ReplayKit reminder differs: \(key)")
  }
  if mode != .apply || pending.isEmpty { return pending.count }

  // On 27.3 (26C62), replayd's SCAlertStatsManager reads these date fields from
  // ScreenCaptureApprovals.plist. That store does not grant capture in TCC
  let dates = [
    lastAlertedKey, "-date", suppressUntil,
    lastUsedKey, "-date", suppressUntil,
    privacyHintKey, "-date", suppressUntil,
  ]
  for key in pending {
    try await runCommand(defaults + ["write", path, key, "-dict-add"] + dates)
    if !(try await isCurrent(key)) {
      throw PermissionsError("ReplayKit approval did not persist: \(key)")
    }
  }

  // On 27.3 (26C62), replayd handles SIGTERM for orderly shutdown and reads the
  // store at startup. Signal delivery does not acknowledge a store reload
  let signal = try await runCommand(
    ["/usr/bin/pkill", "-TERM", "-u", uid, "-x", "replayd"], check: false)
  // An absent process will read the file on its next launch
  if !signal.status.isSuccess && (signal.status != .exited(1) || !signal.stderr.isEmpty) {
    throw PermissionsError(
      "Cannot signal ReplayKit: \(signal.stderr.trimmingCharacters(in: .whitespacesAndNewlines))"
    )
  }
  writeStdout("Updated \(pending.count) ReplayKit reminder records")
  return pending.count
}
