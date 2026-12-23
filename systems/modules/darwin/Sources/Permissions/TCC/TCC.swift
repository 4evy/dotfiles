import Darwin
import Foundation
import OrderedCollections
import SQLite
import System

enum ReconcileMode {
  case apply
  case check
  case dryRun
}

private struct FineGrainedEntry {
  let grant: Grant
  let category: String
  let fineGrained: FineGrainedService
  let parentKey: GrantKey
}

private struct AccessEntry {
  let grant: Grant
  let syntheticParent: Bool
}

private final class Plan {
  let path: String
  let db: Connection
  let lookup: AccessLookup
  var seed: [Grant] = []
  var fineGrainedSeed: [FineGrainedEntry] = []
  let reset: AccessReset

  init(path: String, db: Connection, lookup: @escaping AccessLookup, reset: AccessReset) {
    self.path = path
    self.db = db
    self.lookup = lookup
    self.reset = reset
  }
}

private let backupDirectoryMode: mode_t = 0o700
private let tccDaemonName = "tccd"
private let lsofPathField = "n"
private let lsofAbsolutePathPrefix = "n/"
private let rootUid = "0"
private let textIdFineGrainedSchema = 1
private let screenCaptureService = "\(tccServicePrefix)ScreenCapture"

private func findDaemons(uid: String) async throws -> CommandResult {
  try await runCommand(["/usr/bin/pgrep", "-u", uid, "-x", tccDaemonName], check: false)
}

private func readPids(_ stdout: String) -> [String] {
  stdout.split(whereSeparator: { $0.isWhitespace }).map(String.init)
}

private func unixSeconds() -> Int64 {
  Int64(floor(Date().timeIntervalSince1970))
}

func userTccDatabase(uid: String, home: String, policy: PermissionsPolicy) async throws -> String {
  let traditional = policy.databases.user.replacingOccurrences(of: "{home}", with: home)
  // Discover the user daemon's open file rather than assume a container path
  let process = try await findDaemons(uid: uid)
  for pid in readPids(process.stdout) {
    let handles = try await runCommand(["/usr/sbin/lsof", "-a", "-p", pid, "-Fn"]).stdout
    let matches = handles.split(separator: "\n", omittingEmptySubsequences: false).filter { line in
      line.hasPrefix(lsofAbsolutePathPrefix) && line.hasSuffix(policy.databases.suffix)
    }
    if matches.count == 1, let path = matches.first {
      return String(path.dropFirst(lsofPathField.count))
    }
  }
  if FileManager.default.fileExists(atPath: traditional) {
    return traditional
  }
  throw PermissionsError("No existing user TCC database found. Log in as the target user first")
}

private func isCurrentMatch(
  _ decision: StoredDecision,
  grant: Grant,
  policy: PermissionsPolicy
) -> Bool {
  !decision.overlap
    && !decision.managed
    && decision.exact != nil
    && matches(decision.exact!, grant, policy: policy)
}

private func isPolicyBlocked(_ decision: StoredDecision) -> Bool {
  decision.exact != nil || decision.overlap || decision.managed
}

private struct ParentKeyId: Hashable {
  let service: String
  let client: String
  let clientType: Int
}

private func partitionGrants(
  _ grants: [Grant],
  baseline: Baseline
) throws -> (accessEntries: [AccessEntry], fineGrainedEntries: [FineGrainedEntry]) {
  var accessEntries: [AccessEntry] = []
  var fineGrainedEntries: [FineGrainedEntry] = []
  var parentKeys = Set<ParentKeyId>()

  for grant in grants {
    guard let fineGrained = baseline.fineGrained[grant.service] else {
      accessEntries.append(AccessEntry(grant: grant, syntheticParent: false))
      continue
    }
    if fineGrained.supportsCoarse && grant.target == nil {
      accessEntries.append(AccessEntry(grant: grant, syntheticParent: false))
      continue
    }
    guard
      fineGrained.schemaType == textIdFineGrainedSchema,
      !fineGrained.supportsCoarse,
      let target = grant.target
    else {
      throw PermissionsError(
        "Unsupported fine-grained TCC grant configuration: \(describeGrant(grant))"
      )
    }
    let parentGrant = Grant(
      service: grant.service,
      client: grant.client,
      target: nil,
      authValue: grant.authValue,
      authVersion: grant.authVersion
    )
    let parentKey = grantKey(parentGrant)
    let parentId = ParentKeyId(
      service: parentKey.service,
      client: parentKey.client,
      clientType: parentKey.clientType
    )
    if parentKeys.insert(parentId).inserted {
      accessEntries.append(AccessEntry(grant: parentGrant, syntheticParent: true))
    }
    fineGrainedEntries.append(
      FineGrainedEntry(
        grant: grant,
        category: target.identifier,
        fineGrained: fineGrained,
        parentKey: parentKey
      )
    )
  }
  return (accessEntries, fineGrainedEntries)
}

private func reportDifference(_ grant: Grant) -> Int {
  writeStdout("Declared decision differs: \(describeGrant(grant))")
  return 1
}

private func checkAccessGrant(
  plan: Plan,
  grant: Grant,
  key: GrantKey,
  policy: PermissionsPolicy
) throws -> (accounted: Int, different: Int) {
  let exact = try plan.lookup(key).exact
  let local = exact != nil && exact!.policyId == nil
  if local,
    let row = exact,
    matches(row, grant, policy: policy),
    row.authReason == policy.authorization.reason
  {
    return (1, 0)
  }
  return (local ? 1 : 0, reportDifference(grant))
}

private func reviewAccessEntries(
  plan: Plan,
  entries: [AccessEntry],
  policyLookup: AccessLookup,
  mode: ReconcileMode,
  policy: PermissionsPolicy
) throws -> (accounted: Int, different: Int, blocked: Int) {
  var accounted = 0
  var different = 0
  var blocked = 0
  for entry in entries {
    let key = grantKey(entry.grant)
    if isPolicyBlocked(try policyLookup(key)) {
      if !entry.syntheticParent { blocked += 1 }
      continue
    }
    if mode != .check {
      plan.seed.append(entry.grant)
      continue
    }
    let result = try checkAccessGrant(plan: plan, grant: entry.grant, key: key, policy: policy)
    accounted += result.accounted
    different += result.different
  }
  return (accounted, different, blocked)
}

private func checkFineGrainedEntry(
  plan: Plan,
  entry: FineGrainedEntry,
  lookup: FineGrainedLookup,
  policy: PermissionsPolicy
) throws -> (accounted: Int, different: Int) {
  let parentExact = try plan.lookup(entry.parentKey).exact
  let parentLocal = parentExact != nil && parentExact!.policyId == nil
  let saved = try lookup(entry.grant, entry.category)
  let local = parentLocal && saved != nil
  if local,
    let decision = saved,
    decision.authValue == entry.grant.authValue,
    decision.authReason == policy.authorization.reason
  {
    return (1, 0)
  }
  return (local ? 1 : 0, reportDifference(entry.grant))
}

private func reviewFineGrainedEntries(
  plan: Plan,
  entries: [FineGrainedEntry],
  policyLookup: AccessLookup,
  mode: ReconcileMode,
  policy: PermissionsPolicy
) throws -> (accounted: Int, different: Int, blocked: Int) {
  var lookups: [String: FineGrainedLookup] = [:]
  var accounted = 0
  var different = 0
  var blocked = 0
  for entry in entries {
    if isPolicyBlocked(try policyLookup(entry.parentKey)) {
      blocked += 1
      continue
    }
    if mode != .check {
      plan.fineGrainedSeed.append(entry)
      continue
    }
    let tableName = entry.fineGrained.tableName
    let lookup: FineGrainedLookup
    if let cached = lookups[tableName] {
      lookup = cached
    } else {
      let prepared = try prepareFineGrainedLookup(plan.db, tableName: tableName)
      lookups[tableName] = prepared
      lookup = prepared
    }
    let result = try checkFineGrainedEntry(
      plan: plan,
      entry: entry,
      lookup: lookup,
      policy: policy
    )
    accounted += result.accounted
    different += result.different
  }
  return (accounted, different, blocked)
}

private func reviewGrants(
  plan: Plan,
  grants: [Grant],
  baseline: Baseline,
  mode: ReconcileMode,
  policy: PermissionsPolicy
) throws -> Int {
  let policyLookup = try prepareLookup(plan.db, baseline: baseline, policyOnly: true)
  let (accessEntries, fineGrainedEntries) = try partitionGrants(grants, baseline: baseline)
  let access = try reviewAccessEntries(
    plan: plan,
    entries: accessEntries,
    policyLookup: policyLookup,
    mode: mode,
    policy: policy
  )
  let fineGrained = try reviewFineGrainedEntries(
    plan: plan,
    entries: fineGrainedEntries,
    policyLookup: policyLookup,
    mode: mode,
    policy: policy
  )
  if mode == .check {
    let different = access.different + fineGrained.different
    let extra =
      plan.reset.count - access.accounted + (plan.reset.fineGrainedCount - fineGrained.accounted)
    writeStdout(
      "\(plan.path): \(different) declared decisions differ, \(extra) extra local decisions"
    )
    return different + extra
  }
  if mode == .dryRun {
    for grant in plan.seed { writeStdout("TCC grant: \(describeGrant(grant))") }
    for entry in plan.fineGrainedSeed { writeStdout("TCC grant: \(describeGrant(entry.grant))") }
  }
  let removed = plan.reset.count + plan.reset.fineGrainedCount
  let seeded = plan.seed.count + plan.fineGrainedSeed.count
  let blocked = access.blocked + fineGrained.blocked
  writeStdout(
    "\(plan.path): reset would remove \(removed) local decisions and seed "
      + "\(seeded) declared rows; \(blocked) declarations covered or blocked by policy"
  )
  return 0
}

final class TCCInspection {
  let persistentDrift: Int
  private let plans: [Plan]
  private let captures: [(grant: Grant, lookup: AccessLookup)]
  private let baseline: Baseline
  private let policy: PermissionsPolicy

  fileprivate init(
    persistentDrift: Int,
    plans: [Plan],
    captures: [(grant: Grant, lookup: AccessLookup)],
    baseline: Baseline,
    policy: PermissionsPolicy
  ) {
    self.persistentDrift = persistentDrift
    self.plans = plans
    self.captures = captures
    self.baseline = baseline
    self.policy = policy
  }

  func screenCaptureClients() throws -> [Client] {
    var clients: [Client] = []
    for (grant, lookup) in captures {
      if isCurrentMatch(try lookup(grantKey(grant)), grant: grant, policy: policy) {
        clients.append(grant.client)
      }
    }
    return clients
  }

  func apply(uid: String, backup: Bool = true) async throws {
    try await applyChanges(
      plans: plans, uid: uid, baseline: baseline, backup: backup, policy: policy)
  }
}

private func inspectPlans(
  _ plans: [GrantPlan],
  mode: ReconcileMode,
  policy: PermissionsPolicy
) async throws -> TCCInspection {
  let baseline = try await createBaseline(forWrite: mode == .apply)

  var persistentDrift = 0
  var captures: [(grant: Grant, lookup: AccessLookup)] = []
  var changes: [Plan] = []
  for grantPlan in plans {
    let db = try openDatabase(path: grantPlan.path, readonly: mode != .apply)
    try compareSchema(db, baseline: baseline)
    if grantPlan.grants.isEmpty {
      throw PermissionsError(
        "\(grantPlan.path): refusing to reset TCC without any declared grants"
      )
    }
    let prepared = Plan(
      path: grantPlan.path,
      db: db,
      lookup: try prepareLookup(db, baseline: baseline),
      reset: try prepareReset(db, baseline: baseline)
    )
    persistentDrift += try reviewGrants(
      plan: prepared,
      grants: grantPlan.grants,
      baseline: baseline,
      mode: mode,
      policy: policy
    )
    for grant in grantPlan.grants where grant.service == screenCaptureService {
      captures.append((grant, prepared.lookup))
    }
    changes.append(prepared)
  }

  return TCCInspection(
    persistentDrift: persistentDrift,
    plans: changes,
    captures: captures,
    baseline: baseline,
    policy: policy
  )
}

func inspectTCC(
  clients: Clients,
  userPath: String,
  mode: ReconcileMode,
  policy: PermissionsPolicy
) async throws -> TCCInspection {
  let plans = try plansFor(clients: clients, userPath: userPath, policy: policy)
  let systemPath = try realPath(policy.databases.system)
  if systemPath == (try realPath(userPath)) {
    throw PermissionsError("System and user TCC database paths resolve to the same file")
  }
  return try await inspectPlans(plans, mode: mode, policy: policy)
}

private func applyFineGrainedSeeds(
  _ db: Connection,
  entries: [FineGrainedEntry],
  policy: PermissionsPolicy
) throws {
  // The baseline has exactly one service object per table
  let grouped = OrderedDictionary(grouping: entries, by: \.fineGrained.tableName)
  for (_, rows) in grouped {
    let service = rows[0].fineGrained
    let table = try fineGrainedTable(service.tableName)
    try db.execute(service.ddl)
    try validateFineGrainedWrites(db, tableName: service.tableName)
    let lookup = try prepareFineGrainedLookup(db, tableName: service.tableName)
    for row in rows {
      try insertFineGrained(
        db, table: table, grant: row.grant, category: row.category, policy: policy)
      guard
        let saved = try lookup(row.grant, row.category),
        saved.authValue == row.grant.authValue,
        saved.authReason == policy.authorization.reason
      else {
        throw PermissionsError(
          "Could not verify TCC fine-grained insert: \(describeGrant(row.grant))"
        )
      }
    }
  }
}

private func applyPlan(
  _ plan: Plan,
  baseline: Baseline,
  policy: PermissionsPolicy
) throws {
  try plan.db.transaction(.immediate) {
    try compareSchema(plan.db, baseline: baseline)
    try plan.reset.clear()
    let lastModified = unixSeconds()
    for grant in plan.seed {
      let key = grantKey(grant)
      try insertAccess(plan.db, grant: grant, key: key, lastModified: lastModified, policy: policy)
      guard
        let saved = try plan.lookup(key).exact,
        matches(saved, grant, policy: policy),
        saved.authReason == policy.authorization.reason,
        saved.policyId == nil,
        saved.lastModified == lastModified
      else {
        throw PermissionsError("Could not verify TCC insert: \(describeGrant(grant))")
      }
    }
    try applyFineGrainedSeeds(plan.db, entries: plan.fineGrainedSeed, policy: policy)
  }
}

private func backupPlans(_ plans: [Plan], uid: String, policy: PermissionsPolicy) throws {
  let backup = (policy.backups as NSString).appendingPathComponent(isoBackupTimestamp())
  try FileManager.default.createDirectory(
    atPath: backup,
    withIntermediateDirectories: true,
    attributes: [.posixPermissions: Int(backupDirectoryMode)]
  )
  _ = chmod(backup, backupDirectoryMode)
  for plan in plans {
    let filename = plan.path == policy.databases.system ? "system.db" : "user-\(uid).db"
    let destination = (backup as NSString).appendingPathComponent(filename)
    // Reserve a private destination before SQLite opens the backup
    try FileDescriptor.open(
      FilePath(destination), .writeOnly, options: [.create, .exclusiveCreate],
      permissions: [.ownerRead, .ownerWrite]
    ).close()
    let target = try openDatabase(path: destination, readonly: false)
    try plan.db.backup(usingConnection: target).step()
  }
  writeStdout("TCC backups: \(backup)")
}

private func refreshDaemons(
  committed: [String],
  uid: String,
  policy: PermissionsPolicy
) async throws {
  // Leave already committed rows intact if a daemon refresh fails
  let owners = committed.map { $0 == policy.databases.system ? rootUid : uid }
  for owner in owners {
    let pids = try await findDaemons(uid: owner)
    if !pids.status.isSuccess && pids.status != .exited(1) {
      let detail = pids.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
      throw PermissionsError(
        "TCC committed, but could not find the daemon for UID \(owner): \(detail)"
      )
    }
    let values = readPids(pids.stdout)
    if !values.isEmpty {
      do {
        try await runCommand(["/bin/kill", "-TERM"] + values)
      } catch {
        throw PermissionsError(
          "TCC committed, but daemon refresh failed for UID \(owner): \(error.localizedDescription)"
        )
      }
    }
  }
}

private func applyChanges(
  plans: [Plan],
  uid: String,
  baseline: Baseline,
  backup: Bool,
  policy: PermissionsPolicy
) async throws {
  let pending = plans.filter { plan in
    !plan.seed.isEmpty
      || !plan.fineGrainedSeed.isEmpty
      || plan.reset.count > 0
      || plan.reset.fineGrainedCount > 0
  }
  if pending.isEmpty { return }
  for plan in pending { try plan.reset.verify() }
  if backup { try backupPlans(pending, uid: uid, policy: policy) }

  var committed: [String] = []
  for plan in pending {
    do {
      try applyPlan(plan, baseline: baseline, policy: policy)
    } catch {
      let previous =
        committed.isEmpty
        ? "No TCC database committed"
        : "Already committed: \(committed.joined(separator: ", "))"
      throw PermissionsError(
        "\(plan.path): \(error.localizedDescription). \(previous). Daemons not refreshed"
      )
    }
    committed.append(plan.path)
    let removed = plan.reset.count + plan.reset.fineGrainedCount
    let seeded = plan.seed.count + plan.fineGrainedSeed.count
    writeStdout(
      "\(plan.path): removed \(removed) local TCC decisions; seeded \(seeded) declared rows"
    )
  }
  try await refreshDaemons(committed: committed, uid: uid, policy: policy)
  writeStdout("Stored TCC decisions changed. Running apps may need relaunching")
}
