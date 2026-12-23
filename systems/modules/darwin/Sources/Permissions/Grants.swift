import Foundation
import OrderedCollections

struct GrantTarget {
  let identifier: String
  let type: Int?
  let requirement: Data?
}

struct Grant {
  let service: String
  let client: Client
  let target: GrantTarget?
  let authValue: Int
  let authVersion: Int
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
  let indirectObjectIdentifier: String
  let indirectObjectCodeIdentity: Data?
  let flags: Int?
  let lastModified: Int64
}

struct GrantKey: Hashable {
  let service: String
  let client: String
  let clientType: Int
  let target: String
}

private func grantFor(
  service: String,
  client: Client,
  target: GrantTarget? = nil,
  policy: PermissionsPolicy
) -> Grant {
  let authValue: Int
  let authVersion: Int
  if let override = policy.authorization.serviceOverrides[service] {
    authValue = override.value
    authVersion = override.version
  } else {
    authValue = policy.authorization.value
    authVersion = policy.authorization.version
  }
  return Grant(
    service: "\(tccServicePrefix)\(service)",
    client: client,
    target: target,
    authValue: authValue,
    authVersion: authVersion
  )
}

func grantKey(_ grant: Grant) -> GrantKey {
  GrantKey(
    service: grant.service,
    client: grant.client.identifier,
    clientType: grant.client.type,
    target: grant.target?.identifier ?? tccNoTarget
  )
}

func describeGrant(_ grant: Grant) -> String {
  let key = grantKey(grant)
  let shortService =
    key.service.hasPrefix(tccServicePrefix)
    ? String(key.service.dropFirst(tccServicePrefix.count))
    : key.service
  let suffix = key.target == tccNoTarget ? "" : " → \(jsonString(key.target))"
  return "\(shortService): \(jsonString(key.client))\(suffix)"
}

func targetType(_ grant: Grant) -> Int? {
  grant.target != nil ? grant.target!.type : tccNoTargetType
}

private final class PendingPlan {
  let path: String
  var grants: OrderedDictionary<GrantKey, Grant> = [:]

  init(path: String) {
    self.path = path
  }
}

private func collectGrant(_ plan: PendingPlan, _ grant: Grant) throws {
  let key = grantKey(grant)
  if grant.target != nil && (key.target == tccNoTarget || key.target == tccAnyTarget) {
    throw PermissionsError("Reserved TCC target: \(describeGrant(grant))")
  }
  // The native primary key excludes both signing requirements and target type
  if let previous = plan.grants[key] {
    if previous.authValue != grant.authValue
      || previous.authVersion != grant.authVersion
      || targetType(previous) != targetType(grant)
      || previous.client.requirement != grant.client.requirement
      || previous.target?.requirement != grant.target?.requirement
    {
      throw PermissionsError("Conflicting TCC plan for \(describeGrant(grant)) in \(plan.path)")
    }
    return
  }
  plan.grants[key] = grant
}

private func collectServices(
  _ plan: PendingPlan,
  subjects: [String: Client],
  services: [String: [String]],
  policy: PermissionsPolicy
) throws {
  for (service, identifiers) in services.sorted(by: { $0.key < $1.key }) {
    for identifier in identifiers {
      if let subject = subjects[identifier] {
        try collectGrant(plan, grantFor(service: service, client: subject, policy: policy))
      }
    }
  }
}

private func collectTargetedGrants(
  _ plan: PendingPlan,
  subjects: [String: Client],
  targets: [String: Client],
  policy: PermissionsPolicy
) throws {
  for (service, pairs) in policy.services.applicationTargets.sorted(by: { $0.key < $1.key }) {
    for (identifier, receivers) in pairs.sorted(by: { $0.key < $1.key }) {
      guard let subject = subjects[identifier] else { continue }
      for receiver in receivers {
        guard let target = targets[receiver] else { continue }
        let grantTarget = GrantTarget(
          identifier: target.identifier,
          type: target.type,
          requirement: target.requirement
        )
        try collectGrant(
          plan,
          grantFor(service: service, client: subject, target: grantTarget, policy: policy)
        )
      }
    }
  }
}

func plansFor(
  clients: Clients,
  userPath: String,
  policy: PermissionsPolicy
) throws -> [GrantPlan] {
  let system = PendingPlan(path: policy.databases.system)
  let user = PendingPlan(path: userPath)
  for case let client? in [clients.arctis, clients.keyboard] {
    try collectGrant(system, grantFor(service: "ListenEvent", client: client, policy: policy))
    try collectGrant(system, grantFor(service: "PostEvent", client: client, policy: policy))
  }
  if let keyboard = clients.keyboard {
    try collectGrant(system, grantFor(service: "Accessibility", client: keyboard, policy: policy))
  }
  for client in clients.fullDiskAccess {
    try collectGrant(
      system,
      grantFor(service: "SystemPolicyAllFiles", client: client, policy: policy)
    )
  }

  // Discovery establishes identity, not permission. Never match an unsigned
  // executable by its bundle's self-reported identifier
  var targets: [String: Client] = [:]
  var subjects: [String: Client] = [:]
  for app in clients.applications {
    if app.type != TCCClientTypes.bundleIdentifier { continue }
    targets[app.identifier] = app
    if app.grantPermissions {
      subjects[app.identifier] = app
    }
  }
  try collectServices(system, subjects: subjects, services: policy.services.system, policy: policy)
  try collectServices(user, subjects: subjects, services: policy.services.user, policy: policy)
  for identifier in policy.screenCapture.keys.sorted() {
    if let subject = subjects[identifier] {
      try collectGrant(
        system,
        grantFor(service: "ScreenCapture", client: subject, policy: policy)
      )
    }
  }
  try collectTargetedGrants(user, subjects: subjects, targets: targets, policy: policy)
  return [system, user].map { pending in
    GrantPlan(path: pending.path, grants: Array(pending.grants.values))
  }
}

func matches(_ row: Access, _ grant: Grant, policy: PermissionsPolicy) -> Bool {
  row.authValue == grant.authValue
    && row.authVersion == grant.authVersion
    && row.flags == policy.authorization.flags
    && row.indirectObjectIdentifierType == targetType(grant)
    && row.csreq == grant.client.requirement
    && row.indirectObjectCodeIdentity == grant.target?.requirement
}
