import { join } from "node:path";
import { output, run } from "@dotfiles/core/commands";
import { writeIfChanged, writeJson } from "@dotfiles/core/files";
import { runMain } from "@dotfiles/core/runtime";
import { Effect, FileSystem, Schema } from "effect";
import workspace from "../../package.json" with { type: "json" };
import {
  updateBrowser,
  updateHomebrewBootstrap,
  updateMise,
  updateRustDesk,
} from "./checksums.ts";
import { readManifest } from "./npm.ts";
import { updateOmpDependencies } from "./omp.ts";
import { updateRenovatePatch } from "./patch.ts";
import { root } from "./paths.ts";
import { alignModuleVersions } from "./pins.ts";

const chatgptDirectory = "home/files/.local/share/nix/chatgpt";
const chatgptPackagePath = `${chatgptDirectory}/package.nix`;
const runtime = "home/files/.local/lib";
const renovate = ".github/renovate";
const yazi = "home/files/.config/yazi";
const bunLock = ["bun", "install", "--ignore-scripts", "--lockfile-only"];
const spectrumSoftwareRecipe = "systems/spectrum/recipes/modules/software.yml";
const execute = (argv: string[], cwd = root) => run(argv, { cwd, capture: true });

const changedPaths = Effect.fn(function* () {
  const paths = yield* output(["git", "diff", "HEAD", "--name-only", "-z"], {
    cwd: root,
  });
  return new Set(paths.split("\0").filter(Boolean));
});

const managedPins = {
  ai: "releases",
  determinate: "releases",
  "source-noto-color-emoji": "fixed",
} as const;

const changedTackUrls = Effect.fn(function* (changed: Set<string>) {
  const selected: { fixed: string[]; releases: string[] } = { fixed: [], releases: [] };
  if (!changed.has(".tack/pins.toml")) return selected;
  const fs = yield* FileSystem.FileSystem;
  const content = yield* fs.readFileString(join(root, ".tack/pins.toml"));
  const { inputs } = yield* Schema.decodeUnknownEffect(
    Schema.Struct({
      inputs: Schema.Record(
        Schema.String,
        Schema.Struct({ url: Schema.optionalKey(Schema.String) }),
      ),
    }),
  )(yield* Effect.try(() => Bun.TOML.parse(content)));
  const { $declared } = yield* Schema.decodeEffect(
    Schema.fromJsonString(
      Schema.Struct({ $declared: Schema.Record(Schema.String, Schema.String) }),
    ),
  )(yield* fs.readFileString(join(root, ".tack/pins.lock.json")));
  for (const [name, kind] of Object.entries(managedPins)) {
    if (inputs[name]?.url !== $declared[name]) selected[kind].push(name);
  }
  return selected;
});

const updateSources = Effect.fn(function* (changed: Set<string>) {
  const fs = yield* FileSystem.FileSystem;
  const data = process.env.RENOVATE_POST_UPGRADE_COMMAND_DATA_FILE;
  const update = (...args: string[]) => execute(["tack", "update", ...args]);

  // Lock maintenance owns branches, channels and tag templates such as Toshy
  if (data && (yield* fs.readFileString(data)) === "lockFileMaintenance")
    yield* update(`--exclude=${Object.keys(managedPins).join(",")}`);

  const { fixed, releases } = yield* changedTackUrls(changed);
  // Only accept new fixed-output hashes for URLs Renovate actually changed
  if (fixed.length) yield* update("--accept", ...fixed);
  if (releases.length) yield* update(...releases);
  if (releases.includes("ai")) yield* updateOmpDependencies();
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
  if (changed.has(spectrumSoftwareRecipe))
    yield* updateRustDesk(spectrumSoftwareRecipe);
  if (changed.has("data/homebrew/installer.json")) yield* updateHomebrewBootstrap();
  for (const name of ["rex", "super-engineering"])
    if (changed.has(`packages/${name}/sources.json`))
      yield* execute(["nix", "run", "-f", "tools/renovate/updaters.nix", name]);
  for (const name of ["helium-darwin", "mitos"])
    if (changed.has(`data/nix/${name}.json`)) yield* updatePackage(name);
  if (changed.has(".github/actions/setup/check/tools/action.yaml")) yield* updateMise();
  if (changed.has("home/applications/helium/config.toml")) yield* updateBrowser();
  if (changed.has(chatgptPackagePath)) {
    yield* updatePackage("chatgpt", join(root, chatgptDirectory));
    yield* execute(["deadnix", "--fail", chatgptPackagePath]);
  }
});

const rootManifests = [
  "package.json",
  ...workspace.workspaces.packages.map((directory) => `${directory}/package.json`),
];
const dependencyPins = Schema.decodeUnknownEffect(
  Schema.Record(Schema.String, Schema.String),
);

const syncFallowCompanion = Effect.fn(function* () {
  const rootPath = join(root, "package.json");
  const manifest = yield* readManifest(rootPath);
  const pins = yield* dependencyPins(manifest.devDependencies);
  const { fallow } = pins;
  if (!fallow) return yield* Effect.fail(new Error("Missing Fallow version"));

  if (pins["fallow-type-aware"] !== fallow)
    yield* writeJson(rootPath, {
      ...manifest,
      devDependencies: { ...pins, "fallow-type-aware": fallow },
    });
});

const alignRecipeModules = Effect.fn(function* (changed: Set<string>) {
  const fs = yield* FileSystem.FileSystem;
  for (const path of changed) {
    if (!/^systems\/spectrum\/recipes\/.*\.yml$/.test(path)) continue;
    const absolute = join(root, path);
    const content = yield* fs.readFileString(absolute);
    const updated = yield* Effect.try(() => alignModuleVersions(content));
    yield* writeIfChanged(absolute, updated);
  }
});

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
  if (changed.has("bun.lock") || rootManifests.some((path) => changed.has(path))) {
    yield* execute(bunLock);
    yield* execute(["bash", "tools/bun/generate-nix.sh"]);
  }
  if (inputs.some((name) => changed.has(join(renovate, name))))
    yield* execute(bunLock, join(root, renovate));
});

// Every dependency update refreshes generated hashes and lockfiles before commit
// Failed commands must never produce PRs or issues
runMain(
  Effect.gen(function* () {
    let changed = yield* changedPaths();
    yield* updateSources(changed);
    yield* updatePins(changed);
    if (changed.has("package.json")) yield* syncFallowCompanion();
    yield* alignRecipeModules(changed);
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
