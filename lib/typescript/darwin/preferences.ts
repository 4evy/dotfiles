import { isAbsolute } from "node:path";
import type { Bindings, Pointer } from "./bindings.ts";
import type { Values } from "./values.ts";

export interface PreferenceDomain {
  suite: string;
  container: string;
}

export interface ContainerPreference {
  copy(): Pointer | null;
  set(value: Pointer): void;
  synchronize(): void;
}

const propertyListBinaryFormat = 200n;

export function containerPreferences(
  { cf, user, host }: Bindings,
  { own, createString }: Values,
) {
  return function preference(key: string, { suite, container }: PreferenceDomain) {
    // The domain methods select by-host storage only for CurrentHost
    // and pass the CFString as a container root, not as a plist path
    // CurrentUser is resolved in this process's user and bootstrap context
    if (!isAbsolute(container))
      throw new Error("Preference container must be an absolute path");
    const keyRef = createString(key);
    const suiteRef = createString(suite);
    const containerRef = createString(container);
    return {
      copy() {
        const value = cf._CFPreferencesCopyValueWithContainer(
          keyRef,
          suiteRef,
          user,
          host,
          containerRef,
        );
        return value === null ? null : own(value, key);
      },
      set(value: Pointer) {
        // _CFPrefsValidateValueForKey checks the binary property-list format
        // Check it before the void setter, which also supports NULL deletion
        if (!cf.CFPropertyListIsValid(value, propertyListBinaryFormat))
          throw new Error(`Invalid property-list value for ${suite}:${key}`);
        cf._CFPreferencesSetValueWithContainer(
          keyRef,
          value,
          suiteRef,
          user,
          host,
          containerRef,
        );
      },
      synchronize() {
        const status = cf._CFPreferencesSynchronizeWithContainer(
          suiteRef,
          user,
          host,
          containerRef,
        );
        if (status === 1) return;
        if (status === 0)
          throw new Error(`Cannot synchronize preferences for ${suite}`);
        throw new Error(
          `Unexpected preferences synchronization status ${status} for ${suite}`,
        );
      },
    };
  };
}
