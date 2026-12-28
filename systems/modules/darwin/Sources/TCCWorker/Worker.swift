import Darwin
import FFI
import JSONPath
import ObjectiveC
import PrivateFiles
import TCCProtocol

// Standalone disposable worker that enters the TCC sandbox before loading
// Foundation and the patched tccd bundle. Does not link Foundation or SQLite.

private struct WorkerError: Error, CustomStringConvertible {
  let message: String
  init(_ message: String) { self.message = message }
  var description: String { message }
}

@_extern(c, "sandbox_init")
private func initializeSandbox(
  profile: UnsafePointer<CChar>, flags: UInt64,
  error: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>
) -> Int32

@_extern(c, "sandbox_free_error")
private func freeSandboxError(_ error: UnsafeMutablePointer<CChar>)

// Private libsystem_sandbox filter IDs on macOS 27.3 (26C62) arm64e
private enum SandboxFilter: Int32 {
  case path = 1
  case globalName = 2
  case localName = 3
}

private let inlineSandboxProfile: UInt64 = 0
private let sandboxDenied: ffi_sarg = 1
private let sqliteOk: Int32 = 0
private let loadFlags: Int32 = RTLD_NOW | RTLD_LOCAL

private func enterSandbox(profile: String) throws {
  var errorBuf: UnsafeMutablePointer<CChar>? = nil
  let status = initializeSandbox(profile: profile, flags: inlineSandboxProfile, error: &errorBuf)
  guard status == 0 else {
    let detail = errorBuf.map { ": " + String(cString: $0) } ?? ""
    if let errorBuf { freeSandboxError(errorBuf) }
    throw WorkerError("Could not sandbox the TCC schema worker\(detail)")
  }

  try verifySandbox()
}

// sandbox_check(pid, operation, filter, ...) passes the name on the stack
// on Apple Silicon. Keep libffi's borrowed type descriptors alive for all probes
private func verifySandbox() throws {
  guard let handle = dlopen(nil, RTLD_NOW) else { throw WorkerError("Cannot open process image") }
  defer { dlclose(handle) }
  func symbol(_ name: String) throws -> UnsafeMutableRawPointer {
    guard let address = dlsym(handle, name) else { throw WorkerError("\(name) unavailable") }
    return address
  }
  let check = unsafeBitCast(try symbol("sandbox_check"), to: (@convention(c) () -> Void).self)
  let int = try symbol("ffi_type_sint32").assumingMemoryBound(to: ffi_type.self)
  let pointer = try symbol("ffi_type_pointer").assumingMemoryBound(to: ffi_type.self)
  var types: [UnsafeMutablePointer<ffi_type>?] = [int, pointer, int, pointer]
  try types.withUnsafeMutableBufferPointer { types in
    var cif = ffi_cif()
    guard ffi_prep_cif_var(&cif, FFI_DEFAULT_ABI, 3, 4, int, types.baseAddress) == FFI_OK else {
      throw WorkerError("Cannot prepare sandbox_check")
    }

    func call(
      _ pid: UnsafeMutableRawPointer, _ operation: UnsafeMutableRawPointer,
      _ filter: UnsafeMutableRawPointer, _ name: UnsafeMutableRawPointer
    ) -> ffi_sarg {
      var values: [UnsafeMutableRawPointer?] = [pid, operation, filter, name]
      var result: ffi_sarg = -1
      ffi_call(&cif, check, &result, &values)
      return result
    }

    var pid = getpid()
    func probe(
      _ operation: UnsafePointer<CChar>, _ filter: SandboxFilter, _ name: UnsafePointer<CChar>
    )
      -> ffi_sarg
    {
      var (op, kind, target) = (operation, filter.rawValue, name)
      return call(&pid, &op, &kind, &target)
    }

    func requireDenied(_ name: String, filter: SandboxFilter, operations: [String]) throws {
      for operation in operations where probe(operation, filter, name) != sandboxDenied {
        throw WorkerError("Sandbox did not deny \(operation) for \(name)")
      }
    }

    let machOperations = ["mach-lookup", "mach-register"]
    for name in ["com.apple.tccd", "com.apple.tccd.system"] {
      try requireDenied(name, filter: .globalName, operations: machOperations)
      try requireDenied(name, filter: .localName, operations: machOperations)
    }
    let fileOperations = ["file-read-data", "file-write-data"]
    for name in [
      "/Library/Application Support/com.apple.TCC/TCC.db",
      "/private/var/containers/Data/ProtectedSystem",
    ] {
      try requireDenied(name, filter: .path, operations: fileOperations)
    }
  }
}

private func loadImages(bundle: String) throws {
  for image in [
    "/System/Library/Frameworks/Foundation.framework/Versions/C/Foundation",
    bundle,
  ] {
    let handle = image.withCString { dlopen($0, loadFlags) }
    if handle != nil { continue }
    let detail = dlerror().map { String(cString: $0) } ?? "unknown error"
    throw WorkerError("Could not load \(image): \(detail)")
  }
}

// Describe messages without linking the classes or adding runtime conformances
@objc private protocol WorkerString {
  @objc(stringWithUTF8String:) static func string(utf8: UnsafePointer<CChar>) -> (any WorkerString)?
  @objc(UTF8String) var utf8String: UnsafePointer<CChar>? { get }
}

@objc private protocol WorkerFineGrainedConfig {
  @objc(fineGrainedDBTableName) var tableName: (any WorkerString)? { get }
  @objc(fineGrainedDBTableSchema) var tableSchema: UInt64 { get }
  var supportsCoarsePermission: Bool { get }
}

@objc private protocol WorkerService {
  static func allServices() -> (any WorkerServiceSet)?
  var name: (any WorkerString)? { get }
  var supportsFineGrainedPermission: Bool { get }
  var fineGrainedConfig: (any WorkerFineGrainedConfig)? { get }
  @objc(macos_compositionParentService) var compositionParent: (any WorkerService)? { get }
}

@objc private protocol WorkerServiceSet {
  var allObjects: (any WorkerServiceList)? { get }
}

@objc private protocol WorkerServiceList {
  var count: UInt64 { get }
  @objc(objectAtIndex:) func service(at index: UInt64) -> (any WorkerService)?
}

@objc private protocol WorkerDatabase {
  @objc(initWithDatabasePath:initialSQL:)
  init?(path: any WorkerString, initialSQL: any WorkerString)
  @objc(_createDatabase:initialSetup:)
  func create(at path: any WorkerString, initialSetup: any WorkerString) -> Int32
  func commit() -> Int32
  @objc(closeDatabase) func close()
  @objc(getInitialQueryForFineGrainedTableWithService:)
  func initialQuery(for service: any WorkerService) -> (any WorkerString)?
}

private func lookupClass(_ name: String) throws -> AnyClass {
  guard let cls: AnyClass = objc_lookUpClass(name) else {
    throw WorkerError("TCC schema class unavailable: \(name)")
  }
  return cls
}

private func checkMethod(
  _ cls: AnyClass,
  _ selector: Selector,
  _ expected: String,
  forwardingClass: AnyClass? = nil,
  isClass: Bool = false
) throws {
  func check(_ method: Method?) throws {
    guard let method, let encoding = method_getTypeEncoding(method),
      strcmp(encoding, expected) == 0
    else {
      throw WorkerError("Unsupported TCC schema method: \(selector)")
    }
  }

  try check(isClass ? class_getClassMethod(cls, selector) : class_getInstanceMethod(cls, selector))
  if let forwardingClass {
    try check(class_getInstanceMethod(forwardingClass, selector))
  }
}

private func readString(_ value: (any WorkerString)?, label: String) throws -> String {
  try withExtendedLifetime(value) {
    guard let raw = value?.utf8String else {
      throw WorkerError("Could not read TCC string: \(label)")
    }
    return String(cString: raw)
  }
}

private func collectMetadata(serviceClass: AnyClass, db: any WorkerDatabase) throws -> WorkerMetadata {
  guard let list = serviceClass.allServices?()?.allObjects else {
    throw WorkerError("Could not enumerate native TCC services")
  }
  var metadata = WorkerMetadata()
  for index in 0..<list.count {
    guard let entry = list.service(at: index) else { continue }
    let service = try readString(entry.name, label: "service")
    if let parent = entry.compositionParent {
      metadata.compositionParents[service] = try readString(parent.name, label: "\(service) parent")
    }
    guard entry.supportsFineGrainedPermission else { continue }
    guard let config = entry.fineGrainedConfig else {
      throw WorkerError("Missing fineGrainedConfig for \(service)")
    }
    guard let schemaType = Int(exactly: config.tableSchema) else {
      throw WorkerError("Invalid schema type for \(service)")
    }
    metadata.fineGrained.append(
      .init(
        service: service, tableName: try readString(config.tableName, label: "\(service) table"),
        schemaType: schemaType, supportsCoarse: config.supportsCoarsePermission,
        ddl: try readString(db.initialQuery(for: entry), label: "\(service) ddl")
      ))
  }
  return metadata
}

private func initializeDatabase(
  profile: String,
  bundle: String,
  path: String,
  ddl: String,
  metadataPath: String
) throws {
  #if !(os(macOS) && arch(arm64))
    throw WorkerError("TCC schema worker requires Apple Silicon macOS")
  #endif

  try enterSandbox(profile: profile)
  try loadImages(bundle: bundle)

  let main: AnyClass = try lookupClass("TCCDMainDatabase")
  let sqlite: AnyClass = try lookupClass("TCCDSQLDatabase")
  let serviceClass: AnyClass = try lookupClass("TCCDService")
  let fineGrainedClass: AnyClass = try lookupClass("TCCDFineGrainedServiceConfiguration")
  let stringClass: AnyClass = try lookupClass("NSString")

  // tccd arm64e, macOS 27.3 (26C62). Check runtime encodings on every private
  // class and selector because these Objective-C methods have no stable ABI
  let databaseClass: any WorkerDatabase.Type
  try checkMethod(main, #selector(databaseClass.init(path:initialSQL:)), "@32@0:8@16@24")
  try checkMethod(
    main, #selector(WorkerDatabase.create(at:initialSetup:)), "i32@0:8@16@24",
    forwardingClass: sqlite
  )
  try checkMethod(main, #selector(WorkerDatabase.commit), "i16@0:8", forwardingClass: sqlite)
  try checkMethod(main, #selector(WorkerDatabase.close), "v16@0:8", forwardingClass: sqlite)
  try checkMethod(main, #selector(WorkerDatabase.initialQuery(for:)), "@24@0:8@16")

  let objectGetter = "@16@0:8"
  let boolGetter = "B16@0:8"
  try checkMethod(serviceClass, #selector(serviceClass.allServices), objectGetter, isClass: true)
  try checkMethod(serviceClass, #selector(getter: WorkerService.name), objectGetter)
  try checkMethod(
    serviceClass, #selector(getter: WorkerService.supportsFineGrainedPermission), boolGetter)
  try checkMethod(serviceClass, #selector(getter: WorkerService.fineGrainedConfig), objectGetter)
  try checkMethod(serviceClass, #selector(getter: WorkerService.compositionParent), objectGetter)
  try checkMethod(
    fineGrainedClass, #selector(getter: WorkerFineGrainedConfig.tableName), objectGetter)
  try checkMethod(
    fineGrainedClass, #selector(getter: WorkerFineGrainedConfig.tableSchema), "Q16@0:8")
  try checkMethod(
    fineGrainedClass, #selector(getter: WorkerFineGrainedConfig.supportsCoarsePermission), boolGetter)

  // AnyClass supports dynamic class methods but not initializers. Give ARC
  // the checked class pointer as an Objective-C metatype for alloc/init
  databaseClass = unsafeBitCast(main, to: (any WorkerDatabase.Type).self)

  try ObjectiveC.autoreleasepool {
    guard let destination = stringClass.string?(utf8: path),
      let bootstrap = stringClass.string?(utf8: ddl)
    else {
      throw WorkerError("Could not marshal the TCC initializer inputs")
    }
    guard let db = databaseClass.init(path: destination, initialSQL: bootstrap) else {
      throw WorkerError("Could not initialize the TCC database object")
    }
    // The close block clears the handle only on sqlite3_close_v2 success
    // This void method exposes no status, so the parent checks the output
    defer { db.close() }

    // The SQL backing object can create or remove files around the given
    // path. Use only the sandbox's fresh destination, never a live database
    // On success it leaves BEGIN open. Commit uses sqlite3_exec("COMMIT")
    let status = db.create(at: destination, initialSetup: bootstrap)
    if status != sqliteOk {
      throw WorkerError("tccd database creation failed (\(status))")
    }
    let committed = db.commit()
    if committed != sqliteOk {
      throw WorkerError("tccd database commit failed (\(committed))")
    }
    let metadata = try collectMetadata(serviceClass: serviceClass, db: db)
    try writePrivateFile(metadataPath, bytes: JSONValueEncoder().encode(metadata).jsonBytes())
  }
}

@main
enum TCCWorkerMain {
  private static func fail(_ message: String) -> Never {
    (message + "\n").withCString { _ = write(STDERR_FILENO, $0, strlen($0)) }
    exit(EXIT_FAILURE)
  }

  static func main() {
    var args = CommandLine.arguments.dropFirst().makeIterator()
    guard let profile = args.next(), let bundle = args.next(), let path = args.next(),
      let ddl = args.next(), let metadataPath = args.next(), args.next() == nil
    else {
      fail("Usage: dotfiles-tcc-worker <profile> <bundle> <dbPath> <ddl> <metadataPath>")
    }
    do {
      try initializeDatabase(
        profile: profile, bundle: bundle, path: path, ddl: ddl, metadataPath: metadataPath)
    } catch {
      fail(String(describing: error))
    }
  }
}
