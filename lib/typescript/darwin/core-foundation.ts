import { type Bindings, openBindings, type Pointer } from "./bindings.ts";
import {
  type ContainerPreference,
  containerPreferences,
  type PreferenceDomain,
} from "./preferences.ts";
import { propertyListReader } from "./property-list.ts";
import { createValues, type Values } from "./values.ts";

export type { Pointer };

// Keep release functions and private preferences entry points inside the scope
export interface CoreFoundation extends Values {
  cf: Pick<
    Bindings["cf"],
    | "CFEqual"
    | "CFArrayGetCount"
    | "CFArrayGetValueAtIndex"
    | "CFArrayCreateMutableCopy"
    | "CFArraySetValueAtIndex"
    | "CFDictionaryGetValue"
    | "CFDictionaryCreateMutableCopy"
    | "CFDictionarySetValue"
  >;
  preference(key: string, domain: PreferenceDomain): ContainerPreference;
  readPropertyList(path: string, source: string): Pointer;
}

// Borrowed globals and owned references are valid only during the callback
export function withCoreFoundation(
  run: (foundation: CoreFoundation) => undefined,
): void {
  using resources = new DisposableStack();
  const bindings = openBindings(resources);
  const values = createValues(bindings, resources);
  run({
    cf: bindings.cf,
    ...values,
    preference: containerPreferences(bindings, values),
    readPropertyList: propertyListReader(bindings, values),
  });
}
