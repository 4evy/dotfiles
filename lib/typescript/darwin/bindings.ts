import {
  type Pointer as BunPointer,
  dlopen,
  type Library,
  read,
  type Symbols,
} from "bun:ffi";

export type Pointer = BunPointer | bigint;
const framework = "/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation";
const rtldLazy = 1;
const systemSymbols = {
  dlopen: { args: ["cstring", "i32"], returns: "ptr" },
  dlsym: { args: ["ptr", "cstring"], returns: "ptr" },
  dlclose: { args: ["ptr"], returns: "i32" },
} as const satisfies Symbols;

const foundationSymbols = {
  CFRelease: { args: ["ptr"], returns: "void" },
  CFGetTypeID: { args: ["ptr"], returns: "u64" },
  CFEqual: { args: ["ptr", "ptr"], returns: "u8" },
  CFStringGetTypeID: { args: [], returns: "u64" },
  CFStringCreateWithCString: {
    args: ["ptr", "cstring", "u32"],
    returns: "ptr",
  },
  CFStringGetLength: { args: ["ptr"], returns: "i64" },
  CFStringGetMaximumSizeForEncoding: { args: ["i64", "u32"], returns: "i64" },
  CFStringGetCString: { args: ["ptr", "ptr", "i64", "u32"], returns: "u8" },
  CFArrayGetTypeID: { args: [], returns: "u64" },
  CFArrayGetCount: { args: ["ptr"], returns: "i64" },
  CFArrayGetValueAtIndex: { args: ["ptr", "i64"], returns: "ptr" },
  CFArrayCreateMutableCopy: { args: ["ptr", "i64", "ptr"], returns: "ptr" },
  CFArraySetValueAtIndex: { args: ["ptr", "i64", "ptr"], returns: "void" },
  CFDictionaryGetTypeID: { args: [], returns: "u64" },
  CFDictionaryGetValue: { args: ["ptr", "ptr"], returns: "ptr" },
  CFDictionaryCreateMutableCopy: {
    args: ["ptr", "i64", "ptr"],
    returns: "ptr",
  },
  CFDictionarySetValue: { args: ["ptr", "ptr", "ptr"], returns: "void" },
  CFNumberGetTypeID: { args: [], returns: "u64" },
  CFNumberIsFloatType: { args: ["ptr"], returns: "u8" },
  CFNumberGetValue: { args: ["ptr", "i32", "buffer"], returns: "u8" },
  CFNumberCreate: { args: ["ptr", "i32", "buffer"], returns: "ptr" },
  CFURLCreateFromFileSystemRepresentation: {
    args: ["ptr", "buffer", "i64", "u8"],
    returns: "ptr",
  },
  CFReadStreamCreateWithFile: { args: ["ptr", "ptr"], returns: "ptr" },
  CFReadStreamOpen: { args: ["ptr"], returns: "u8" },
  CFReadStreamClose: { args: ["ptr"], returns: "void" },
  CFPropertyListCreateWithStream: {
    args: ["ptr", "ptr", "i64", "u64", "ptr", "buffer"],
    returns: "ptr",
  },
  CFPropertyListIsValid: { args: ["ptr", "i64"], returns: "u8" },
  CFErrorGetCode: { args: ["ptr"], returns: "i64" },
  // These exports get the process preferences client lazily and use
  // _CFXPreferences domain methods, not the application search list
  // CoreFoundation arm64e, macOS 27.3 (26C62)
  // __copyValueForKey: dictionary lookup → CFRetain, or x0 = 0
  // The outer block also starts at NULL and has no error out parameter
  _CFPreferencesCopyValueWithContainer: {
    args: ["ptr", "ptr", "ptr", "ptr", "ptr"],
    returns: "ptr",
  },
  // The setter swaps key/value for setValue:forKey:… and tail-releases
  // its receiver. The source uses copyValues=1, not transfer of ownership
  _CFPreferencesSetValueWithContainer: {
    args: ["ptr", "ptr", "ptr", "ptr", "ptr", "ptr"],
    returns: "void",
  },
  // The callback stores with strb and its caller reloads with ldrb
  // CFPrefsPlistSource tests _lastWriteFailed, _volatile and _readonly
  // and returns w0 & 1. It reports source state, not a durable flush
  _CFPreferencesSynchronizeWithContainer: {
    args: ["ptr", "ptr", "ptr", "ptr"],
    returns: "u8",
  },
} as const satisfies Symbols;

export interface Bindings {
  cf: Library<typeof foundationSymbols>["symbols"];
  user: Pointer;
  host: Pointer;
}

export function openBindings(resources: DisposableStack): Bindings {
  if (process.platform !== "darwin")
    throw new Error("Container preferences require macOS");
  // Open the platform libraries only after --help and non-Darwin requests return
  const library = dlopen(framework, foundationSymbols);
  resources.defer(() => library.close());
  const cf = library.symbols;
  const system = dlopen("/usr/lib/libSystem.B.dylib", systemSymbols);
  resources.defer(() => system.close());
  // Resolve the exported CFString globals, not strings resembling their names
  const loader = system.symbols;
  const handle = loader.dlopen(framework, rtldLazy);
  if (handle === null) throw new Error("Cannot open CoreFoundation globals");
  resources.adopt(handle, loader.dlclose);
  function global(name: string): Pointer {
    const symbol = loader.dlsym(handle, name);
    if (symbol === null) throw new Error(`Missing CoreFoundation global ${name}`);
    const value = read.u64(symbol);
    if (value === 0n || cf.CFGetTypeID(value) !== cf.CFStringGetTypeID()) {
      throw new Error(`Invalid CoreFoundation string global ${name}`);
    }
    return value;
  }
  const user = global("kCFPreferencesCurrentUser");
  const host = global("kCFPreferencesAnyHost");
  return { cf, user, host };
}
