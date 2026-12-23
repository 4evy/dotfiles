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

private func parseMask(_ value: String, label: String) throws -> UInt64 {
  guard !value.isEmpty, value.unicodeScalars.allSatisfy({ $0 >= "0" && $0 <= "9" }) else {
    throw NotificationsError("\(label): Expected a decimal uint64 string")
  }
  guard let parsed = UInt64(value) else {
    throw NotificationsError("\(label): Exceeds uint64")
  }
  return parsed
}

struct NotificationInput {
  private struct Grant {
    let requiresAuth: UInt64
    let setFlags: UInt64
    let clearFlags: UInt64
  }

  let suite: String
  let container: String
  let identifiers: [String]
  let baseline: String?
  private let grants: [Grant]

  init(data: Data) throws {
    let request: NotificationRequest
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
    grants = try request.grants.map { grant in
      Grant(
        requiresAuth: try parseMask(grant.requiresAuth, label: "requiresAuth"),
        setFlags: try parseMask(grant.setFlags, label: "setFlags"),
        clearFlags: try parseMask(grant.clearFlags, label: "clearFlags")
      )
    }
    if let baseline = request.baseline {
      try validateCString(baseline, label: "baseline")
    }
    suite = request.suite
    container = request.container
    identifiers = request.identifiers
    baseline = request.baseline
  }

  func wantedFlags(flags: UInt64, auth: UInt64) -> UInt64 {
    var result = flags
    for grant in grants where (auth & grant.requiresAuth) == grant.requiresAuth {
      result = (result | grant.setFlags) & ~grant.clearFlags
    }
    return result
  }
}
