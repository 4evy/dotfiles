import Algorithms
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

  var removalCount: Int { reset.count + reset.fineGrainedCount }
  var seedCount: Int { seed.count + fineGrainedSeed.count }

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
private let lsofAbsolutePathPrefix = lsofPathField + "/"
private let rootUid = "0"
private let screenCaptureService = tccServicePrefix + TCCService.screenCapture

private func findDaemons(uid: String) async throws -> CommandResult {
  try await runCommand(["/usr/bin/pgrep", "-u", uid, "-x", tccDaemonName], check: false)
}

private func readPids(_ stdout: String) -> [String] {
  stdout.split(whereSeparator: \.isWhitespace).map(String.init)
}

private func unixSeconds() -> Int64 {
  Int64(floor(Date().timeIntervalSince1970))
}

func userTccDatabase(account: LocalAccount, policy: PermissionsPolicy) async throws -> String {
  let traditional = policy.databases.user.replacingOccurrences(of: "{home}", with: account.home)
  // Discover the user daemon's open file rather than assume a container path
  let process = try await findDaemons(uid: account.uid)
  for pid in readPids(process.stdout) {
    let handles = try await runCommand(
      ["/usr/sbin/lsof", "-a", "-p", pid, "-F\(lsofPathField)"]).stdout
    var matches = handles.lazy.split(separator: "\n").filter { line in
      line.hasPrefix(lsofAbsolutePathPrefix) && line.hasSuffix(policy.databases.suffix)
    }.makeIterator()
    if let path = matches.next(), matches.next() == nil {
      return String(path.dropFirst(lsofPathField.count))
    }
  }
  if FileManager.default.fileExists(atPath: traditional) {
    return traditional
  }
  throw PermissionsError("No existing user TCC database found. Log in as the target user first")
}

private func partitionGrants(
  _ grants: [Grant],
  baseline: Baseline
) throws -> (accessEntries: [AccessEntry], fineGrainedEntries: [FineGrainedEntry]) {
  var accessEntries: [AccessEntry] = []
  var fineGrainedEntries: [FineGrainedEntry] = []
  var parentKeys = Set<GrantKey>()

  for grant in grants {
    guard let fineGrained = baseline.fineGrained[grant.service],
      !fineGrained.supportsCoarse || grant.target != nil
    else {
      accessEntries.append(AccessEntry(grant: grant, syntheticParent: false))
      continue
    }
    guard
      fineGrained.schemaType == textIdFineGrainedSchema,
      !fineGrained.supportsCoarse,
      let target = grant.target
    else {
      throw PermissionsError(
        "Unsupported fine-grained TCC grant configuration: \(grant)"
      )
    }
    var parentGrant = grant
    parentGrant.target = nil
    let parentKey = parentGrant.key
    if parentKeys.insert(parentKey).inserted {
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

private struct Review {
  var accounted = 0
  var different = 0
  var blocked = 0

  mutating func check<Row>(_ grant: Grant, local: Row?, matches: (Row) -> Bool) {
    // A mismatched local row is a difference, not also an extra row
    if let local {
      accounted += 1
      if matches(local) { return }
    }
    different += 1
    writeStdout("Declared decision differs: \(grant)")
  }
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
  var review = Review()
  for entry in accessEntries {
    let grant = entry.grant
    let key = grant.key
    if try policyLookup(key).isBlocked {
      if !entry.syntheticParent { review.blocked += 1 }
      continue
    }
    guard mode == .check else {
      plan.seed.append(grant)
      continue
    }
    review.check(grant, local: try plan.lookup(key).local) {
      $0.matches(grant, policy: policy) && $0.authReason == policy.authorization.reason
    }
  }

  var lookups: [String: FineGrainedLookup] = [:]
  func lookup(for table: String) throws -> FineGrainedLookup {
    if let cached = lookups[table] { return cached }
    let prepared = try prepareFineGrainedLookup(plan.db, tableName: table)
    lookups[table] = prepared
    return prepared
  }

  for entry in fineGrainedEntries {
    if try policyLookup(entry.parentKey).isBlocked {
      review.blocked += 1
      continue
    }
    guard mode == .check else {
      plan.fineGrainedSeed.append(entry)
      continue
    }
    let read = try lookup(for: entry.fineGrained.tableName)
    let parent = try plan.lookup(entry.parentKey).local
    let saved = try read(entry.grant, entry.category)
    review.check(entry.grant, local: parent == nil ? nil : saved) {
      $0.matches(entry.grant, policy: policy)
    }
  }

  if mode == .check {
    let extra = plan.removalCount - review.accounted
    writeStdout(
      "\(plan.path): \(review.different) declared decisions differ, \(extra) extra local decisions"
    )
    return review.different + extra
  }
  if mode == .dryRun {
    for grant in chain(plan.seed, plan.fineGrainedSeed.lazy.map(\.grant)) {
      writeStdout("TCC grant: \(grant)")
    }
  }
  writeStdout(
    "\(plan.path): reset would remove \(plan.removalCount) local decisions and seed "
      + "\(plan.seedCount) declared rows; \(review.blocked) declarations covered or blocked by policy"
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
    try captures.compactMap { grant, lookup in
      try lookup(grant.key).matches(grant, policy: policy) ? grant.client : nil
    }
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
        saved.matches(row.grant, policy: policy)
      else {
        throw PermissionsError(
          "Could not verify TCC fine-grained insert: \(row.grant)"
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
      let key = grant.key
      try insertAccess(plan.db, grant: grant, key: key, lastModified: lastModified, policy: policy)
      guard
        let saved = try plan.lookup(key).local,
        saved.matches(grant, policy: policy),
        saved.authReason == policy.authorization.reason,
        saved.lastModified == lastModified
      else {
        throw PermissionsError("Could not verify TCC insert: \(grant)")
      }
    }
    try applyFineGrainedSeeds(plan.db, entries: plan.fineGrainedSeed, policy: policy)
  }
}

private func backupPlans(_ plans: [Plan], uid: String, policy: PermissionsPolicy) throws {
  let backup = FilePath(policy.backups).appending(isoBackupTimestamp())
  try FileManager.default.createDirectory(
    atPath: backup.string,
    withIntermediateDirectories: true,
    attributes: [.posixPermissions: Int(backupDirectoryMode)]
  )
  _ = chmod(backup.string, backupDirectoryMode)
  for plan in plans {
    let filename = plan.path == policy.databases.system ? "system.db" : "user-\(uid).db"
    let destination = backup.appending(filename)
    // Reserve a private destination before SQLite opens the backup
    try FileDescriptor.open(
      destination, .writeOnly, options: [.create, .exclusiveCreate],
      permissions: [.ownerRead, .ownerWrite]
    ).close()
    let target = try openDatabase(path: destination.string, readonly: false)
    try plan.db.backup(usingConnection: target).step()
  }
  writeStdout("TCC backups: \(backup.string)")
}

private func refreshDaemons(
  committed: [String],
  uid: String,
  policy: PermissionsPolicy
) async throws {
  // Leave already committed rows intact if a daemon refresh fails
  for path in committed {
    let owner = path == policy.databases.system ? rootUid : uid
    let pids = try await findDaemons(uid: owner)
    if !pids.status.isSuccess && pids.status != .exited(1) {
      let detail = pids.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
      throw PermissionsError(
        "TCC committed, but could not find the daemon for UID \(owner): \(detail)"
      )
    }
    let values = readPids(pids.stdout)
    guard !values.isEmpty else { continue }
    do {
      try await runCommand(["/bin/kill", "-TERM"] + values)
    } catch {
      throw PermissionsError(
        "TCC committed, but daemon refresh failed for UID \(owner): \(error.localizedDescription)"
      )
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
  let pending = plans.filter { $0.seedCount > 0 || $0.removalCount > 0 }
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
    writeStdout(
      "\(plan.path): removed \(plan.removalCount) local TCC decisions; seeded \(plan.seedCount) declared rows"
    )
  }
  try await refreshDaemons(committed: committed, uid: uid, policy: policy)
  writeStdout("Stored TCC decisions changed. Running apps may need relaunching")
}
