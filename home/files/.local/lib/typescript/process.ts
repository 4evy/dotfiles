import { constants } from "node:os";
import { convertProcessSignalToExitCode } from "node:util";
import { Effect, PlatformError, Stream } from "effect";
import { ChildProcess, type ChildProcessSpawner } from "effect/process";

export function exitCode(child: ChildProcessSpawner.ChildProcessHandle) {
  return Effect.flatMap(child.exitStatus, (status) => {
    if (status._tag === "Exited") return Effect.succeed<number>(status.code);
    // Preserve the platform error for signals unknown to this runtime
    return Object.hasOwn(constants.signals, status.signal)
      ? Effect.succeed(convertProcessSignalToExitCode(status.signal as NodeJS.Signals))
      : child.exitCode;
  });
}

export type RunOptions = {
  capture?: boolean;
  check?: boolean;
  cwd?: string;
  env?: NodeJS.ProcessEnv;
  forceKillAfter?: number;
  stdin?: "inherit" | "ignore";
  stderr?: "inherit" | "pipe" | "ignore";
};

export const run = Effect.fn("run")(function* (
  argv: readonly string[],
  options: RunOptions = {},
) {
  const [command, ...args] = argv;
  if (!command) return yield* Effect.fail(new Error("run requires a command"));
  const stderr = options.stderr ?? (options.capture ? "pipe" : "inherit");
  const child = yield* ChildProcess.make(command, args, {
    cwd: options.cwd,
    env: options.env,
    extendEnv: true,
    // Keep the controlling terminal even when standard streams are redirected
    detached: false,
    forceKillAfter: options.forceKillAfter,
    stdin: options.stdin ?? "inherit",
    stdout: options.capture ? "pipe" : "inherit",
    stderr,
  }).pipe(
    // Bun may throw before the platform establishes its native error channel
    Effect.catchDefect((cause) =>
      Effect.fail(new Error(`Could not run ${command}`, { cause })),
    ),
    Effect.mapError((cause) =>
      PlatformError.isPlatformError(cause)
        ? new Error(`Could not run ${command}: ${cause.message}`, { cause })
        : cause,
    ),
  );
  // Drain both pipes while waiting so neither can block the child
  const result = yield* Effect.all(
    {
      code: exitCode(child),
      stdout: options.capture
        ? Stream.mkString(Stream.decodeText(child.stdout))
        : Effect.succeed(""),
      stderr:
        stderr === "pipe"
          ? Stream.mkString(Stream.decodeText(child.stderr))
          : Effect.succeed(""),
    },
    { concurrency: "unbounded" },
  );
  if (options.check !== false && result.code !== 0) {
    const display = argv.values().map(Bun.$.escape).join(" ");
    const details = result.stderr.trim() || result.stdout.trim();
    return yield* Effect.fail(
      new Error(
        `Command failed (${result.code}): ${display}${details ? `\n${details}` : ""}`,
      ),
    );
  }
  return result;
}, Effect.scoped);

export function output(
  argv: readonly string[],
  options: Omit<RunOptions, "capture"> = {},
) {
  return run(argv, { ...options, capture: true }).pipe(
    Effect.map((result) => result.stdout.replace(/\n+$/, "")),
  );
}
