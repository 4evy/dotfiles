import { dlopen, type Pointer, read } from "bun:ffi";

const library = process.env.ARCTIS_HIDAPI;
if (!library?.startsWith("/"))
  throw new Error("ARCTIS_HIDAPI must be an absolute path");
const { symbols: hid } = dlopen(library, {
  hid_init: { args: [], returns: "i32" },
  hid_darwin_set_open_exclusive: { args: ["i32"], returns: "void" },
  hid_enumerate: { args: ["u16", "u16"], returns: "ptr" },
  hid_free_enumeration: { args: ["ptr"], returns: "void" },
  hid_open_path: { args: ["ptr"], returns: "ptr" },
  hid_close: { args: ["ptr"], returns: "void" },
  hid_write: { args: ["ptr", "ptr", "u64"], returns: "i32" },
  hid_read_timeout: { args: ["ptr", "ptr", "u64", "i32"], returns: "i32" },
});
if (hid.hid_init() !== 0) throw new Error("could not initialize hidapi");
// hid_init sets the Darwin default to exclusive; override it before opening
hid.hid_darwin_set_open_exclusive(0);

// Offsets in the 64-bit Darwin hid_device_info struct
const USAGE_PAGE_OFFSET = 48;
const NEXT_OFFSET = 56;

function openHeadset() {
  const head = hid.hid_enumerate(0x1038, 0x225d);
  if (!head) return null;
  try {
    let path: Pointer | null = null;
    for (let node: number | bigint = head; node; node = read.ptr(node, NEXT_OFFSET)) {
      if (read.u16(node, USAGE_PAGE_OFFSET) !== 0xffc0) continue;
      if (path) return null;
      path = read.ptr(node) as Pointer;
      if (!path) return null;
    }
    return path ? hid.hid_open_path(path) : null;
  } finally {
    hid.hid_free_enumeration(head);
  }
}

// The base station reports attenuation: zero is loudest, not quietest
const QUIETEST = 56;
const TIMEOUT_MS = 150;
const query = new Uint8Array(64);
query[0] = 6;
const change = new Uint8Array(64);
change.set([6, 0x21]);
const brightness = new Uint8Array(64);
brightness.set([6, 0x85]);
const reply = Buffer.alloc(64);

export type Delta = -2 | 2;

function drainInput(handle: Pointer | bigint, deadline: number): boolean {
  while (performance.now() < deadline) {
    const size = hid.hid_read_timeout(handle, reply, reply.length, 0);
    if (size <= 0) return size === 0;
  }
  return false;
}

function readSetting(
  handle: Pointer | bigint,
  command: 0x20 | 0x80,
): number | undefined {
  const deadline = performance.now() + TIMEOUT_MS;
  // Both settings replies carry the requested value at byte 3
  if (!drainInput(handle, deadline)) return;
  query[1] = command;
  if (hid.hid_write(handle, query, query.length) !== query.length) return;
  for (;;) {
    const remaining = Math.ceil(deadline - performance.now());
    if (remaining <= 0) return;
    const size = hid.hid_read_timeout(handle, reply, reply.length, remaining);
    if (size <= 0 || performance.now() >= deadline) return;
    if (size >= 4 && reply[0] === 6 && reply[1] === command) return reply.readUInt8(3);
  }
}

export function adjust(delta: Delta): void {
  // Re-enumerate so an unplugged station is never mistaken for its replacement
  const handle = openHeadset();
  if (!handle) return;
  try {
    const current = readSetting(handle, 0x20);
    if (current === undefined || current > QUIETEST) return;
    const next = Math.max(0, Math.min(QUIETEST, current + delta));
    if (next === current) return;
    change[3] = next;
    if (hid.hid_write(handle, change, change.length) !== change.length) return;

    // Reapply the configured brightness to wake the OLED without changing its dim timer
    const level = readSetting(handle, 0x80);
    if (level === undefined || level < 1 || level > 10) return;
    brightness[2] = level;
    hid.hid_write(handle, brightness, brightness.length);
  } finally {
    hid.hid_close(handle);
  }
}
