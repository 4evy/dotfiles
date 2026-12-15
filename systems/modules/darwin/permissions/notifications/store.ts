import { join } from "node:path";
import {
  type Pointer,
  withCoreFoundation,
} from "@dotfiles/core/darwin/core-foundation";
import { type Action, type Input, string, wantedFlags } from "./protocol.ts";

type App = { value: Pointer; identifier: string; flags: bigint; auth: bigint };
const appsKey = "apps";

export function run(action: Action, input: Input): void {
  withCoreFoundation((foundation) => {
    const {
      cf,
      types,
      preference,
      own,
      size,
      createString,
      requireType,
      readString,
      readNumber,
      createNumber,
      readPropertyList,
    } = foundation;
    const keys = {
      identifier: createString("bundle-id"),
      flags: createString("flags"),
      auth: createString("auth"),
    };

    function apps(value: Pointer | null, source: string): App[] {
      if (value === null) return [];
      requireType(value, types.array, `${source} apps`);
      const count = size(cf.CFArrayGetCount(value), `${source} apps`);
      const result: App[] = [];
      const identifiers = new Set<string>();
      for (let index = 0; index < count; index++) {
        const label = `${source} apps[${index}]`;
        const entry = requireType(
          cf.CFArrayGetValueAtIndex(value, BigInt(index)),
          types.dictionary,
          label,
        );
        const identifier = string(
          readString(
            cf.CFDictionaryGetValue(entry, keys.identifier),
            `${label} bundle-id`,
          ),
          `${label} bundle-id`,
        );
        if (identifiers.has(identifier))
          throw new Error(`${label} has a duplicate bundle-id`);
        identifiers.add(identifier);
        const auth = cf.CFDictionaryGetValue(entry, keys.auth);
        result.push({
          value: entry,
          identifier,
          flags: readNumber(
            cf.CFDictionaryGetValue(entry, keys.flags),
            `${label} flags`,
          ),
          auth: auth === null ? 0n : readNumber(auth, `${label} auth`),
        });
      }
      return result;
    }

    function replacement(app: App, flags: bigint): Pointer {
      const dictionary = own(
        cf.CFDictionaryCreateMutableCopy(null, 0n, app.value),
        "app dictionary copy",
      );
      cf.CFDictionarySetValue(dictionary, keys.flags, createNumber(flags));
      return dictionary;
    }

    function matchesPolicy(original: App, current: App): boolean {
      const expected = wantedFlags(original, input.grants);
      const expectedValue =
        expected === original.flags ? original.value : replacement(original, expected);
      return Boolean(cf.CFEqual(expectedValue, current.value));
    }

    function verify(): void {
      const key = createString(appsKey);
      const before = apps(
        cf.CFDictionaryGetValue(
          readPropertyList(input.baseline as string, "Baseline"),
          key,
        ),
        "Baseline",
      );
      const after = apps(
        cf.CFDictionaryGetValue(
          readPropertyList(
            join(input.container, "Library", "Preferences", `${input.suite}.plist`),
            "Current",
          ),
          key,
        ),
        "Current",
      );
      const selected = new Set(input.identifiers);
      let outOfScopeChanges = Math.abs(before.length - after.length);
      let managedChanges = 0;
      for (const [original, current] of Iterator.zip([before, after])) {
        if (original.identifier !== current.identifier) {
          outOfScopeChanges++;
          continue;
        }
        if (!selected.has(original.identifier)) {
          if (!cf.CFEqual(original.value, current.value)) outOfScopeChanges++;
          continue;
        }
        if (original.flags !== current.flags) managedChanges++;
        if (!matchesPolicy(original, current)) outOfScopeChanges++;
      }
      console.log(JSON.stringify({ outOfScopeChanges, managedChanges }));
      if (outOfScopeChanges !== 0) {
        throw new Error(
          `Verification found ${outOfScopeChanges} app entries outside the policy transform`,
        );
      }
    }

    function reconcile(): void {
      const prefs = preference(appsKey, input);
      // Caller stops usernoted and awaits its old PID before synchronize or apply
      if (action === "synchronize") prefs.synchronize();
      const copied = prefs.copy();
      // The native NULL result does not distinguish no key from an unreadable
      // domain. Do not report the affected apps as unregistered on that basis
      if (copied === null)
        throw new Error(
          `No ${appsKey} value returned for ${input.suite} (missing or unreadable)`,
        );
      const current = apps(copied, "Current");
      const unregistered = new Set(input.identifiers);
      const changes: {
        identifier: string;
        beforeFlags: string;
        afterFlags: string;
      }[] = [];
      let updated: Pointer | null = null;
      for (const [index, app] of current.entries()) {
        if (!unregistered.delete(app.identifier)) continue;
        const flags = wantedFlags(app, input.grants);
        if (flags === app.flags) continue;
        changes.push({
          identifier: app.identifier,
          beforeFlags: app.flags.toString(),
          afterFlags: flags.toString(),
        });
        if (action === "apply") {
          updated ??= own(
            cf.CFArrayCreateMutableCopy(null, 0n, copied),
            "apps array copy",
          );
          cf.CFArraySetValueAtIndex(updated, BigInt(index), replacement(app, flags));
        }
      }
      if (updated !== null) {
        prefs.set(updated);
        // Both calls can return without proving that cfprefsd wrote the plist
        // The parent checks a fresh client and the file before starting usernoted
        prefs.synchronize();
      }
      console.log(
        JSON.stringify({
          pending: changes.length,
          registered: input.identifiers.length - unregistered.size,
          unregistered: [...unregistered],
          changes,
        }),
      );
    }

    if (action === "verify") verify();
    else reconcile();
  });
}
