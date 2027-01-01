import { homedir } from "node:os";
import { dirname, isAbsolute, join } from "node:path";
import { readJsonFile } from "@dotfiles/core/files/read";
import { safeRelativePath } from "@dotfiles/core/paths";
import ompConfig from "@dotfiles/home/data/omp/config";
import keybindings from "@dotfiles/home/data/omp/keybindings";
import opencodeConfig from "@dotfiles/home/data/opencode/config";
import quotaToast from "@dotfiles/home/data/opencode/quota-toast";
import {
  type PreparedAiManifest,
  PreparedAiManifestSchema,
} from "@dotfiles/home/schema";
import { Effect, FileSystem, Predicate, Schema } from "effect";

const home = homedir();
const privateDirectoryMode = 0o700;
const privateFileMode = 0o600;
const publicFileMode = 0o644;
const manifestFilename = "manifest.json";

const ConfigurationSchema = Schema.Record(Schema.String, Schema.Unknown);
const ExportManifestSchema = Schema.Struct({
  files: Schema.Array(
    Schema.Struct({
      path: Schema.String,
      private: Schema.optionalKey(Schema.Boolean),
    }),
  ),
});

type Configuration = Record<string, unknown>;

function merge(left: Configuration, right: Configuration): Configuration {
  for (const [key, value] of Object.entries(right)) {
    const previous = left[key];
    left[key] =
      Predicate.isObject(value) && Predicate.isObject(previous)
        ? merge(previous, value)
        : value;
  }
  return left;
}

const readConfiguration = Effect.fn("readAiConfiguration")(function* (
  path: string,
  parse: (text: string) => unknown,
  current = false,
) {
  const fs = yield* FileSystem.FileSystem;
  const text = yield* fs.readFileString(path);
  const value = yield* Effect.try({
    try: () => parse(text),
    catch: (error) => new Error(`Invalid AI configuration ${path}: ${error}`),
  });
  return yield* Schema.decodeUnknownEffect(ConfigurationSchema)(
    current && value == null ? {} : value,
  );
});

// ChatGPT only creates these local marketplaces when its plugin sync runs
const codexConfiguration = Effect.fn("codexConfiguration")(function* (
  current: string,
  source: string,
) {
  const fs = yield* FileSystem.FileSystem;
  const config = (yield* fs.exists(current))
    ? yield* readConfiguration(current, Bun.TOML.parse, true)
    : {};
  const { marketplaces } = merge(
    config,
    yield* readConfiguration(source, Bun.TOML.parse),
  );
  if (Predicate.isObject(marketplaces)) {
    for (const name of ["ai-chatgpt-bundled", "dotfiles-chatgpt-bundled"]) {
      const entry = marketplaces[name];
      const root = join(dirname(current), ".tmp/compatibility-marketplaces", name);
      if (
        Predicate.isObject(entry) &&
        entry.source_type === "local" &&
        entry.source === root &&
        !(yield* fs.exists(join(root, ".agents/plugins/marketplace.json")))
      )
        delete marketplaces[name];
    }
  }
  return config;
});

// Only rewrite exports with a local policy; copy all other files byte for byte
const renderConfiguration = Effect.fn("renderAiConfiguration")(function* (
  path: string,
  source: string,
) {
  const fs = yield* FileSystem.FileSystem;
  const current = join(home, path);
  const render = (stringify: () => string) =>
    Effect.try({
      try: stringify,
      catch: (error) =>
        new Error(`Could not render AI configuration ${path}: ${error}`),
    });

  switch (path) {
    case ".codex/config.toml": {
      const config = yield* codexConfiguration(current, source);
      return yield* render(() => Bun.TOML.stringify(config));
    }
    case ".omp/agent/config.yml":
    case ".omp/agent/keybindings.yml": {
      const config = (yield* fs.exists(current))
        ? yield* readConfiguration(current, Bun.YAML.parse, true)
        : {};
      const managed = yield* readConfiguration(source, Bun.YAML.parse);
      // Replace exported defaults, but layer keybindings over the merged state
      if (path === ".omp/agent/config.yml") Object.assign(managed, ompConfig);
      merge(config, managed);
      if (path === ".omp/agent/keybindings.yml") merge(config, keybindings);
      return yield* render(() => Bun.YAML.stringify(config));
    }
    case ".config/opencode/opencode.json":
    case ".config/opencode/opencode-quota/quota-toast.json": {
      const managed = yield* readConfiguration(source, JSON.parse);
      const overrides =
        path === ".config/opencode/opencode.json"
          ? openCodeOverrides(managed)
          : quotaToast;
      return yield* render(
        () => `${JSON.stringify(merge(managed, overrides), null, 2)}\n`,
      );
    }
  }
});

function openCodeOverrides(managed: Configuration) {
  const watcher = managed.watcher as { ignore?: string[] } | undefined;
  const ignore = new Set(
    Iterator.concat(watcher?.ignore ?? [], opencodeConfig.watcher.ignore),
  );
  return {
    ...opencodeConfig,
    watcher: { ...opencodeConfig.watcher, ignore: [...ignore] },
  };
}

export const prepareAiHome = Effect.fn("prepareAiHome")(function* (
  runtime: string,
  exported: string,
  destination: string,
  nativeCli: string,
  farstep: string,
) {
  const fs = yield* FileSystem.FileSystem;
  const manifest = yield* readJsonFile(
    join(exported, manifestFilename),
    ExportManifestSchema,
  );
  const files: PreparedAiManifest["files"] = [];
  const destinationPath = Effect.fn(function* (path: string) {
    if (!safeRelativePath(path))
      return yield* Effect.fail(
        new Error("The AI config export contains an invalid destination"),
      );
    const target = join(destination, path);
    yield* fs.makeDirectory(dirname(target), {
      recursive: true,
      mode: privateDirectoryMode,
    });
    return target;
  });
  for (const file of manifest.files) {
    const target = yield* destinationPath(file.path);
    const source = join(exported, file.path);
    const contents = yield* renderConfiguration(file.path, source);
    if (contents === undefined) yield* fs.copyFile(source, target);
    else yield* fs.writeFileString(target, contents, { mode: privateFileMode });
    yield* fs.chmod(target, file.private ? privateFileMode : publicFileMode);
    files.push({ path: file.path, private: Boolean(file.private) });
  }
  const source = join(runtime, "lib/ai-tools");
  const links = {
    ".local/bin/ai": join(runtime, "bin/ai"),
    ".local/bin/claude": join(runtime, "bin/claude"),
    ".local/bin/codex": join(runtime, "bin/codex"),
    ".local/bin/farstep": farstep,
    ".local/bin/omp": join(runtime, "bin/omp"),
    ".local/bin/opencode": join(runtime, "bin/opencode"),
    ".omp/agent/lib/schema": "apps/omp/lib/schema",
    ".omp/agent/lib/sky": "farstep/sky",
    // Match the packaged Mac runtime's compact footer presentation
    ".omp/agent/extensions/compact": "apps/omp/extensions/compact",
    ".omp/agent/extensions/remote": "apps/omp/extensions/remote",
    ".omp/agent/extensions/skylight": "apps/omp/extensions/skylight",
    ".omp/agent/extensions/thinking": "apps/omp/extensions/thinking",
  };
  for (const [path, relative] of Object.entries(links)) {
    const target = yield* destinationPath(path);
    yield* fs.symlink(isAbsolute(relative) ? relative : join(source, relative), target);
    files.push({ path, private: false, type: "symlink" });
  }
  if (process.platform === "linux") {
    const path = ".config/environment.d/60-codex-cli.conf";
    yield* fs.writeFileString(
      yield* destinationPath(path),
      `CODEX_CLI_PATH=${JSON.stringify(nativeCli)}\n`,
      { mode: privateFileMode },
    );
    files.push({ path, private: true });
  }
  const prepared = yield* Schema.decodeUnknownEffect(PreparedAiManifestSchema)({
    version: 1,
    platform: process.platform,
    files,
  });
  yield* fs.writeFileString(
    join(destination, manifestFilename),
    `${JSON.stringify(prepared)}\n`,
    { mode: privateFileMode },
  );
});
