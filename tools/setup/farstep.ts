import { Effect, FileSystem } from "effect";

export const bootcFarstepProfile = "/nix/var/nix/profiles/dotfiles-farstep";

// Snapshot the active desktop package so a user generation can roll back with it
export const farstepInstallable = Effect.fn(function* (repository: string) {
  const fs = yield* FileSystem.FileSystem;
  if (
    process.platform === "linux" &&
    !(yield* fs.exists("/etc/NIXOS")) &&
    (yield* fs.exists(bootcFarstepProfile))
  )
    return yield* fs.realPath(bootcFarstepProfile);
  return `${repository}#farstep-with-sky`;
});
