import Foundation
import SQLite

func openDatabase(path: String, readonly: Bool) throws -> Connection {
  // SQLite.swift normally creates missing files on write. Only open existing stores
  let url = URL(filePath: path, directoryHint: .notDirectory)
  let db = try Connection(
    .uri(url.absoluteString, parameters: [.mode(readonly ? .readOnly : .readWrite)]),
    readonly: readonly
  )
  if !readonly {
    db.foreignKeys = true
    guard db.foreignKeys else {
      throw PermissionsError("\(path): could not enable SQLite foreign keys")
    }
  }
  return db
}

struct StoredDecision {
  let exact: Access?
  let overlap: Bool
  let managed: Bool

  var local: Access? { exact?.policyId == nil ? exact : nil }
  var isBlocked: Bool { exact != nil || overlap || managed }

  func matches(_ grant: Grant, policy: PermissionsPolicy) -> Bool {
    !overlap && !managed && exact?.matches(grant, policy: policy) == true
  }
}

struct FineGrainedDecision {
  let authValue: Int
  let authReason: Int

  func matches(_ grant: Grant, policy: PermissionsPolicy) -> Bool {
    authValue == grant.authValue && authReason == policy.authorization.reason
  }
}

let accessTable = Table(accessTableName, database: "main")
private let overridesTableName = "managed_overrides"
private let overrides = Table(overridesTableName, database: "main")
private let service = SQLite.Expression<String>("service")
private let client = SQLite.Expression<String>("client")
private let clientType = SQLite.Expression<Int>("client_type")
private let authValue = SQLite.Expression<Int>("auth_value")
private let authReason = SQLite.Expression<Int>("auth_reason")
private let authVersion = SQLite.Expression<Int>("auth_version")
private let csreq = SQLite.Expression<Data?>("csreq")
private let policyID = SQLite.Expression<Int?>("policy_id")
private let identifierType = SQLite.Expression<Int?>("indirect_object_identifier_type")
private let identifier = SQLite.Expression<String>("indirect_object_identifier")
private let codeIdentity = SQLite.Expression<Data?>("indirect_object_code_identity")
private let flags = SQLite.Expression<Int?>("flags")
private let modified = SQLite.Expression<Int64>("last_modified")
private let category = SQLite.Expression<String>("category")
private let categoryType = SQLite.Expression<Int>("category_type")

func fineGrainedTable(_ name: String) throws -> Table {
  guard name.wholeMatch(of: /fine_grained_table_[A-Za-z0-9_]+/) != nil else {
    throw PermissionsError("Invalid TCC fine-grained table name: \(name)")
  }
  return Table(name, database: "main")
}

typealias AccessLookup = (GrantKey) throws -> StoredDecision
typealias FineGrainedLookup = (Grant, String) throws -> FineGrainedDecision?

func prepareLookup(
  _ db: Connection, baseline: Baseline, policyOnly: Bool = false
) throws -> AccessLookup {
  let rows = accessTable.select(
    authValue, authReason, authVersion, csreq, policyID, identifierType, identifier, codeIdentity,
    flags, modified)
  let decisions = policyOnly ? rows.filter(policyID != nil) : rows
  let hasOverrides = try !db.schema.objectDefinitions(name: overridesTableName, type: .table)
    .isEmpty

  func hasManagedOverride(_ key: GrantKey) throws -> Bool {
    guard hasOverrides else { return false }
    // Managed overrides also cover composed services, independent of the target
    let services = [key.service] + (baseline.compositionParents[key.service] ?? [])
    return try db.scalar(
      overrides.filter(client == key.client && clientType == key.clientType)
        .filter(services.contains(service)).exists)
  }

  return { key in
    var query = decisions.filter(service == key.service)
      .filter(client == key.client && clientType == key.clientType)
    if key.target != tccNoTarget {
      query = query.filter([key.target, tccAnyTarget, tccNoTarget].contains(identifier))
    }
    let matches = try db.prepareRowIterator(query)
    var exact: Access?
    var overlap = false
    while let row = try matches.failableNext() {
      let target = try row.get(identifier)
      if target != key.target {
        overlap = true
      } else if exact == nil {
        exact = try Access(
          authValue: row.get(authValue), authReason: row.get(authReason),
          authVersion: row.get(authVersion), csreq: row.get(csreq), policyId: row.get(policyID),
          indirectObjectIdentifierType: row.get(identifierType),
          indirectObjectCodeIdentity: row.get(codeIdentity), flags: row.get(flags),
          lastModified: row.get(modified))
      }
      if exact != nil && overlap { break }
    }
    return StoredDecision(exact: exact, overlap: overlap, managed: try hasManagedOverride(key))
  }
}

func prepareFineGrainedLookup(
  _ db: Connection, tableName: String
) throws -> FineGrainedLookup {
  let table = try fineGrainedTable(tableName)
  guard try !db.schema.objectDefinitions(name: tableName, type: .table).isEmpty else {
    return { _, _ in nil }
  }
  let rows = table.select(authValue, authReason)
    .filter(categoryType == TCCIndirectObjectTypes.dataContainerOwnerIdentifier)
    .filter(identifier == tccNoTarget)
  return { grant, value in
    let query = rows.filter(service == grant.service && category == value)
      .filter(client == grant.client.identifier && clientType == grant.client.type.rawValue)
    guard let row = try db.pluck(query) else { return nil }
    return try FineGrainedDecision(authValue: row.get(authValue), authReason: row.get(authReason))
  }
}

struct AccessReset {
  let count: Int
  let fineGrainedCount: Int
  let verify: () throws -> Void
  let clear: () throws -> Void
}

private struct FineGrainedReset {
  let name: String
  let table: Table
  let removable: Table
  let orphans: Table
  let preservedCount: Int
  let removableCount: Int

  init(_ db: Connection, name: String) throws {
    let table = try fineGrainedTable(name)
    let parent = accessTable
    let sameClient = parent[client] == table[client] && parent[clientType] == table[clientType]
    let sameTarget = parent[service] == table[service] && parent[identifier] == table[identifier]
    let match = sameClient && sameTarget
    let removable = table.join(.leftOuter, parent, on: match).filter(parent[policyID] == nil)
    // QueryType.exists returns a standalone SELECT, not a correlated predicate
    let query = parent.filter(match).expression
    let orphan = SQLite.Expression<Bool>("NOT EXISTS (\(query.template))", query.bindings)
    self.name = name
    self.table = table
    self.removable = removable
    self.orphans = table.filter(orphan)
    self.removableCount = try db.scalar(removable.count)
    self.preservedCount = try db.scalar(table.count) - removableCount
  }

  func clear(_ db: Connection) throws {
    try db.run(orphans.delete())
    guard try db.scalar(table.count) == preservedCount, try db.scalar(removable.count) == 0 else {
      throw PermissionsError("TCC reset did not remove the previewed rows in \(name)")
    }
  }
}

func prepareReset(_ db: Connection, baseline: Baseline) throws -> AccessReset {
  func readVersion() throws -> Int64 {
    guard let version = try db.scalar("PRAGMA main.data_version") as? Int64 else {
      throw PermissionsError("\(db): missing SQLite data version")
    }
    return version
  }

  let before = try readVersion()
  let local = accessTable.filter(policyID == nil)
  let count = try db.scalar(local.count)
  let targets = try db.schema.objectDefinitions(type: .table)
    .filter { baseline.fineGrainedTables[$0.name] != nil }
    .map { try FineGrainedReset(db, name: $0.name) }
  func verify() throws {
    if try readVersion() != before {
      throw PermissionsError("TCC changed since preview. Review the reset again")
    }
  }
  return AccessReset(
    count: count, fineGrainedCount: targets.reduce(0) { $0 + $1.removableCount }, verify: verify,
    clear: {
      try verify()
      guard try db.run(local.delete()) == count else {
        throw PermissionsError("TCC reset did not remove the previewed rows")
      }
      for target in targets { try target.clear(db) }
    })
}

private func validateTableColumns(
  _ db: Connection, tableName: String, expected: [any Expressible]
) throws {
  // table_info omits generated columns and loses the original default expression
  let columns = try db.prepareRowIterator(
    "SELECT name, \"notnull\", dflt_value FROM pragma_table_xinfo(?, 'main') WHERE hidden = 0",
    bindings: tableName)
  var required = Set(expected.lazy.map { $0.expression.template })
  while let column = try columns.failableNext() {
    let name = try column.get(SQLite.Expression<String>("name"))
    let quoted = SQLite.Expression<Void>(name.lowercased()).template
    if required.remove(quoted) != nil { continue }
    guard try column.get(SQLite.Expression<Bool>("notnull")) else { continue }
    let value = try column.get(SQLite.Expression<String?>("dflt_value"))
    if value == nil || value?.wholeMatch(of: /(?i)[\s()]*null[\s()]*/) != nil {
      throw PermissionsError("\(db): \(tableName).\(name) requires a value with no usable default")
    }
  }
  if let missing = required.min() {
    throw PermissionsError("\(db): \(tableName).\(missing) is not a writable column")
  }
}

func validateWrites(_ db: Connection) throws {
  try validateTableColumns(
    db, tableName: accessTableName,
    expected: [
      service, client, clientType, authValue, authReason, authVersion, csreq, policyID,
      identifierType, identifier, codeIdentity, flags, modified,
    ])
}

func validateFineGrainedWrites(_ db: Connection, tableName: String) throws {
  try validateTableColumns(
    db, tableName: tableName,
    expected: [
      service, category, categoryType, client, clientType, authValue, authReason, identifier,
    ])
}

func insertAccess(
  _ db: Connection, grant: Grant, key: GrantKey, lastModified: Int64, policy: PermissionsPolicy
) throws {
  try db.run(
    accessTable.insert(
      service <- key.service, client <- key.client, clientType <- key.clientType,
      authValue <- grant.authValue, authReason <- policy.authorization.reason,
      authVersion <- grant.authVersion, csreq <- grant.client.requirement?.data, policyID <- nil,
      identifierType <- grant.targetType, identifier <- key.target,
      codeIdentity <- grant.target?.requirement, flags <- policy.authorization.flags,
      modified <- lastModified))
}

func insertFineGrained(
  _ db: Connection, table: Table, grant: Grant, category value: String, policy: PermissionsPolicy
) throws {
  try db.run(
    table.insert(
      service <- grant.service, category <- value,
      categoryType <- TCCIndirectObjectTypes.dataContainerOwnerIdentifier,
      client <- grant.client.identifier, clientType <- grant.client.type.rawValue,
      authValue <- grant.authValue, authReason <- policy.authorization.reason,
      identifier <- tccNoTarget))
}
