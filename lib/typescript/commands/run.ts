import { Cause, Duration, Effect, PlatformError } from "effect";
import { execute, type ProcessOptions } from "./process.ts";
import { shellQuote } from "./shell.ts";

export type RunOptions = ProcessOptions & {
  check?: boolean;
  timeout?: number;
};

type CommandResult = { code: number; stdout: string; stderr: string };

function commandFailure(argv: readonly string[], result: CommandResult): Error {
  const command = argv.values().map(shellQuote).join(" ");
  const details = result.stderr.trim() || result.stdout.trim();
  return new Error(
    `Command failed (${result.code}): ${command}${details ? `\n${details}` : ""}`,
  );
}

export function run(argv: readonly string[], options: RunOptions = {}) {
  const program = Effect.scoped(
    Effect.gen(function* () {
      const [command, ...args] = argv;
      if (!command) return yield* Effect.fail(new Error("run requires a command"));
      const completed = yield* execute(command, args, options);
      if (options.check !== false && completed.code !== 0)
        return yield* Effect.fail(commandFailure(argv, completed));
      return completed;
    }),
  );
  const timed =
    options.timeout === undefined
      ? program
      : program.pipe(
          Effect.timeoutOrElse({
            duration: Duration.seconds(options.timeout),
            orElse: () =>
              Effect.fail(
                new Cause.TimeoutError(
                  `Command timed out after ${options.timeout} seconds: ${argv[0]}`,
                ),
              ),
          }),
        );
  return timed.pipe(
    Effect.mapError((cause) =>
      PlatformError.isPlatformError(cause)
        ? new Error(`Could not run ${argv[0]}: ${cause.message}`, { cause })
        : cause,
    ),
  );
}

export function output(
  argv: readonly string[],
  options: Omit<RunOptions, "capture"> = {},
) {
  return run(argv, { ...options, capture: true }).pipe(
    Effect.map((result) => result.stdout.replace(/\n+$/, "")),
  );
}
