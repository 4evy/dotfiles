import { exitCode } from "@dotfiles/runtime/process";
import { Effect, Stdio, Stream } from "effect";
import { ChildProcess } from "effect/process";

export type ProcessOptions = {
  capture?: boolean;
  cwd?: string;
  env?: NodeJS.ProcessEnv;
  input?: string;
  stdin?: "inherit" | "ignore";
  outputMode?: "inherit" | "stderr" | "discard";
  stderr?: "inherit" | "pipe" | "ignore";
};

const encoder = new TextEncoder();

function processOptions(
  options: ProcessOptions,
  stderr: "inherit" | "pipe" | "ignore",
  redirect: boolean,
): ChildProcess.CommandOptions {
  return {
    cwd: options.cwd,
    env: options.env,
    extendEnv: true,
    // Keep the controlling terminal even when standard streams are redirected
    detached: false,
    stdin:
      options.input === undefined
        ? (options.stdin ?? "inherit")
        : Stream.make(encoder.encode(options.input)),
    stdout:
      options.capture || redirect
        ? "pipe"
        : options.outputMode === "discard"
          ? "ignore"
          : "inherit",
    stderr,
  };
}

export const execute = Effect.fn(function* (
  command: string,
  args: string[],
  options: ProcessOptions,
) {
  const stderr = options.stderr ?? (options.capture ? "pipe" : "inherit");
  const redirect = !options.capture && options.outputMode === "stderr";
  const child = yield* ChildProcess.make(
    command,
    args,
    processOptions(options, stderr, redirect),
  ).pipe(
    // Bun can throw before the platform establishes its native error channel
    Effect.catchDefect((cause) =>
      Effect.fail(new Error(`Could not run ${command}`, { cause })),
    ),
  );
  const stdout = options.capture
    ? Stream.mkString(Stream.decodeText(child.stdout))
    : redirect
      ? Stream.run(child.stdout, (yield* Stdio.Stdio).stderr()).pipe(Effect.as(""))
      : Effect.succeed("");
  // Drain both pipes while waiting, so neither can block the child
  return yield* Effect.all(
    {
      code: exitCode(child),
      stdout,
      stderr:
        stderr === "pipe"
          ? Stream.mkString(Stream.decodeText(child.stderr))
          : Effect.succeed(""),
    },
    { concurrency: "unbounded" },
  );
});
