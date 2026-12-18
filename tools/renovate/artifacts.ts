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
const spectrumSoftwareRecipe = "systems/spectrum/recipes/modules/software.yml";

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
  const update = (...args: string[]) =>
    run(["tack", "update", ...args], { cwd: root, capture: true });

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
  if (changed.has(".tool-versions")) {
    const diff = yield* output(
      ["git", "diff", "HEAD", "--unified=0", "--", ".tool-versions"],
      {
        cwd: root,
      },
    );
    if (/^[+-]bun /m.test(diff))
      yield* run(["nix", "run", ".#update-bun", "--", "--version=skip"], {
        cwd: root,
        capture: true,
      });
  }

  const pinUpdates = [
    { input: ".github/renovate/package.json", update: updateRenovatePatch },
    {
      input: spectrumSoftwareRecipe,
      update: () => updateRustDesk(spectrumSoftwareRecipe),
    },
    { input: "data/homebrew/installer.json", update: updateHomebrewBootstrap },
    ...["rex", "super-engineering"].map((name) => ({
      input: `packages/${name}/sources.json`,
      update: () =>
        run(["nix", "run", "-f", "tools/renovate/updaters.nix", name], {
          cwd: root,
          capture: true,
        }),
    })),
    ...["helium-darwin", "mitos"].map((name) => ({
      input: `data/nix/${name}.json`,
      update: () =>
        run(["nix", "run", `.#update-${name}`, "--", "--version=skip"], {
          cwd: root,
          capture: true,
        }),
    })),
    {
      input: ".github/actions/setup/check/tools/action.yaml",
      update: updateMise,
    },
    { input: "home/applications/helium/config.toml", update: updateBrowser },
    {
      input: chatgptPackagePath,
      update: () =>
        Effect.gen(function* () {
          yield* run(["nix", "run", ".#update-chatgpt", "--", "--version=skip"], {
            cwd: join(root, chatgptDirectory),
            capture: true,
          });
          yield* run(["deadnix", "--fail", chatgptPackagePath], {
            cwd: root,
            capture: true,
          });
        }),
    },
  ];
  for (const { input, update } of pinUpdates) {
    if (changed.has(input)) yield* update();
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

const refreshStagedLock = <E, R>(
  directory: string,
  inputs: string[],
  output: string,
  prefix: string,
  command: (staging: string) => Effect.Effect<unknown, E, R>,
) =>
  Effect.scoped(
    Effect.gen(function* () {
      const fs = yield* FileSystem.FileSystem;
      const staging = yield* fs.makeTempDirectoryScoped({ prefix });
      for (const name of inputs)
        yield* fs.copyFile(join(root, directory, name), join(staging, name));
      yield* command(staging);
      yield* fs.copyFile(join(staging, output), join(root, directory, output));
    }),
  );

const updateChatgptLock = Effect.fn(function* (changed: Set<string>) {
  if (
    changed.has(`${chatgptDirectory}/flake.nix`) ||
    changed.has(`${chatgptDirectory}/flake.lock`)
  ) {
    // Recompute the managed lock in an isolated flake directory
    yield* refreshStagedLock(
      chatgptDirectory,
      ["flake.nix", "flake.lock"],
      "flake.lock",
      "chatgpt-lock-",
      (staging) => run(["nix", "flake", "update"], { cwd: staging, capture: true }),
    );
  }
});

const updateYaziPackages = Effect.fn(function* (changed: Set<string>) {
  const directory = "home/files/.config/yazi";
  if (!changed.has(`${directory}/package.toml`)) return;
  // Recompute plugin hashes in an isolated config, never in the user's Yazi
  yield* refreshStagedLock(
    directory,
    ["package.toml"],
    "package.toml",
    "yazi-packages-",
    (staging) =>
      run(["ya", "pkg", "install"], {
        cwd: staging,
        env: { YAZI_CONFIG_HOME: staging },
        capture: true,
      }),
  );
});

const updateBunLocks = Effect.fn(function* (changed: Set<string>) {
  const runtime = "home/files/.local/lib";
  if (["package.json", "bun.lock"].some((name) => changed.has(join(runtime, name)))) {
    // Refresh the deployed lock outside workspace discovery
    yield* refreshStagedLock(
      runtime,
      ["package.json", "bun.lock"],
      "bun.lock",
      "dotfiles-runtime-lock-",
      (staging) =>
        run(["bun", "install", "--ignore-scripts", "--lockfile-only"], {
          cwd: staging,
          capture: true,
        }),
    );
  }
  // Workspace manifests refresh the root lockfile, not a nested lockfile
  if (["bun.lock", ...rootManifests].some((path) => changed.has(path))) {
    yield* run(["bun", "install", "--ignore-scripts", "--lockfile-only"], {
      cwd: root,
      capture: true,
    });
    yield* run(["bash", "tools/bun/generate-nix.sh"], { cwd: root, capture: true });
  }

  const renovate = ".github/renovate";
  if (["package.json", "bun.lock"].some((name) => changed.has(join(renovate, name))))
    yield* run(["bun", "install", "--ignore-scripts", "--lockfile-only"], {
      cwd: join(root, renovate),
      capture: true,
    });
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
    yield* updateChatgptLock(changed);
    yield* updateYaziPackages(changed);
    changed = yield* changedPaths();
    yield* updateBunLocks(changed);
    if (changed.has("package.json") || changed.has("bun.lock")) {
      // The generator must import the selected palette, not stale node_modules
      yield* run(["bun", "install", "--ignore-scripts", "--frozen-lockfile"], {
        cwd: root,
        capture: true,
      });
      yield* run(["bun", "home/theme/palette/generate.ts"], {
        cwd: root,
        capture: true,
      });
    }
  }),
);
