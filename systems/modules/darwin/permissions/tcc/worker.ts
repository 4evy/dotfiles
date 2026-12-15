// Runs in a separate Bun process. Keep this function self-contained for --eval
async function initializeDatabase(
  profile: string,
  bundle: string,
  path: string,
  ddl: string,
  metadataPath: string,
) {
  if (process.platform !== "darwin" || process.arch !== "arm64")
    throw new Error("TCC schema worker requires Apple Silicon macOS");

  const libobjc = "/usr/lib/libobjc.A.dylib";
  const rtldNow = 0x2;
  const rtldLocal = 0x4;
  const loadFlags = rtldNow | rtldLocal;
  const inlineSandboxProfile = 0n;
  const sandboxDenied = 1;
  // On 27.3 (26C62) arm64e, libsystem_sandbox dispatches these private filter IDs
  // to the Sandbox policy. Require denial, not an allowed or failed probe
  const pathFilter = 1;
  const globalNameFilter = 2;
  const localNameFilter = 3;
  const sqliteOk = 0;

  const [{ CString, dlopen, linkSymbols }, { writeFileSync }] = await Promise.all([
    import("bun:ffi"),
    import("node:fs"),
  ]);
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
    class_getClassMethod: { args: ["ptr", "ptr"], returns: "ptr" },
    class_getInstanceMethod: { args: ["ptr", "ptr"], returns: "ptr" },
    method_getTypeEncoding: { args: ["ptr"], returns: "ptr" },
    objc_msgSend: { args: ["ptr", "ptr"], returns: "ptr" },
  }).symbols;
  const objcHandle = system.dlopen(c(libobjc), loadFlags);
  const msgSend = objcHandle && system.dlsym(objcHandle, c("objc_msgSend"));
  if (!msgSend) throw new Error("Objective-C dispatch unavailable");
  const send = linkSymbols({
    obj: { ptr: msgSend, args: ["ptr", "ptr"], returns: "ptr" },
    obj1: { ptr: msgSend, args: ["ptr", "ptr", "ptr"], returns: "ptr" },
    atIndex: { ptr: msgSend, args: ["ptr", "ptr", "u64"], returns: "ptr" },
    u64: { ptr: msgSend, args: ["ptr", "ptr"], returns: "u64" },
    bool: { ptr: msgSend, args: ["ptr", "ptr"], returns: "u8" },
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
  const lookupClass = (name: string) => {
    const cls = objc.objc_lookUpClass(c(name));
    if (!cls) throw new Error(`TCC schema class unavailable: ${name}`);
    return cls;
  };
  const main = lookupClass("TCCDMainDatabase");
  const sqlite = lookupClass("TCCDSQLDatabase");
  const serviceClass = lookupClass("TCCDService");
  const fineGrainedClass = lookupClass("TCCDFineGrainedServiceConfiguration");
  const string = lookupClass("NSString");
  const pool = lookupClass("NSAutoreleasePool");
  type ClassHandle = ReturnType<typeof lookupClass>;
  const matchesEncoding = (
    cls: ClassHandle,
    selector: ReturnType<typeof sel>,
    expected: string,
    isClass = false,
  ) => {
    const method = isClass
      ? objc.class_getClassMethod(cls, selector)
      : objc.class_getInstanceMethod(cls, selector);
    const encoding = method && objc.method_getTypeEncoding(method);
    return !!encoding && new CString(encoding).toString() === expected;
  };
  const checkedMethod = (
    cls: ClassHandle,
    name: string,
    expected: string,
    options?: { forwardingClass?: ClassHandle; isClass?: boolean },
  ) => {
    const selector = sel(name);
    if (
      !matchesEncoding(cls, selector, expected, options?.isClass) ||
      (options?.forwardingClass &&
        !matchesEncoding(options.forwardingClass, selector, expected))
    )
      throw new Error(`Unsupported TCC schema method: ${name}`);
    return selector;
  };
  // tccd arm64e, macOS 27.3 (26C62). Check runtime encodings on every private
  // class and selector because these Objective-C methods have no stable ABI
  const dbSelectors = {
    construct: checkedMethod(main, "initWithDatabasePath:initialSQL:", "@32@0:8@16@24"),
    create: checkedMethod(main, "_createDatabase:initialSetup:", "i32@0:8@16@24", {
      forwardingClass: sqlite,
    }),
    commit: checkedMethod(main, "commit", "i16@0:8", { forwardingClass: sqlite }),
    close: checkedMethod(main, "closeDatabase", "v16@0:8", { forwardingClass: sqlite }),
    fineGrainedQuery: checkedMethod(
      main,
      "getInitialQueryForFineGrainedTableWithService:",
      "@24@0:8@16",
    ),
  };
  const serviceSelectors = {
    allServices: checkedMethod(serviceClass, "allServices", "@16@0:8", {
      isClass: true,
    }),
    name: checkedMethod(serviceClass, "name", "@16@0:8"),
    supportsFineGrained: checkedMethod(
      serviceClass,
      "supportsFineGrainedPermission",
      "B16@0:8",
    ),
    fineGrainedConfig: checkedMethod(serviceClass, "fineGrainedConfig", "@16@0:8"),
    compositionParent: checkedMethod(
      serviceClass,
      "macos_compositionParentService",
      "@16@0:8",
    ),
    tableName: checkedMethod(fineGrainedClass, "fineGrainedDBTableName", "@16@0:8"),
    tableSchema: checkedMethod(fineGrainedClass, "fineGrainedDBTableSchema", "Q16@0:8"),
    supportsCoarse: checkedMethod(
      fineGrainedClass,
      "supportsCoarsePermission",
      "B16@0:8",
    ),
  };
  const utf8Selector = sel("UTF8String");
  const readNsString = (value: ReturnType<typeof send.obj>, label: string) => {
    const raw = value && send.obj(value, utf8Selector);
    if (!raw) throw new Error(`Could not read TCC string: ${label}`);
    return new CString(raw).toString();
  };
  const collectMetadata = (db: NonNullable<ReturnType<typeof send.construct>>) => {
    const services = send.obj(serviceClass, serviceSelectors.allServices);
    const list = services && send.obj(services, sel("allObjects"));
    if (!list) throw new Error("Could not enumerate native TCC services");
    const count = Number(send.u64(list, sel("count")));
    const atIndex = sel("objectAtIndex:");
    const compositionParents: Record<string, string> = {};
    const fineGrained: {
      service: string;
      tableName: string;
      schemaType: number;
      supportsCoarse: boolean;
      ddl: string;
    }[] = [];
    for (let index = 0; index < count; index++) {
      const entry = send.atIndex(list, atIndex, BigInt(index));
      if (!entry) continue;
      const service = readNsString(send.obj(entry, serviceSelectors.name), "service");
      const parent = send.obj(entry, serviceSelectors.compositionParent);
      if (parent)
        compositionParents[service] = readNsString(
          send.obj(parent, serviceSelectors.name),
          `${service} parent`,
        );
      if (!send.bool(entry, serviceSelectors.supportsFineGrained)) continue;
      const config = send.obj(entry, serviceSelectors.fineGrainedConfig);
      if (!config) throw new Error(`Missing fineGrainedConfig for ${service}`);
      const tableName = readNsString(
        send.obj(config, serviceSelectors.tableName),
        `${service} table`,
      );
      const query = send.obj1(db, dbSelectors.fineGrainedQuery, entry);
      fineGrained.push({
        service,
        tableName,
        schemaType: Number(send.u64(config, serviceSelectors.tableSchema)),
        supportsCoarse: send.bool(config, serviceSelectors.supportsCoarse) !== 0,
        ddl: readNsString(query, `${service} ddl`),
      });
    }
    writeFileSync(metadataPath, JSON.stringify({ compositionParents, fineGrained }), {
      mode: 0o600,
    });
  };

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
      dbSelectors.construct,
      destination,
      bootstrap,
    );
    if (!db) throw new Error("Could not initialize the TCC database object");
    try {
      // The SQL backing object can create or remove files around the given
      // path. Use only the sandbox's fresh destination, never a live database
      // On success it leaves BEGIN open. Commit uses sqlite3_exec("COMMIT")
      const status = send.create(db, dbSelectors.create, destination, bootstrap);
      if (status !== sqliteOk)
        throw new Error(`tccd database creation failed (${status})`);
      const committed = send.commit(db, dbSelectors.commit);
      if (committed !== sqliteOk)
        throw new Error(`tccd database commit failed (${committed})`);
      collectMetadata(db);
    } finally {
      // The close block clears the handle only on sqlite3_close_v2 success
      // This void method exposes no status, so the parent checks the output
      send.dispose(db, dbSelectors.close);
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
