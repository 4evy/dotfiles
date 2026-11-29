// Runs in a separate Bun process. Keep this function self-contained for --eval
async function initializeDatabase(
  profile: string,
  bundle: string,
  path: string,
  ddl: string,
) {
  if (process.platform !== "darwin" || process.arch !== "arm64")
    throw new Error("TCC schema worker requires Apple Silicon macOS");

  const libobjc = "/usr/lib/libobjc.A.dylib";
  const rtldNow = 0x2;
  const rtldLocal = 0x4;
  const loadFlags = rtldNow | rtldLocal;
  const inlineSandboxProfile = 0n;
  const sandboxDenied = 1;
  // On 27.2.1 arm64e, libsystem_sandbox dispatches these private filter IDs
  // to the Sandbox policy. Require denial, not an allowed or failed probe
  const pathFilter = 1;
  const globalNameFilter = 2;
  const localNameFilter = 3;
  const sqliteOk = 0;

  const { CString, dlopen, linkSymbols } = await import("bun:ffi");
  const c = (text: string) => Buffer.from(`${text}\0`);
  const system = dlopen("/usr/lib/libSystem.B.dylib", {
    sandbox_init: { args: ["ptr", "u64", "buffer"], returns: "i32" },
    sandbox_free_error: { args: ["ptr"], returns: "void" },
    // On Darwin arm64, sandbox_check reads the variadic filter argument from
    // the caller's stack. Bun FFI only emits fixed calls, so fill x3–x7
    sandbox_check: {
      args: ["i32", "ptr", "i32", "u64", "u64", "u64", "u64", "u64", "ptr"],
      returns: "i32",
    },
    dlopen: { args: ["ptr", "i32"], returns: "ptr" },
    dlerror: { args: [], returns: "ptr" },
    dlsym: { args: ["ptr", "ptr"], returns: "ptr" },
  }).symbols;
  const objc = dlopen(libobjc, {
    objc_lookUpClass: { args: ["ptr"], returns: "ptr" },
    sel_registerName: { args: ["ptr"], returns: "ptr" },
    class_getInstanceMethod: { args: ["ptr", "ptr"], returns: "ptr" },
    method_getTypeEncoding: { args: ["ptr"], returns: "ptr" },
    objc_msgSend: { args: ["ptr", "ptr"], returns: "ptr" },
  }).symbols;
  const objcHandle = system.dlopen(c(libobjc), loadFlags);
  const msgSend = objcHandle && system.dlsym(objcHandle, c("objc_msgSend"));
  if (!msgSend) throw new Error("Objective-C dispatch unavailable");
  const send = linkSymbols({
    string: { ptr: msgSend, args: ["ptr", "ptr", "ptr"], returns: "ptr" },
    construct: { ptr: msgSend, args: ["ptr", "ptr", "ptr", "ptr"], returns: "ptr" },
    create: { ptr: msgSend, args: ["ptr", "ptr", "ptr", "ptr"], returns: "i32" },
    commit: { ptr: msgSend, args: ["ptr", "ptr"], returns: "i32" },
    dispose: { ptr: msgSend, args: ["ptr", "ptr"], returns: "void" },
  }).symbols;

  const enterSandbox = () => {
    // sandbox_init forwards the optional error slot to sandbox_init_with_parameters
    const error = new BigUint64Array(1);
    if (system.sandbox_init(c(profile), inlineSandboxProfile, error) !== 0) {
      const detail = error[0] as bigint;
      if (detail === 0n) throw new Error("Could not sandbox the TCC schema worker");
      try {
        throw new Error(
          `Could not sandbox the TCC schema worker: ${new CString(detail)}`,
        );
      } finally {
        system.sandbox_free_error(detail);
      }
    }
    const requireDenied = (name: string, filter: number, operations: string[]) => {
      if (
        operations.some(
          (operation) =>
            system.sandbox_check(
              process.pid,
              c(operation),
              filter,
              0n,
              0n,
              0n,
              0n,
              0n,
              c(name),
            ) !== sandboxDenied,
        )
      )
        throw new Error(`Sandbox did not deny access to ${name}`);
    };
    const machOperations = ["mach-lookup", "mach-register"];
    for (const name of ["com.apple.tccd", "com.apple.tccd.system"]) {
      requireDenied(name, globalNameFilter, machOperations);
      requireDenied(name, localNameFilter, machOperations);
    }
    const fileOperations = ["file-read-data", "file-write-data"];
    for (const name of [
      "/Library/Application Support/com.apple.TCC/TCC.db",
      "/private/var/containers/Data/ProtectedSystem",
    ])
      requireDenied(name, pathFilter, fileOperations);
  };
  enterSandbox();

  const loadImages = () => {
    for (const image of [
      "/System/Library/Frameworks/Foundation.framework/Versions/C/Foundation",
      bundle,
    ]) {
      if (system.dlopen(c(image), loadFlags)) continue;
      const detail = system.dlerror();
      throw new Error(
        `Could not load ${image}: ${detail ? new CString(detail) : "unknown error"}`,
      );
    }
  };
  loadImages();
  const sel = (name: string) => objc.sel_registerName(c(name));
  const main = objc.objc_lookUpClass(c("TCCDMainDatabase"));
  const sqlite = objc.objc_lookUpClass(c("TCCDSQLDatabase"));
  const string = objc.objc_lookUpClass(c("NSString"));
  const pool = objc.objc_lookUpClass(c("NSAutoreleasePool"));
  if (!main || !sqlite || !string || !pool)
    throw new Error("TCC schema classes unavailable");
  type ClassHandle = NonNullable<ReturnType<typeof objc.objc_lookUpClass>>;
  const checkedSelector = (
    name: string,
    expected: string,
    forwardingClass?: ClassHandle,
  ) => {
    const selector = sel(name);
    const matchesEncoding = (cls: ClassHandle) => {
      const method = objc.class_getInstanceMethod(cls, selector);
      const encoding = method && objc.method_getTypeEncoding(method);
      return !!encoding && new CString(encoding).toString() === expected;
    };
    if (
      !matchesEncoding(main) ||
      (forwardingClass && !matchesEncoding(forwardingClass))
    )
      throw new Error(`Unsupported TCC schema method: ${name}`);
    return selector;
  };
  // tccd arm64e, macOS 27.2.1 (26B131). Check the runtime encodings on both
  // classes because these Objective-C methods have no stable ABI
  // The initializer installs an SQL backing object and migration callback,
  // but its return value only establishes that the main object exists
  const construct = checkedSelector(
    "initWithDatabasePath:initialSQL:",
    "@32@0:8@16@24",
  );
  const create = checkedSelector(
    "_createDatabase:initialSetup:",
    "i32@0:8@16@24",
    sqlite,
  );
  const commit = checkedSelector("commit", "i16@0:8", sqlite);
  const close = checkedSelector("closeDatabase", "v16@0:8", sqlite);

  // Keep all sends on this thread with the pool and +1 database object live
  const scope = objc.objc_msgSend(objc.objc_msgSend(pool, sel("alloc")), sel("init"));
  if (!scope) throw new Error("Could not create the TCC worker autorelease pool");
  const ns = (text: string) =>
    send.string(string, sel("stringWithUTF8String:"), c(text));
  try {
    const destination = ns(path);
    const bootstrap = ns(ddl);
    if (!destination || !bootstrap)
      throw new Error("Could not marshal the TCC initializer inputs");
    const db = send.construct(
      objc.objc_msgSend(main, sel("alloc")),
      construct,
      destination,
      bootstrap,
    );
    if (!db) throw new Error("Could not initialize the TCC database object");
    try {
      // The SQL backing object can create or remove files around the given
      // path. Use only the sandbox's fresh destination, never a live database
      // On success it leaves BEGIN open. Commit uses sqlite3_exec("COMMIT")
      const status = send.create(db, create, destination, bootstrap);
      if (status !== sqliteOk)
        throw new Error(`tccd database creation failed (${status})`);
      const committed = send.commit(db, commit);
      if (committed !== sqliteOk)
        throw new Error(`tccd database commit failed (${committed})`);
    } finally {
      // The close block clears the handle only on sqlite3_close_v2 success
      // This void method exposes no status, so the parent checks the output
      send.dispose(db, close);
      send.dispose(db, sel("release"));
    }
  } finally {
    send.dispose(scope, sel("drain"));
  }
}

/** Build the command for a disposable process that enters the TCC worker sandbox */
export function tccSchemaWorkerArgs(
  ...args: Parameters<typeof initializeDatabase>
): string[] {
  return [
    process.execPath,
    "--eval",
    `await (${initializeDatabase.toString()})(...process.argv.slice(1));`,
    ...args,
  ];
}
