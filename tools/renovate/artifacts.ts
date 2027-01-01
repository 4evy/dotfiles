import { join } from "node:path";
import { writeJson } from "@dotfiles/core/files";
import { readJsonFile } from "@dotfiles/core/files/read";
import { download } from "@dotfiles/core/http";
import { output, run } from "@dotfiles/runtime/process";
import { runMain } from "@dotfiles/runtime/runtime";
import { Effect, FileSystem, Schema } from "effect";
import workspace from "../../package.json" with { type: "json" };
import { updateOmpDependencies } from "./omp.ts";
import { updateRenovatePatch } from "./patch.ts";
import { root } from "./paths.ts";

const chatgptDirectory = "home/files/.local/share/nix/chatgpt";
const chatgptPackagePath = `${chatgptDirectory}/package.nix`;
const runtime = "home/files/.local/lib";
const renovate = ".github/renovate";
const yazi = "home/files/.config/yazi";
const bunLock = ["bun", "install", "--ignore-scripts", "--lockfile-only"];
const installer = "data/homebrew/installer.json";
const execute = (argv: string[], cwd = root) => run(argv, { cwd, capture: true });

const changedPaths = Effect.fn(function* () {
  const paths = yield* output(["git", "diff", "HEAD", "--name-only", "-z"], {
    cwd: root,
  });
  return new Set(paths.split("\0").filter(Boolean));
});

const updateSources = Effect.fn(function* () {
  const fs = yield* FileSystem.FileSystem;
  const data = process.env.RENOVATE_POST_UPGRADE_COMMAND_DATA_FILE;
  if (!data || (yield* fs.readFileString(data)) !== "lockFileMaintenance") return;

  yield* execute(["tack", "update"]);
  yield* updateOmpDependencies();
});

const updateHomebrewBootstrap = Effect.fn(function* () {
  const path = join(root, installer);
  const { revision } = yield* readJsonFile(
    path,
    Schema.Struct({ revision: Schema.String.check(Schema.isPattern(/^[a-f\d]{40}$/)) }),
  );
  const bytes = yield* download(
    `https://raw.githubusercontent.com/Homebrew/install/${revision}/install.sh`,
    (response) => response.arrayBuffer,
  );
  yield* writeJson(path, { revision, sha256: Bun.SHA256.hash(bytes, "hex") });
});

const updatePins = Effect.fn(function* (changed: Set<string>) {
  const updatePackage = (name: string, cwd = root) =>
    execute(["nix", "run", `.#update-${name}`, "--", "--version=skip"], cwd);
  if (changed.has(".tool-versions")) {
    const diff = yield* output(
      ["git", "diff", "HEAD", "--unified=0", "--", ".tool-versions"],
      { cwd: root },
    );
    if (/^[+-]bun /m.test(diff)) yield* updatePackage("bun");
  }
  if (changed.has(`${renovate}/package.json`)) yield* updateRenovatePatch();
  if (changed.has(installer)) yield* updateHomebrewBootstrap();
  for (const name of ["rex", "super-engineering"])
    if (changed.has(`packages/${name}/sources.json`))
      yield* execute(["nix", "run", "-f", "tools/renovate/updaters.nix", name]);
  for (const name of ["helium-darwin", "mitos"])
    if (changed.has(`data/nix/${name}.json`)) yield* updatePackage(name);
  if (changed.has(chatgptPackagePath)) {
    yield* updatePackage("chatgpt", join(root, chatgptDirectory));
    yield* execute(["deadnix", "--fail", chatgptPackagePath]);
  }
});

const rootManifests = [
  "package.json",
  ...workspace.workspaces.packages.map((directory) => `${directory}/package.json`),
];

// Run outside workspace discovery and user config; publish only the lockfile
const refreshStagedLock = Effect.fn(function* <E, R>(
  directory: string,
  inputs: string[],
  lock: string,
  refresh: (staging: string) => Effect.Effect<unknown, E, R>,
) {
  const fs = yield* FileSystem.FileSystem;
  const staging = yield* fs.makeTempDirectoryScoped({ prefix: "dotfiles-lock-" });
  for (const name of inputs)
    yield* fs.copyFile(join(root, directory, name), join(staging, name));
  yield* refresh(staging);
  yield* fs.copyFile(join(staging, lock), join(root, directory, lock));
}, Effect.scoped);

const updateBunLocks = Effect.fn(function* (changed: Set<string>) {
  const inputs = ["package.json", "bun.lock"];
  if (inputs.some((name) => changed.has(join(runtime, name))))
    yield* refreshStagedLock(runtime, inputs, "bun.lock", (cwd) =>
      execute(bunLock, cwd),
    );
  if (changed.has("bun.lock") || rootManifests.some((path) => changed.has(path)))
    yield* execute(bunLock);
  if (inputs.some((name) => changed.has(join(renovate, name))))
    yield* execute(bunLock, join(root, renovate));
});

// Every dependency update refreshes generated hashes and lockfiles before commit
// Failed commands must never produce PRs or issues
runMain(
  Effect.gen(function* () {
    let changed = yield* changedPaths();
    yield* updateSources();
    yield* updatePins(changed);
    const flake = ["flake.nix", "flake.lock"];
    if (flake.some((name) => changed.has(join(chatgptDirectory, name))))
      yield* refreshStagedLock(chatgptDirectory, flake, "flake.lock", (cwd) =>
        execute(["nix", "flake", "update"], cwd),
      );
    if (changed.has(`${yazi}/package.toml`))
      yield* refreshStagedLock(yazi, ["package.toml"], "package.toml", (cwd) =>
        run(["ya", "pkg", "install"], {
          cwd,
          env: { YAZI_CONFIG_HOME: cwd },
          capture: true,
        }),
      );
    changed = yield* changedPaths();
    yield* updateBunLocks(changed);
    if (changed.has("package.json") || changed.has("bun.lock")) {
      // The generator must import the selected palette, not stale node_modules
      yield* execute(["bun", "install", "--ignore-scripts", "--frozen-lockfile"]);
      yield* execute(["bun", "home/theme/palette/generate.ts"]);
    }
  }),
);
