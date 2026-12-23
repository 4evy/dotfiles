import Darwin
import Foundation
import MachO
import PrivateFiles
import SQLite
import TCCProtocol

private let tccdBinaryPath = "/System/Library/PrivateFrameworks/TCC.framework/Support/tccd"
private let scratchDirectoryMode: mode_t = 0o700

private let chainedStartsOffset = 4  // dyld_chained_fixups_header.starts_offset
private let wordSize = MemoryLayout<UInt32>.size
private let pageZeroName = Array("__PAGEZERO".utf8)
private let stringTerminator: UInt8 = 0
private let executableOnlyCommandCount = 3  // __PAGEZERO, LC_MAIN, LC_LOAD_DYLINKER
private let unsupportedEntryPoints: Set<UInt32> = [
  UInt32(LC_ROUTINES), UInt32(LC_ROUTINES_64), UInt32(LC_UNIXTHREAD), UInt32(LC_THREAD),
]

private let textIdFineGrainedSchema = 1

private func requireLayout(_ ok: Bool) throws {
  if !ok {
    throw PermissionsError("Unsupported layout for the installed tccd executable")
  }
}

// Only the universal header and architecture records are big-endian
private func load<T: BitwiseCopyable>(_ type: T.Type, from bytes: [UInt8], at offset: Int) throws
  -> T
{
  try requireLayout(offset >= 0 && offset <= bytes.count - MemoryLayout<T>.size)
  return bytes.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: type) }
}

private func readArm64eImage() throws -> [UInt8] {
  let universal = try Data(contentsOf: URL(filePath: tccdBinaryPath), options: .mappedIfSafe)
  return try universal.withUnsafeBytes { bytes in
    let headerSize = MemoryLayout<fat_header>.size
    let stride = MemoryLayout<fat_arch>.stride
    try requireLayout(bytes.count >= headerSize)
    let header = bytes.loadUnaligned(as: fat_header.self)
    let count = Int(header.nfat_arch.bigEndian)
    try requireLayout(
      header.magic.bigEndian == FAT_MAGIC && headerSize + count * stride <= bytes.count)
    var slice: Range<Int>?
    for i in 0..<count {
      let arch = bytes.loadUnaligned(fromByteOffset: headerSize + i * stride, as: fat_arch.self)
      guard arch.cputype.bigEndian == CPU_TYPE_ARM64,
        arch.cpusubtype.bigEndian & Int32(bitPattern: ~CPU_SUBTYPE_MASK) == CPU_SUBTYPE_ARM64E
      else { continue }
      let start = Int(arch.offset.bigEndian)
      let end = start + Int(arch.size.bigEndian)
      try requireLayout(slice == nil && end <= bytes.count)
      slice = start..<end
    }
    guard let slice else {
      throw PermissionsError("Unsupported layout for the installed tccd executable")
    }
    return Array(bytes[slice])
  }
}

private func findBootstrapSql(_ strings: ArraySlice<UInt8>) throws -> String? {
  // TCCDMainDatabase.init passes this SQL to initWithDatabasePath:initialSQL:
  // The unique C-string marker is a heuristic, not a stable Apple interface
  let adminTable = "CREATE TABLE IF NOT EXISTS admin ".utf8
  let accessTable = "CREATE TABLE IF NOT EXISTS access ("
  var ddl: String?
  for string in strings.lazy.split(separator: stringTerminator)
  where string.starts(with: adminTable) {
    try requireLayout(string.endIndex < strings.endIndex)
    guard let candidate = String(bytes: string, encoding: .utf8), candidate.contains(accessTable)
    else {
      continue
    }
    try requireLayout(ddl == nil)
    ddl = candidate
  }
  return ddl
}

private func inspectSegment(
  _ image: [UInt8],
  offset: Int,
  size: Int,
  commandsEnd: Int
) throws -> String? {
  let segmentSize = MemoryLayout<segment_command_64>.size
  let sectionSize = MemoryLayout<section_64>.size
  try requireLayout(size >= segmentSize)
  let segment = try load(segment_command_64.self, from: image, at: offset)
  let count = Int(segment.nsects)
  try requireLayout(segmentSize + count * sectionSize == size)
  var ddl: String?
  for i in 0..<count {
    let entry = offset + segmentSize + i * sectionSize
    let section = try load(section_64.self, from: image, at: entry)
    let name = withUnsafeBytes(of: section.sectname) {
      String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self)
    }
    let type = section.flags & UInt32(SECTION_TYPE)
    try requireLayout(
      type != S_MOD_INIT_FUNC_POINTERS
        && type != S_INIT_FUNC_OFFSETS
        && name != "__objc_nlclslist"
        && name != "__objc_nlcatlist"
    )
    if name != "__cstring" { continue }
    let start = Int(section.offset)
    try requireLayout(
      start >= commandsEnd && start <= image.count && section.size <= UInt64(image.count - start))
    let length = Int(section.size)
    if let candidate = try findBootstrapSql(image[start..<(start + length)]) {
      try requireLayout(ddl == nil)
      ddl = candidate
    }
  }
  return ddl
}

private func removePageZeroFixups(
  _ image: inout [UInt8],
  fixups: Int,
  segments: Int
) throws {
  let starts = fixups + Int(try load(UInt32.self, from: image, at: fixups + chainedStartsOffset))
  let firstSegment = starts + wordSize
  let startsEnd = firstSegment + wordSize * segments
  try requireLayout(startsEnd <= image.count)
  let segCount = try load(UInt32.self, from: image, at: starts)
  let firstOffset = try load(UInt32.self, from: image, at: firstSegment)
  try requireLayout(segCount == UInt32(segments) && firstOffset == 0)
  // dyld_chained_starts_in_image.seg_info_offset is indexed by load-command order
  image.withUnsafeMutableBytes { bytes in
    let base = bytes.baseAddress!
    memmove(base + firstSegment, base + firstSegment + wordSize, (segments - 1) * wordSize)
    bytes.storeBytes(of: segCount - 1, toByteOffset: starts, as: UInt32.self)
    bytes.storeBytes(of: 0, toByteOffset: startsEnd - wordSize, as: UInt32.self)
  }
}

private func makeInitializerBundle() throws -> (image: [UInt8], ddl: String) {
  var image = try readArm64eImage()
  var header = try load(mach_header_64.self, from: image, at: 0)
  try requireLayout(header.magic == MH_MAGIC_64 && header.filetype == MH_EXECUTE)
  let headerSize = MemoryLayout<mach_header_64>.size
  let end = headerSize + Int(header.sizeofcmds)
  try requireLayout(end <= image.count)

  var fixups = 0
  var dst = headerSize
  var offset = headerSize
  var segments = 0
  var ddl: String? = nil
  var stripped = Set<UInt32>()

  for _ in 0..<header.ncmds {
    let record = try load(load_command.self, from: image, at: offset)
    let command = record.cmd
    let size = Int(record.cmdsize)
    try requireLayout(size >= MemoryLayout<load_command>.size && offset + size <= end)
    // Reject load-time entry points rather than accidentally running daemon setup
    try requireLayout(!unsupportedEntryPoints.contains(command))

    var pageZero = false
    if command == LC_SEGMENT_64 {
      if let sql = try inspectSegment(image, offset: offset, size: size, commandsEnd: end) {
        try requireLayout(ddl == nil)
        ddl = sql
      }
      pageZero = image[(offset + MemoryLayout<load_command>.size)...].starts(with: pageZeroName)
      try requireLayout(!pageZero || segments == 0)
      segments += 1
    }
    if command == LC_DYLD_CHAINED_FIXUPS {
      try requireLayout(size >= MemoryLayout<linkedit_data_command>.size)
      fixups = Int(try load(linkedit_data_command.self, from: image, at: offset).dataoff)
    }
    if pageZero || command == LC_MAIN || command == LC_LOAD_DYLINKER {
      try requireLayout(stripped.insert(command).inserted)
    } else {
      if dst != offset {
        image.withUnsafeMutableBytes { bytes in
          let base = bytes.baseAddress!
          _ = memmove(base + dst, base + offset, size)
        }
      }
      dst += size
    }
    offset += size
  }

  guard let resolvedDdl = ddl else {
    throw PermissionsError("Unsupported layout for the installed tccd executable")
  }
  try requireLayout(
    stripped.count == executableOnlyCommandCount
      && offset == end
      && fixups >= end
      && fixups + chainedStartsOffset + wordSize <= image.count
  )
  try removePageZeroFixups(&image, fixups: fixups, segments: segments)
  for i in dst..<end {
    image[i] = 0
  }
  header.filetype = UInt32(MH_BUNDLE)
  header.ncmds -= UInt32(stripped.count)
  header.sizeofcmds = UInt32(dst - headerSize)
  header.flags &= ~UInt32(MH_PIE)
  image.withUnsafeMutableBytes { $0.storeBytes(of: header, as: mach_header_64.self) }
  return (image, resolvedDdl)
}

private func runWorker(root: String, argv: [String]) async throws {
  let result = try await runCommand(
    argv, check: false, timeout: .seconds(15), workerDirectory: root)
  if !result.status.isSuccess {
    let detail = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
    throw PermissionsError("TCC baseline worker failed (\(result.status)): \(detail)")
  }
}

private func resolveWorkerExecutable() -> String {
  if let explicit = ProcessInfo.processInfo.environment["DOTFILES_TCC_WORKER"], !explicit.isEmpty {
    return explicit
  }
  let sibling = executableDirectory.appending(path: "dotfiles-tcc-worker").path
  if FileManager.default.fileExists(atPath: sibling) {
    return sibling
  }
  return
    executableDirectory
    .appendingPathComponent("../libexec/dotfiles-tcc-worker")
    .standardizedFileURL.path
}

private func createScratchDirectory() throws -> String {
  var template = Array("/private/tmp/dotfiles-tcc-schema.XXXXXX".utf8CString)
  guard let created = template.withUnsafeMutableBufferPointer({ mkdtemp($0.baseAddress) }) else {
    throw PermissionsError(
      "Could not create temporary TCC schema directory: \(String(cString: strerror(errno)))"
    )
  }
  let path = String(cString: created)
  _ = chmod(path, scratchDirectoryMode)
  return path
}

struct FineGrainedService {
  let service: String
  let tableName: String
  let schemaType: Int
  let supportsCoarse: Bool
  let ddl: String
  let catalogSql: String
}

struct Baseline {
  let version: Int
  let catalog: [ObjectDefinition]
  let fineGrained: [String: FineGrainedService]
  let fineGrainedTables: [String: FineGrainedService]
  let compositionParents: [String: [String]]
}

private func readCatalog(_ db: Connection) throws -> (version: Int, catalog: [ObjectDefinition]) {
  let key = SQLite.Expression<String>("key")
  let value = SQLite.Expression<Int?>("value")
  let admin = Table("admin", database: "main")
  guard let version = try db.scalar(admin.filter(key == "version").select(value)), version > 0
  else {
    throw PermissionsError("\(db): invalid TCC schema version")
  }
  return (version, try db.schema.objectDefinitions())
}

private func resolveCompositionParents(_ direct: [String: String]) throws -> [String: [String]] {
  var resolved: [String: [String]] = [:]
  for service in direct.keys {
    var chain: [String] = []
    var seen: Set<String> = [service]
    var current = direct[service]
    while let parent = current {
      if seen.contains(parent) {
        throw PermissionsError("Cyclic TCC service composition detected at \(service)")
      }
      seen.insert(parent)
      chain.append(parent)
      current = direct[parent]
    }
    resolved[service] = chain
  }
  return resolved
}

private func prepareFineGrainedServices(
  _ db: Connection,
  entries: [WorkerMetadata.FineGrainedEntry],
  forWrite: Bool
) throws -> (
  fineGrained: [String: FineGrainedService],
  fineGrainedTables: [String: FineGrainedService]
) {
  let scratch = try Connection(.inMemory)
  try db.backup(usingConnection: scratch).step()
  scratch.foreignKeys = true

  var fineGrained: [String: FineGrainedService] = [:]
  var fineGrainedTables: [String: FineGrainedService] = [:]
  for entry in entries {
    _ = try fineGrainedTable(entry.tableName)
    try scratch.execute(entry.ddl)
    guard
      let catalogSql = try scratch.schema.objectDefinitions(name: entry.tableName, type: .table)
        .first?.sql,
      !catalogSql.isEmpty
    else {
      throw PermissionsError("Native TCC fine-grained DDL did not create table \(entry.tableName)")
    }
    if forWrite && entry.schemaType == textIdFineGrainedSchema {
      try validateFineGrainedWrites(scratch, tableName: entry.tableName)
    }
    let service = FineGrainedService(
      service: entry.service,
      tableName: entry.tableName,
      schemaType: entry.schemaType,
      supportsCoarse: entry.supportsCoarse,
      ddl: entry.ddl,
      catalogSql: catalogSql
    )
    if fineGrained[service.service] != nil || fineGrainedTables[service.tableName] != nil {
      throw PermissionsError("Duplicate TCC fine-grained service metadata: \(service.service)")
    }
    fineGrained[service.service] = service
    fineGrainedTables[service.tableName] = service
  }
  return (fineGrained, fineGrainedTables)
}

func createBaseline(forWrite: Bool) async throws -> Baseline {
  #if !(os(macOS) && arch(arm64))
    throw PermissionsError("Native TCC schema initialization requires Apple Silicon macOS")
  #endif

  let (image, ddl) = try makeInitializerBundle()
  let root = try createScratchDirectory()
  defer { try? FileManager.default.removeItem(atPath: root) }

  let outputDir = (root as NSString).appendingPathComponent("out")
  try FileManager.default.createDirectory(atPath: outputDir, withIntermediateDirectories: false)
  _ = chmod(outputDir, scratchDirectoryMode)

  let dbPath = (outputDir as NSString).appendingPathComponent("TCC.db")
  let metadataPath = (outputDir as NSString).appendingPathComponent("metadata.json")
  let bundlePath = (root as NSString).appendingPathComponent("tccd.bundle")
  try writePrivateFile(bundlePath, bytes: image)

  try await runWorker(
    root: root,
    argv: [
      "/usr/bin/codesign",
      "--sign",
      "-",
      "--force",
      "--identifier",
      "local.dotfiles.tcc-schema",
      bundlePath,
    ]
  )

  let profile = """
    (version 1)
    (deny default)
    (allow file-read* (subpath "/System/Library") (subpath "/usr/lib") (subpath "\(root)"))
    (allow file-write* (subpath "\(outputDir)"))
    (allow sysctl-read)
    """
  let worker = resolveWorkerExecutable()
  try await runWorker(root: root, argv: [worker, profile, bundlePath, dbPath, ddl, metadataPath])

  let db = try openDatabase(path: dbPath, readonly: true)
  guard try db.integrityCheck().isEmpty, try !db.scalar(accessTable.exists) else {
    throw PermissionsError("Native TCC initializer did not produce a valid empty access table")
  }
  if forWrite {
    try validateWrites(db)
  }

  let metadataData = try Data(contentsOf: URL(fileURLWithPath: metadataPath))
  let metadata = try JSONDecoder().decode(WorkerMetadata.self, from: metadataData)
  let (fineGrained, fineGrainedTables) = try prepareFineGrainedServices(
    db,
    entries: metadata.fineGrained,
    forWrite: forWrite
  )
  let (version, catalog) = try readCatalog(db)
  return Baseline(
    version: version,
    catalog: catalog,
    fineGrained: fineGrained,
    fineGrainedTables: fineGrainedTables,
    compositionParents: try resolveCompositionParents(metadata.compositionParents)
  )
}

// Ignore whitespace between SQL tokens, not inside literals or quoted names
func normalizeSQL(_ sql: String?) -> String? {
  guard let sql else { return nil }
  let tokens = sql.matches(of: #/'([^']|'')*'|"([^"]|"")*"|`([^`]|``)*`|\[[^\]]*\]|\w+|[^\s]/#)
  return tokens.isEmpty ? nil : tokens.lazy.map { $0.output.0 }.joined(separator: "\0")
}

private func checkExtraCatalogObject(
  filename: String,
  object: ObjectDefinition,
  baseline: Baseline
) throws {
  if object.type == .trigger
    && (object.tableName.lowercased() == "access"
      || baseline.fineGrainedTables[object.tableName] != nil)
  {
    throw PermissionsError("\(filename): unexpected TCC trigger \(object.name)")
  }
  if object.type != .table { return }
  guard let expected = baseline.fineGrainedTables[object.name] else { return }
  if object.tableName != expected.tableName
    || normalizeSQL(object.sql) != normalizeSQL(expected.catalogSql)
  {
    throw PermissionsError(
      "\(filename): table \(object.name) differs from the fresh TCC fine-grained schema"
    )
  }
}

func compareSchema(_ db: Connection, baseline: Baseline) throws {
  let actual = try readCatalog(db)
  if actual.version < baseline.version {
    throw PermissionsError(
      "\(db.description): TCC schema \(actual.version) needs migration to \(baseline.version) by macOS"
    )
  }
  if actual.version > baseline.version {
    throw PermissionsError(
      "\(db.description): TCC schema \(actual.version) is newer than the installed tccd baseline \(baseline.version)"
    )
  }
  var live: [String: ObjectDefinition] = [:]
  for object in actual.catalog {
    live[object.name] = object
  }
  for expected in baseline.catalog {
    guard
      let object = live[expected.name],
      object.type == expected.type,
      object.tableName == expected.tableName,
      normalizeSQL(object.sql) == normalizeSQL(expected.sql)
    else {
      throw PermissionsError(
        "\(db.description): \(expected.type) \(expected.name) differs from the fresh TCC schema"
      )
    }
    live.removeValue(forKey: expected.name)
  }
  // This is a bootstrap comparison, not a full model of daemon startup DDL
  // Verify lazy fine-grained tables and reject triggers on managed tables
  for object in live.values {
    try checkExtraCatalogObject(filename: db.description, object: object, baseline: baseline)
  }
}
