import Foundation
import NotificationProtocol

struct NotificationsError: Error, CustomStringConvertible {
  let description: String
  init(_ message: String) { description = message }
}

func validateCString(_ value: String, label: String) throws {
  if value.isEmpty || value.utf8.contains(0) {
    throw NotificationsError("\(label) must be a nonempty string without NUL characters")
  }
}

struct NotificationMask: OptionSet {
  let rawValue: UInt64
}

extension NotificationMask {
  init(decimal value: String, label: String) throws {
    let digits: ClosedRange<Unicode.Scalar> = "0"..."9"
    guard !value.isEmpty, value.unicodeScalars.allSatisfy(digits.contains) else {
      throw NotificationsError("\(label): Expected a decimal uint64 string")
    }
    guard let parsed = UInt64(value) else {
      throw NotificationsError("\(label): Exceeds uint64")
    }
    self.init(rawValue: parsed)
  }
}

struct NotificationInput {
  private struct Grant {
    let requiresAuth: NotificationMask
    let setFlags: NotificationMask
    let clearFlags: NotificationMask

    init(_ grant: NotificationGrant) throws {
      requiresAuth = try NotificationMask(decimal: grant.requiresAuth, label: "requiresAuth")
      setFlags = try NotificationMask(decimal: grant.setFlags, label: "setFlags")
      clearFlags = try NotificationMask(decimal: grant.clearFlags, label: "clearFlags")
    }
  }

  let request: NotificationRequest
  private let grants: [Grant]

  init(data: Data) throws {
    do {
      request = try JSONDecoder().decode(NotificationRequest.self, from: data)
    } catch {
      throw NotificationsError("Invalid input JSON: \(error.localizedDescription)")
    }

    try validateCString(request.suite, label: "suite")
    try validateCString(request.container, label: "container")
    var seen = Set<String>()
    for identifier in request.identifiers {
      try validateCString(identifier, label: "identifiers")
      guard seen.insert(identifier).inserted else {
        throw NotificationsError("identifiers must contain unique values")
      }
    }
    grants = try request.grants.map(Grant.init)
    if let baseline = request.baseline {
      try validateCString(baseline, label: "baseline")
    }
  }

  func wantedFlags(flags: NotificationMask, auth: NotificationMask) -> NotificationMask {
    var result = flags
    for grant in grants where auth.isSuperset(of: grant.requiresAuth) {
      result.formUnion(grant.setFlags)
      result.subtract(grant.clearFlags)
    }
    return result
  }
}
