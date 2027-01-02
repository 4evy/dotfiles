import Foundation
import OrderedCollections

struct GrantTarget: Equatable {
  let identifier: String
  let type: Client.Kind
  let requirement: Data?

  init(_ client: Client) {
    identifier = client.identifier
    type = client.type
    requirement = client.requirement?.data
  }
}

struct Grant: CustomStringConvertible {
  let service: String
  let client: Client
  var target: GrantTarget?
  let authValue: Int
  let authVersion: Int

  var key: GrantKey {
    GrantKey(
      service: service, client: client.identifier, clientType: client.type.rawValue,
      target: target?.identifier ?? tccNoTarget)
  }

  var targetType: Int { target?.type.rawValue ?? tccNoTargetType }

  var description: String {
    let name = service.trimmingPrefix(tccServicePrefix)
    let identifier = key.target
    let suffix = identifier == tccNoTarget ? "" : " → \(jsonString(identifier))"
    return "\(name): \(jsonString(client.identifier))\(suffix)"
  }

  // The native primary key excludes signing requirements and target type
  func agrees(with other: Grant) -> Bool {
    authValue == other.authValue && authVersion == other.authVersion
      && client.requirement?.data == other.client.requirement?.data && target == other.target
  }
}

struct GrantPlan {
  let path: String
  let grants: [Grant]
}

// The projection consumed by grant matching, not the SQLite table schema
struct Access {
  let authValue: Int
  let authReason: Int
  let authVersion: Int
  let csreq: Data?
  let policyId: Int?
  let indirectObjectIdentifierType: Int?
  let indirectObjectCodeIdentity: Data?
  let flags: Int?
  let lastModified: Int64

  func matches(_ grant: Grant, policy: PermissionsPolicy) -> Bool {
    authValue == grant.authValue && authVersion == grant.authVersion
      && flags == policy.authorization.flags
      && indirectObjectIdentifierType == grant.targetType
      && csreq == grant.client.requirement?.data
      && indirectObjectCodeIdentity == grant.target?.requirement
  }
}

struct GrantKey: Hashable {
  let service: String
  let client: String
  let clientType: Int
  let target: String
}

private struct PendingPlan {
  let path: String
  let authorization: PermissionsPolicy.Authorization
  var grants: OrderedDictionary<GrantKey, Grant> = [:]

  mutating func add(_ service: String, for client: Client, target: GrantTarget? = nil) throws {
    let override = authorization.serviceOverrides[service]
    let grant = Grant(
      service: tccServicePrefix + service, client: client, target: target,
      authValue: override?.value ?? authorization.value,
      authVersion: override?.version ?? authorization.version)
    let key = grant.key
    if target != nil && (key.target == tccNoTarget || key.target == tccAnyTarget) {
      throw PermissionsError("Reserved TCC target: \(grant)")
    }
    guard let previous = grants[key] else {
      grants[key] = grant
      return
    }
    guard previous.agrees(with: grant) else {
      throw PermissionsError("Conflicting TCC plan for \(grant) in \(path)")
    }
  }

  mutating func add(_ services: [String: [String]], subjects: [String: Client]) throws {
    for (service, identifiers) in services.sorted(by: { $0.key < $1.key }) {
      for subject in identifiers.lazy.compactMap({ subjects[$0] }) {
        try add(service, for: subject)
      }
    }
  }

  mutating func addTargets(
    _ pairs: [String: [String]], service: String, subjects: [String: Client],
    targets: [String: Client]
  ) throws {
    for (identifier, receivers) in pairs.sorted(by: { $0.key < $1.key }) {
      guard let subject = subjects[identifier] else { continue }
      for target in receivers.lazy.compactMap({ targets[$0] }) {
        try add(service, for: subject, target: GrantTarget(target))
      }
    }
  }
}

func plansFor(
  clients: Clients,
  userPath: String,
  policy: PermissionsPolicy
) throws -> [GrantPlan] {
  var system = PendingPlan(path: policy.databases.system, authorization: policy.authorization)
  var user = PendingPlan(path: userPath, authorization: policy.authorization)
  if let keyboard = clients.keyboard {
    for service in TCCService.keyboard {
      try system.add(service, for: keyboard)
    }
  }
  for client in clients.fullDiskAccess {
    try system.add(TCCService.fullDiskAccess, for: client)
  }

  // Discovery establishes identity, not permission. Never match an unsigned
  // executable by its bundle's self-reported identifier
  var targets: [String: Client] = [:]
  var subjects: [String: Client] = [:]
  for app in clients.applications where app.type == .bundleIdentifier {
    targets[app.identifier] = app
    if app.grantPermissions { subjects[app.identifier] = app }
  }
  let services = policy.services
  try system.add(services.system, subjects: subjects)
  try system.add(services.systemExecutables, subjects: clients.systemExecutables)
  try user.add(services.user, subjects: subjects)
  for subject in policy.screenCapture.keys.sorted().lazy.compactMap({ subjects[$0] }) {
    try system.add(TCCService.screenCapture, for: subject)
  }
  for (service, pairs) in services.applicationTargets.sorted(by: { $0.key < $1.key }) {
    try user.addTargets(pairs, service: service, subjects: subjects, targets: targets)
  }
  return [system, user].map { GrantPlan(path: $0.path, grants: Array($0.grants.values)) }
}
