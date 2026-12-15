import { basename, dirname, normalize } from "node:path";
import { Effect, FileSystem } from "effect";
import { writeAtomicFile } from "./atomic.ts";

const DEFAULT_FILE_MODE = 0o644;
// Include setuid, setgid, and sticky bits when validating and preserving modes
const PERMISSION_BITS = 0o7777;

// Write JSON atomically and report whether content or permissions changed
export function writeJson(
  path: string,
  value: unknown,
  mode: number | string = DEFAULT_FILE_MODE,
) {
  return writeIfChanged(path, `${JSON.stringify(value, null, 2)}\n`, mode);
}

function safePath(path: string): string {
  const normalized = normalize(path);
  if (
    !path ||
    ["/", ".", ".."].includes(normalized) ||
    [".", ".."].includes(basename(path))
  )
    throw new Error(`Refusing unsafe path: ${path}`);
  return normalized;
}

function octalMode(value: number | string): number {
  if (typeof value === "string" && !/^[0-7]+$/.test(value))
    throw new Error(`Mode must be octal: ${value}`);
  const mode = typeof value === "number" ? value : Number.parseInt(value, 8);
  if (!Number.isInteger(mode) || mode < 0 || mode > PERMISSION_BITS)
    throw new Error(`Mode must be a permission mode: ${value}`);
  return mode;
}

function ensureDirectory(path: string) {
  return Effect.gen(function* () {
    const directory = yield* Effect.try(() => safePath(path));
    const fs = yield* FileSystem.FileSystem;
    yield* fs.makeDirectory(directory, { recursive: true });
  }).pipe(
    Effect.mapError(
      (cause) =>
        new Error(`Could not create ${path}: ${cause.message}`, {
          cause,
        }),
    ),
  );
}

export function writeIfChanged(
  path: string,
  content: string | Uint8Array,
  mode: number | string = DEFAULT_FILE_MODE,
) {
  return Effect.gen(function* () {
    const destination = yield* Effect.try(() => safePath(path));
    const permission = yield* Effect.try(() => octalMode(mode));
    const data = typeof content === "string" ? Buffer.from(content) : content;
    const fs = yield* FileSystem.FileSystem;
    const status = yield* fs
      .stat(destination)
      .pipe(
        Effect.catchReason("PlatformError", "NotFound", () =>
          Effect.succeed(undefined),
        ),
      );
    if (
      status?.type === "File" &&
      Buffer.compare(yield* fs.readFile(destination), data) === 0
    ) {
      if ((status.mode & PERMISSION_BITS) === permission) return false;
      yield* fs.chmod(destination, permission);
      return true;
    }
    yield* ensureDirectory(dirname(destination));
    yield* writeAtomicFile(destination, data, permission);
    return true;
  }).pipe(
    Effect.mapError(
      (cause) =>
        new Error(`Could not write ${path}: ${cause.message}`, {
          cause,
        }),
    ),
  );
}
