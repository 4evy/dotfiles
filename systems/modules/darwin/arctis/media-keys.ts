import { dlopen, JSCallback, linkSymbols, type Pointer, read } from "bun:ffi";
import type { Delta } from "./headset.ts";

const framework = (name: string) =>
  `/System/Library/Frameworks/${name}.framework/${name}`;
const headsetUID = "AppleUSBAudioEngine:SteelSeries:Arctis Nova Pro Wireless:";
const fourCC = (name: string) => Buffer.from(name, "ascii").readUInt32BE();
const cString = (value: string) => Buffer.from(`${value}\0`);
const systemDefined = 14;
const auxControlButtons = 8;
const keyDown = 10;
const soundUp = 0;
const soundDown = 1;

function loadFrameworks() {
  const system = dlopen("/usr/lib/libSystem.B.dylib", {
    dlopen: { args: ["cstring", "i32"], returns: "ptr" },
    dlsym: { args: ["ptr", "cstring"], returns: "ptr" },
    dlclose: { args: ["ptr"], returns: "i32" },
  }).symbols;
  const objc = dlopen("/usr/lib/libobjc.A.dylib", {
    objc_lookUpClass: { args: ["cstring"], returns: "ptr" },
    sel_registerName: { args: ["cstring"], returns: "ptr" },
    objc_autoreleasePoolPush: { args: [], returns: "ptr" },
    objc_autoreleasePoolPop: { args: ["ptr"], returns: "void" },
  }).symbols;
  const cg = dlopen(framework("CoreGraphics"), {
    CGEventTapCreate: {
      args: ["u32", "u32", "u32", "u64", "function", "ptr"],
      returns: "ptr",
    },
    CGEventTapEnable: { args: ["ptr", "bool"], returns: "void" },
  }).symbols;
  const cf = dlopen(framework("CoreFoundation"), {
    CFRelease: { args: ["ptr"], returns: "void" },
    CFStringCreateWithCString: { args: ["ptr", "cstring", "u32"], returns: "ptr" },
    CFStringHasPrefix: { args: ["ptr", "ptr"], returns: "u8" },
    CFMachPortCreateRunLoopSource: { args: ["ptr", "ptr", "i64"], returns: "ptr" },
    CFMachPortInvalidate: { args: ["ptr"], returns: "void" },
    CFRunLoopGetCurrent: { args: [], returns: "ptr" },
    CFRunLoopAddSource: { args: ["ptr", "ptr", "ptr"], returns: "void" },
    CFRunLoopRunInMode: { args: ["ptr", "f64", "u8"], returns: "i32" },
  }).symbols;
  const { AudioObjectGetPropertyData } = dlopen(framework("CoreAudio"), {
    AudioObjectGetPropertyData: {
      args: ["u32", "buffer", "u32", "ptr", "buffer", "buffer"],
      returns: "i32",
    },
  }).symbols;
  return { system, objc, cg, cf, AudioObjectGetPropertyData };
}

function runEventTap(
  { cg, cf, objc }: ReturnType<typeof loadFrameworks>,
  mode: bigint,
  onSystemEvent: (event: Pointer) => void,
  drain: () => void,
): void {
  let tap: Pointer | bigint | null = null;
  let source: Pointer | bigint | null = null;
  const callback = new JSCallback(
    (_proxy, type, event) => {
      if (type === 0xfffffffe || type === 0xffffffff) {
        // macOS can disable taps on timeout or user input
        cg.CGEventTapEnable(tap, true);
      } else if (type === systemDefined) {
        onSystemEvent(event);
      }
      return event;
    },
    { args: ["ptr", "u32", "ptr", "ptr"], returns: "ptr" },
  );
  try {
    // Session tap, head insert, listen only: never suppress macOS key handling
    tap = cg.CGEventTapCreate(1, 0, 1, 1n << BigInt(systemDefined), callback.ptr, null);
    if (!tap) throw new Error("Could not create volume key event tap");
    source = cf.CFMachPortCreateRunLoopSource(null, tap, 0);
    if (!source) throw new Error("Could not create volume key run loop source");
    cf.CFRunLoopAddSource(cf.CFRunLoopGetCurrent(), source, mode);
    for (;;) {
      const pool = objc.objc_autoreleasePoolPush();
      try {
        // Return after a source fires; never wait for a HID reply inside the tap
        const result = cf.CFRunLoopRunInMode(mode, Number.MAX_VALUE, 1);
        drain();
        if (result === 1 || result === 2) return; // Mode finished or stopped
      } finally {
        objc.objc_autoreleasePoolPop(pool);
      }
    }
  } finally {
    if (tap) cf.CFMachPortInvalidate(tap);
    if (source) cf.CFRelease(source);
    if (tap) cf.CFRelease(tap);
    callback.close();
  }
}

export function watchVolumeKeys(adjust: (delta: Delta) => void): void {
  const frameworks = loadFrameworks();
  const { system, objc, cf, AudioObjectGetPropertyData } = frameworks;

  const scope = objc.objc_autoreleasePoolPush();
  const appKit = system.dlopen(cString(framework("AppKit")), 1); // RTLD_LAZY
  const prefix = cf.CFStringCreateWithCString(null, cString(headsetUID), 0x08000100);
  try {
    if (!appKit || !prefix) throw new Error("Could not initialize media key watcher");
    const eventClass = objc.objc_lookUpClass(cString("NSEvent"));
    const msgSend = system.dlsym(appKit, cString("objc_msgSend"));
    const modeSymbol = system.dlsym(appKit, cString("kCFRunLoopDefaultMode"));
    if (!eventClass || !msgSend || !modeSymbol)
      throw new Error("AppKit symbols unavailable");
    const mode = read.u64(modeSymbol, 0);
    const send = linkSymbols({
      event: { ptr: msgSend, args: ["ptr", "ptr", "ptr"], returns: "ptr" },
      subtype: { ptr: msgSend, args: ["ptr", "ptr"], returns: "i16" },
      data1: { ptr: msgSend, args: ["ptr", "ptr"], returns: "i64" },
    }).symbols;
    const eventWithCGEvent = objc.sel_registerName(cString("eventWithCGEvent:"));
    const subtype = objc.sel_registerName(cString("subtype"));
    const data1 = objc.sel_registerName(cString("data1"));
    const pending: Delta[] = [];
    function recordKey(event: Pointer): void {
      const key = send.event(eventClass, eventWithCGEvent, event);
      if (send.subtype(key, subtype) !== auxControlButtons) return;
      const data = Number(send.data1(key, data1));
      if (((data >>> 8) & 0xff) !== keyDown) return;
      const code = data >>> 16;
      if (code === soundUp) pending.push(-2);
      if (code === soundDown) pending.push(2);
    }

    const output = new Uint32Array([fourCC("dOut"), fourCC("glob"), 0]);
    const deviceUID = new Uint32Array([fourCC("uid "), fourCC("glob"), 0]);
    const size = new Uint32Array(1);
    const device = Buffer.alloc(4);
    const uid = Buffer.alloc(8);
    function isHeadsetOutput(): boolean {
      size[0] = device.byteLength;
      if (AudioObjectGetPropertyData(1, output, 0, null, size, device)) return false;
      size[0] = uid.byteLength;
      if (
        AudioObjectGetPropertyData(device.readUInt32LE(), deviceUID, 0, null, size, uid)
      )
        return false;
      const string = uid.readBigUInt64LE();
      try {
        return !!cf.CFStringHasPrefix(string, prefix);
      } finally {
        cf.CFRelease(string);
      }
    }

    runEventTap(frameworks, mode, recordKey, () => {
      for (const delta of pending) if (isHeadsetOutput()) adjust(delta);
      pending.length = 0;
    });
  } finally {
    if (prefix) cf.CFRelease(prefix);
    objc.objc_autoreleasePoolPop(scope);
    if (appKit) system.dlclose(appKit);
  }
}
