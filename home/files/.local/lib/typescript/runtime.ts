import { BunRuntime, BunServices } from "@effect/platform-bun";
import { Cause, Console, Effect, Exit, Layer, Runtime, type Scope } from "effect";
import { FetchHttpClient } from "effect/http";

// Sibling deployed scripts resolve dependencies from this package, not the checkout
export {
  Config,
  Console,
  Effect,
  FileSystem,
  Option,
  Schedule,
  Schema,
  Stdio,
  Stream,
} from "effect";
export { HttpClient } from "effect/http";
export { ChildProcess, ChildProcessSpawner } from "effect/process";

const layer = Layer.mergeAll(BunServices.layer, FetchHttpClient.layer);

export type RuntimeServices = Layer.Success<typeof layer>;

export function cliArgs(name: string, stdout = console.log) {
  return [
    name,
    Bun.argv.slice(2),
    {
      help: { option: { names: ["-h", "--help"] }, onShow: process.exit },
      stdout,
      onError: process.exit,
    },
  ] as const;
}

export function runMain<E>(
  program: Effect.Effect<unknown, E, RuntimeServices | Scope.Scope>,
): void {
  BunRuntime.runMain(
    program.pipe(
      Effect.scoped,
      Effect.provide(layer),
      // Stdio borrows stdin, the CLI owner closes any pending native read
      Effect.ensuring(Effect.sync(() => process.stdin.destroy())),
      // Protocol entrypoints must never send runtime diagnostics to stdout
      Effect.tapCause((cause) =>
        Cause.hasInterruptsOnly(cause)
          ? Effect.void
          : Console.error(Cause.pretty(cause)),
      ),
    ),
    {
      disableErrorReporting: true,
      teardown: (exit, onExit) =>
        Runtime.defaultTeardown(exit, (code) => {
          const preserveStatus =
            Exit.isSuccess(exit) || Cause.hasInterruptsOnly(exit.cause);
          onExit(preserveStatus ? Number(process.exitCode ?? code) : code);
        }),
    },
  );
}
