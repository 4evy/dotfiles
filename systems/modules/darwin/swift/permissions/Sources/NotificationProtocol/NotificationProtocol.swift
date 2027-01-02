import Foundation

package let notificationHelperName = "dotfiles-notifications"

package enum NotificationAction: String, CaseIterable, Sendable {
  case inspect
  case synchronize
  case apply
  case verify
}

package struct NotificationRequest: Codable, Sendable {
  package let suite: String
  package let container: String
  package let identifiers: [String]
  package let grants: [NotificationGrant]
  package var baseline: String?

  package var preferencesURL: URL {
    URL(filePath: container, directoryHint: .isDirectory)
      .appending(path: "Library/Preferences/\(suite).plist")
  }

  package init(
    suite: String,
    container: String,
    identifiers: [String],
    grants: [NotificationGrant],
    baseline: String? = nil
  ) {
    self.suite = suite
    self.container = container
    self.identifiers = identifiers
    self.grants = grants
    self.baseline = baseline
  }
}

package struct NotificationGrant: Codable, Sendable {
  package let requiresAuth: String
  package let setFlags: String
  package let clearFlags: String

  package init(requiresAuth: String, setFlags: String, clearFlags: String) {
    self.requiresAuth = requiresAuth
    self.setFlags = setFlags
    self.clearFlags = clearFlags
  }
}

package struct NotificationReport: Codable, Sendable {
  package struct Change: Codable, Sendable {
    package let identifier: String
    package let beforeFlags: String
    package let afterFlags: String

    package init(identifier: String, beforeFlags: String, afterFlags: String) {
      self.identifier = identifier
      self.beforeFlags = beforeFlags
      self.afterFlags = afterFlags
    }
  }

  package let pending: Int
  package let registered: Int
  package let unregistered: [String]
  package let changes: [Change]

  package init(pending: Int, registered: Int, unregistered: [String], changes: [Change]) {
    self.pending = pending
    self.registered = registered
    self.unregistered = unregistered
    self.changes = changes
  }
}

package struct NotificationVerification: Codable, Sendable {
  package let outOfScopeChanges: Int
  package let managedChanges: Int

  package init(outOfScopeChanges: Int, managedChanges: Int) {
    self.outOfScopeChanges = outOfScopeChanges
    self.managedChanges = managedChanges
  }
}
