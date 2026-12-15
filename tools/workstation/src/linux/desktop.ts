import { run } from "@dotfiles/core/commands";
import source from "@dotfiles/workstation/assets/desktop" with { type: "text" };
import { Effect } from "effect";
import type { NonEmptyArray } from "effect/Array";

export function desktopArguments(...args: string[]): NonEmptyArray<string> {
  return ["gjs", "-c", source, ...args];
}

export const desktopOutput = Effect.fn("desktopOutput")(function* (...args: string[]) {
  const result = yield* run(desktopArguments(...args), {
    capture: true,
    check: false,
  });
  if (result.code !== 0)
    return yield* Effect.fail(
      new Error(`Desktop ${args[0]} failed: ${result.stderr.trim()}`),
    );
  return result.stdout.replace(/\n+$/, "");
});
