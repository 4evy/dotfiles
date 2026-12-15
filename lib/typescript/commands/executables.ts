import { constants } from "node:fs";
import { access } from "node:fs/promises";
import { Effect, FileSystem } from "effect";

export function requireCommands(...names: string[]) {
  return Effect.suspend(() => {
    const missing = names.find((name) => !Bun.which(name));
    return missing
      ? Effect.fail(new Error(`Required command is not available: ${missing}`))
      : Effect.void;
  });
}

export function isExecutable(path: string) {
  return Effect.gen(function* () {
    const fs = yield* FileSystem.FileSystem;
    // The platform service has no executable-access check
    yield* Effect.tryPromise(() => access(path, constants.X_OK));
    return (yield* fs.stat(path)).type === "File";
  }).pipe(Effect.orElseSucceed(() => false));
}
