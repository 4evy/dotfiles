import { ptr } from "bun:ffi";
import type { Bindings, Pointer } from "./bindings.ts";

export interface Values {
  types: { array: bigint; dictionary: bigint; string: bigint; number: bigint };
  own(value: Pointer | null, label: string): Pointer;
  size(value: bigint, label: string): number;
  createString(value: string): Pointer;
  requireType(value: Pointer | null, type: bigint, label: string): Pointer;
  readString(value: Pointer | null, label: string): string;
  readNumber(value: Pointer | null, label: string): bigint;
  createNumber(value: bigint): Pointer;
}

export function createValues({ cf }: Bindings, resources: DisposableStack): Values {
  // Create/Copy results are owned here, Get results and globals stay borrowed
  function own(value: Pointer | null, label: string): Pointer {
    if (value === null) throw new Error(`Cannot create or read ${label}`);
    return resources.adopt(value, cf.CFRelease);
  }

  function size(value: bigint, label: string): number {
    const result = Number(value);
    if (!Number.isSafeInteger(result) || result < 0) {
      throw new Error(`Invalid ${label} size`);
    }
    return result;
  }

  // CoreFoundation's documented UTF-8 encoding and signed 64-bit number type
  const utf8 = 0x08000100;
  const sint64 = 4;
  const numberStorage = new BigUint64Array(1);

  function createString(value: string): Pointer {
    if (value.includes("\0"))
      throw new Error("CFString input contains a NUL character");
    return own(cf.CFStringCreateWithCString(null, value, utf8), "CFString");
  }

  function requireType(value: Pointer | null, type: bigint, label: string): Pointer {
    if (value === null || cf.CFGetTypeID(value) !== type) {
      throw new Error(`Invalid ${label} type`);
    }
    return value;
  }

  const types = {
    array: cf.CFArrayGetTypeID(),
    dictionary: cf.CFDictionaryGetTypeID(),
    string: cf.CFStringGetTypeID(),
    number: cf.CFNumberGetTypeID(),
  };

  function readString(value: Pointer | null, label: string): string {
    const reference = requireType(value, types.string, label);
    const length = cf.CFStringGetLength(reference);
    const capacity =
      size(cf.CFStringGetMaximumSizeForEncoding(length, utf8), label) + 1;
    const buffer = Buffer.allocUnsafe(capacity);
    if (!cf.CFStringGetCString(reference, ptr(buffer), BigInt(capacity), utf8)) {
      throw new Error(`Cannot decode ${label}`);
    }
    const decoded = buffer.toString("utf8", 0, buffer.indexOf(0));
    if (BigInt(decoded.length) !== length)
      throw new Error(`${label} contains an embedded NUL character`);
    return decoded;
  }

  function readNumber(value: Pointer | null, label: string): bigint {
    const reference = requireType(value, types.number, label);
    if (
      cf.CFNumberIsFloatType(reference) ||
      !cf.CFNumberGetValue(reference, sint64, numberStorage)
    ) {
      throw new Error(`${label} must be a signed 64-bit integer bit pattern`);
    }
    // The native number is signed, but the flags use all 64 bits
    return numberStorage[0] as bigint;
  }

  function createNumber(value: bigint): Pointer {
    numberStorage[0] = value;
    return own(cf.CFNumberCreate(null, sint64, numberStorage), "CFNumber");
  }
  return {
    types,
    own,
    size,
    createString,
    requireType,
    readString,
    readNumber,
    createNumber,
  };
}
