import { open } from "node:fs/promises";
import { dirname, join } from "node:path";
import { Effect, FileSystem } from "effect";

// Set the mode on the exclusive descriptor, independent of umask
export function writeExclusiveFile(
  path: string,
  content: string | Uint8Array,
  mode: number,
  durable = false,
) {
  return Effect.tryPromise(async () => {
    await using file = await open(path, "wx", mode);
    await file.chmod(mode);
    await file.writeFile(content);
    if (durable) await file.sync();
  }).pipe(Effect.uninterruptible);
}

// Publish a fully written file without mutating the previous inode
export function writeAtomicFile(
  path: string,
  content: string | Uint8Array,
  mode: number,
) {
  return Effect.scoped(
    Effect.gen(function* () {
      const fs = yield* FileSystem.FileSystem;
      const staging = yield* fs.makeTempDirectoryScoped({
        directory: dirname(path),
        prefix: ".dotfiles-write-",
      });
      const temporary = join(staging, "file");
      yield* writeExclusiveFile(temporary, content, mode, true);
      yield* fs.rename(temporary, path);
    }),
  );
}
