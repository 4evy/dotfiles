import { join } from "node:path";
import { output, run } from "@dotfiles/core/commands";
import { writeIfChanged, writeJson } from "@dotfiles/core/files";
import { runMain } from "@dotfiles/core/runtime";
import { Effect, FileSystem, Schema } from "effect";
import { readManifest } from "./npm.ts";
import { root } from "./paths.ts";

const dependencyMap = Schema.Record(Schema.String, Schema.String);
const manifestSchema = Schema.Struct({
  dependencies: Schema.optionalKey(dependencyMap),
  devDependencies: Schema.optionalKey(dependencyMap),
});

// Tack only supports release asset templates for fixed pins, not flakes
const updateAiRelease = Effect.fn(function* (inputs: string[]) {
  const fs = yield* FileSystem.FileSystem;
  const path = join(root, ".tack/pins.toml");
  const content = yield* fs.readFileString(path);
  const pattern =
    /^https:\/\/github\.com\/4evy\/ai\/releases\/download\/\d{4}-\d{2}-\d{2}-[a-f0-9]+\/ai-prebuilt\.tar\.gz$/;
  const { inputs: pins } = yield* Schema.decodeUnknownEffect(
    Schema.Struct({
      inputs: Schema.Struct({ ai: Schema.Struct({ url: Schema.String }) }),
    }),
  )(yield* Effect.try(() => Bun.TOML.parse(content)));
  const current = pins.ai.url;
  if (
    !pattern.test(current) ||
    !content.includes(current) ||
    content.indexOf(current) !== content.lastIndexOf(current)
  )
    return yield* Effect.fail(
      new Error("Expected one AI release URL in .tack/pins.toml"),
    );
  const latest = yield* output(
    [
      "gh",
      "api",
      "repos/4evy/ai/releases/latest",
      "--jq",
      '.assets[] | select(.name == "ai-prebuilt.tar.gz") | .browser_download_url',
    ],
    { cwd: root },
  );
  if (!pattern.test(latest))
    return yield* Effect.fail(new Error("Expected one AI prebuilt release asset"));
  yield* writeIfChanged(path, content.replace(current, latest));
  yield* run(["tack", "update", ...inputs], { cwd: root });
});

// Workspace OMP versions follow the pinned AI release, not independent npm updates
// Run `bun run sync:omp` after manually updating that release
export const updateOmpDependencies = Effect.fn(function* () {
  const fs = yield* FileSystem.FileSystem;
  const storePath = yield* output(
    [
      "nix",
      "eval",
      "--raw",
      "--impure",
      "--expr",
      "(import ./.tack).ai-source.outPath",
    ],
    { cwd: root },
  );
  const { dependencies } = yield* Schema.decodeUnknownEffect(
    Schema.fromJsonString(Schema.Struct({ dependencies: dependencyMap })),
  )(
    yield* fs.readFileString(join(storePath, "apps/omp/runtime/upstream/package.json")),
  );
  const path = join(root, "package.json");
  const raw = yield* readManifest(path);
  const manifest = yield* Schema.decodeUnknownEffect(manifestSchema)(raw);
  const updated = { ...raw };
  for (const key of ["dependencies", "devDependencies"] as const) {
    const section = manifest[key];
    if (!section) continue;
    const values = { ...section };
    for (const name of Object.keys(values)) {
      if (!name.startsWith("@oh-my-pi/")) continue;
      const version = dependencies[name];
      if (!version)
        return yield* Effect.fail(new Error(`The AI runtime does not declare ${name}`));
      values[name] = version;
    }
    updated[key] = values;
  }
  yield* writeJson(path, updated);
});

if (import.meta.main)
  runMain(
    Effect.gen(function* () {
      const update = Bun.argv[2] === "--update-ai";
      if (update) yield* updateAiRelease(Bun.argv.slice(3));
      yield* updateOmpDependencies();
      // The packaged updater refreshes both bun.lock and bun.nix together
      if (update) return;
      yield* run(["bun", "install", "--ignore-scripts", "--lockfile-only"], {
        cwd: root,
        capture: true,
      });
    }),
  );
