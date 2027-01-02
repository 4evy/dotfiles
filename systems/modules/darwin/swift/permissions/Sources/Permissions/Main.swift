import ArgumentParser
import Darwin
import Foundation
import OpenDirectory

// TCC grants do not replace entitlements, usage descriptions, or browser policy
@main
struct Permissions: AsyncParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "dotfiles-permissions",
    abstract: "Replace local macOS TCC decisions and reconcile declared permission preferences.",
    discussion: """
      Apply is automatic and preserves managed policy. Omit reminderKey in
      data/macos/permissions.toml to leave that app’s ReplayKit reminders unchanged.
      """
  )

  @Option(help: "Target local username (defaults to SUDO_USER or USER).")
  var user: String?
  @Flag(help: "Decode the TOML policy without accessing macOS permission stores.")
  var validatePolicy = false
  @Flag(help: "Detect drift without writes.") var check = false
  @Flag(help: "Preview planned changes without writes.") var dry = false
  @Flag(help: "Skip database backups during apply.") var noBackup = false

  private var mode: ReconcileMode {
    if check { return .check }
    return dry ? .dryRun : .apply
  }

  func validate() throws {
    if validatePolicy {
      guard !check && !dry && !noBackup else {
        throw ValidationError("Do not combine --validate-policy with reconciliation flags.")
      }
      return
    }
    guard !(check && dry) else { throw ValidationError("Choose either --check or --dry.") }
    guard !noBackup || mode == .apply else {
      throw ValidationError("--no-backup cannot be combined with --check or --dry.")
    }
  }

  func run() async throws {
    if validatePolicy {
      _ = try loadPolicy()
      return
    }
    let env = ProcessInfo.processInfo.environment
    guard let user = user ?? env["SUDO_USER"] ?? env["USER"],
      user != "root", user.wholeMatch(of: /[a-zA-Z0-9_-]+/) != nil
    else { throw ValidationError("Specify a non-root local username with --user.") }
    guard getuid() == 0 else { throw PermissionsError("Run with sudo to access the TCC databases") }
    let sip = try await runCommand(["/usr/bin/csrutil", "status"]).stdout
    guard sip.contains("status: disabled.") else {
      if mode != .apply {
        throw PermissionsError("Cannot inspect private macOS permission stores with SIP enabled")
      }
      print("Skipping macOS permissions: SIP is not disabled. No changes made")
      return
    }
    let policy = try loadPolicy()
    let account = try LocalAccount(user)
    let userPath = try await userTccDatabase(account: account, policy: policy)
    let discovered = try await discoverClients(account: account, policy: policy)
    let changes = try await inspectTCC(
      clients: discovered, userPath: userPath, mode: mode, policy: policy)
    if mode == .apply {
      try await changes.apply(uid: account.uid, backup: !noBackup)
    }
    let approvalCount = try await reconcileCaptureReminders(
      clients: changes.screenCaptureClients(), account: account, mode: mode, policy: policy)
    let identifiers = discovered.applications.compactMap {
      $0.grantPermissions ? $0.bundleIdentifier : nil
    }
    let notificationCount = try await notificationPermissions(
      identifiers: identifiers, account: account, mode: mode, policy: policy)
    if mode == .check && changes.persistentDrift + approvalCount + notificationCount > 0 {
      throw PermissionsError(
        "\(changes.persistentDrift) local TCC differences, \(approvalCount) screen capture reminders and \(notificationCount) notification grants differ"
      )
    }
  }
}

struct LocalAccount {
  let name: String
  let home: String
  let uid: String

  init(_ user: String) throws {
    let local = try ODNode(session: .default(), name: "/Local/Default")
    let record = try local.record(
      withRecordType: kODRecordTypeUsers, name: user,
      attributes: [kODAttributeTypeNFSHomeDirectory, kODAttributeTypeUniqueID])
    guard
      let home = try record.values(forAttribute: kODAttributeTypeNFSHomeDirectory).first as? String,
      home.hasPrefix("/"),
      let id = try record.values(forAttribute: kODAttributeTypeUniqueID).first as? String,
      let uid = uid_t(id), uid != 0
    else { throw PermissionsError("Could not resolve account: \(user)") }
    self.name = user
    self.home = home
    self.uid = String(uid)
  }

  var sudo: [String] { ["/usr/bin/sudo", "-H", "-u", name] }

  func guiCommand(_ executable: String) -> [String] {
    [launchctlPath, "asuser", uid] + sudo + [executable]
  }
}
