import { homedir } from "node:os";
import { dirname, join, relative, resolve } from "node:path";
import { readJsonFile } from "@dotfiles/core/files/read";
import { output as commandOutput, run as runCommand } from "@dotfiles/runtime/process";
import { cliArgs, runMain } from "@dotfiles/runtime/runtime";
import { object, or } from "@optique/core/constructs";
import { runParser } from "@optique/core/facade";
import { multiple, withDefault } from "@optique/core/modifiers";
import { argument, command, constant } from "@optique/core/primitives";
import { string } from "@optique/core/valueparser";
import { Effect, FileSystem, Schema } from "effect";
import {
  type Entry,
  GeneratorsSchema,
  HooksSchema,
  type Manifest,
  ManifestSchema,
  PreparedAiManifestSchema,
} from "./schema.ts";

const PRIVATE_DIRECTORY_MODE = 0o700;
const PRIVATE_FILE_MODE = 0o600;
const PUBLIC_FILE_MODE = 0o644;
const EXECUTABLE_BITS = 0o111;
const ACCESS_PERMISSION_BITS = 0o777;
const MANIFEST_FILE = "manifest.json";
const HOOKS_FILE = "hooks.json";
const GENERATORS_FILE = "generators.json";
const GENERATION_PREFIX = "generation-";
const KEEP_GENERATIONS = 10;

const repository = resolve(import.meta.dir, "../..");
const home = homedir();
const state = join(process.env.XDG_STATE_HOME || join(home, ".local/state"), "hjem");
const hjemState = join(state, "dotfiles");
const rendered = join(state, "rendered");
const targetCommand = <const A extends string>(action: A) =>
  command(
    action,
    object({
      action: constant(action),
      targets: multiple(argument(string({ metavar: "TARGET" }))),
    }),
  );
const { action, targets } = runParser(
  withDefault(
    or(
      command("apply", object({ action: constant("apply"), targets: constant([]) })),
      command("prune", object({ action: constant("prune"), targets: constant([]) })),
      targetCommand("build"),
      targetCommand("diff"),
      targetCommand("status"),
    ),
    { action: "apply", targets: [] },
  ),
  ...cliArgs("home/deploy/apply.ts"),
);
const requested = targets.map((path) => resolve(home, path));
const environment: NodeJS.ProcessEnv = {
  ...process.env,
  HOME: home,
  HJEM_WORKING_TREE: repository,
  HJEM_HOME_DIR: home,
  HJEM_SOURCE_DIR: join(repository, "home/files"),
  HJEM_ACTIVATING: "1",
  SOPS_AGE_KEY_CACHE: "records",
};

const commandOptions = {
  cwd: repository,
  env: environment,
  stdin: "inherit",
  stderr: "inherit",
} as const;
const run = (command: readonly string[]) => runCommand(command, commandOptions);

// Unlike access(), lstat also recognizes dangling managed symlinks
const linkInfo = Effect.fn("linkInfo")(function* (path: string) {
  const fs = yield* FileSystem.FileSystem;
  return yield* fs
    .lstat(path)
    .pipe(
      Effect.catchReason("PlatformError", "NotFound", () => Effect.succeed(undefined)),
    );
});
const exists = (path: string) => linkInfo(path).pipe(Effect.map(Boolean));

function expand(value: string, output: string) {
  return value
    .replaceAll("@HOME@", home)
    .replaceAll("@REPOSITORY@", repository)
    .replaceAll("@OUTPUT@", output);
}

const homeTarget = Effect.fn("homeTarget")(function* (path: string) {
  const target = resolve(home, path);
  if (!target.startsWith(`${home}/`))
    return yield* Effect.fail(new Error(`Invalid home target: ${path}`));
  return target;
});

const publicFiles = Effect.fn("publicFiles")(function* (output: string) {
  const fs = yield* FileSystem.FileSystem;
  const built = join(output, "public");
  yield* run(["nix", "build", ".#hjem-files", "--impure", "--out-link", built]);
  const manifest = yield* readJsonFile(join(built, MANIFEST_FILE), ManifestSchema);
  const generators = yield* readJsonFile(
    join(built, GENERATORS_FILE),
    GeneratorsSchema,
  );
  for (const generator of generators) {
    const target = yield* homeTarget(generator.target);
    const source = join(output, "files", relative(home, target));
    yield* fs.makeDirectory(dirname(source), {
      recursive: true,
      mode: PRIVATE_DIRECTORY_MODE,
    });
    let contents = "";
    if (Bun.which(generator.requireCommand)) {
      const command = generator.command.map((value) => expand(value, output));
      const result = yield* runCommand(command, {
        cwd: repository,
        env: environment,
        capture: true,
        check: false,
        stdin: "ignore",
      });
      if (result.code !== 0)
        return yield* Effect.fail(
          new Error(
            `Generator for ${generator.target} failed: ${result.stderr.trim()}`,
          ),
        );
      contents = result.stdout;
    }
    yield* fs.writeFileString(source, contents, { mode: PUBLIC_FILE_MODE });
    // Keep managed permissions independent of the invoking shell's umask
    yield* fs.chmod(source, PUBLIC_FILE_MODE);
    manifest.files.push({ type: "symlink", source, target, clobber: true });
  }
  return manifest;
});

const preparedAi = Effect.fn("preparedAi")(function* (directory: string) {
  const fs = yield* FileSystem.FileSystem;
  yield* run(["bun", "tools/setup/ai/ai.ts", "generate", directory]);
  const metadata = yield* readJsonFile(
    join(directory, MANIFEST_FILE),
    PreparedAiManifestSchema,
  );
  if (metadata.platform && metadata.platform !== process.platform)
    return yield* Effect.fail(
      new Error("Prepared AI configuration belongs to another platform"),
    );
  const files: Entry[] = [];
  for (const entry of metadata.files) {
    const target = yield* homeTarget(entry.path);
    const source = join(directory, relative(home, target));
    if (entry.type === "symlink") {
      const link = resolve(dirname(source), yield* fs.readLink(source));
      files.push({ type: "symlink", source: link, target });
      continue;
    }
    const executable = ((yield* fs.stat(source)).mode & EXECUTABLE_BITS) !== 0;
    if (entry.private) {
      const permissions = executable ? "0700" : "0600";
      yield* fs.chmod(source, Number.parseInt(permissions, 8));
      files.push({ type: "copy", source, target, permissions });
    } else {
      yield* fs.chmod(source, executable ? 0o755 : PUBLIC_FILE_MODE);
      files.push({ type: "symlink", source, target });
    }
  }
  return files;
});

function selected(target: string) {
  return (
    !requested.length ||
    requested.some((path) => target === path || target.startsWith(`${path}/`))
  );
}

const activeManifest = Effect.fn("activeManifest")(function* () {
  const path = join(hjemState, "current", MANIFEST_FILE);
  return (yield* exists(path)) ? yield* readJsonFile(path, ManifestSchema) : undefined;
});

function rememberRender(references: Set<string>, source: string) {
  const prefix = `${rendered}/`;
  if (!source.startsWith(prefix)) return;
  const [generation] = source.slice(prefix.length).split("/", 1);
  if (generation) references.add(generation);
}

const recordedRenders = Effect.fn("recordedRenders")(function* () {
  const fs = yield* FileSystem.FileSystem;
  const references = new Set<string>();
  function rememberFiles(manifest: Manifest | undefined) {
    for (const { source } of manifest?.files ?? []) rememberRender(references, source);
  }

  rememberFiles(yield* activeManifest());
  const generations = join(hjemState, "generations");
  if (yield* exists(generations))
    for (const name of yield* fs.readDirectory(generations)) {
      if (!name.startsWith(GENERATION_PREFIX)) continue;
      const path = join(generations, name, MANIFEST_FILE);
      rememberFiles(yield* readJsonFile(path, ManifestSchema));
    }
  // Older builds recorded manifests that may still refer to local renders
  const builds = join(hjemState, "builds");
  if (yield* exists(builds))
    for (const name of yield* fs.readDirectory(builds)) {
      if (!name.endsWith(".json")) continue;
      rememberFiles(yield* readJsonFile(join(builds, name), ManifestSchema));
    }
  const lastSource = join(hjemState, "last-source");
  if (yield* exists(lastSource)) {
    const source = yield* fs.readFileString(lastSource);
    if (source.startsWith("manifest="))
      rememberRender(references, source.slice("manifest=".length).trimEnd());
  }
  return references;
});

const rememberLiveLinks = Effect.fn("rememberLiveLinks")(function* (
  manifest: Manifest,
  inspectedTargets: Set<string>,
  references: Set<string>,
) {
  const fs = yield* FileSystem.FileSystem;
  for (const { target, type } of manifest.files) {
    if (type !== "symlink" || inspectedTargets.has(target)) continue;
    inspectedTargets.add(target);
    if ((yield* linkInfo(target))?.type === "SymbolicLink")
      rememberRender(references, resolve(dirname(target), yield* fs.readLink(target)));
  }
});

const pruneGenerations = Effect.fn("pruneGenerations")(function* (hjem: string) {
  const fs = yield* FileSystem.FileSystem;
  yield* run([
    hjem,
    "standalone",
    "expire-generations",
    "--state-dir",
    hjemState,
    "--keep-last",
    String(KEEP_GENERATIONS),
  ]);
  if (!(yield* exists(rendered))) return;
  const references = yield* recordedRenders();

  const candidates: string[] = [];
  const inspectedTargets = new Set<string>();
  for (const name of yield* fs.readDirectory(rendered)) {
    if (!/^generation-[a-zA-Z0-9]{6}$/.test(name) || references.has(name)) continue;
    const path = join(rendered, name);
    if ((yield* fs.lstat(path)).type !== "Directory") continue;
    candidates.push(name);
    const manifestPath = join(path, MANIFEST_FILE);
    if (!(yield* exists(manifestPath))) continue;
    // A failed switch may have installed links before recording the generation
    const manifest = yield* readJsonFile(manifestPath, ManifestSchema);
    yield* rememberLiveLinks(manifest, inspectedTargets, references);
  }

  let removed = 0;
  for (const name of candidates) {
    if (references.has(name)) continue;
    yield* fs.remove(join(rendered, name), { recursive: true });
    removed++;
  }
  if (removed) console.error(`Removed ${removed} unreferenced Hjem renders`);
});

const same = Effect.fn("same")(
  function* (entry: Entry) {
    const fs = yield* FileSystem.FileSystem;
    const source = yield* fs.stat(entry.source);
    const target = yield* fs.lstat(entry.target);
    if ((entry.type === "symlink") !== (target.type === "SymbolicLink")) return false;
    if (source.type === "Directory")
      return (yield* fs.readLink(entry.target)) === entry.source;
    const expectedMode = entry.permissions
      ? Number.parseInt(entry.permissions, 8)
      : source.mode & ACCESS_PERMISSION_BITS;
    if (((yield* fs.stat(entry.target)).mode & ACCESS_PERMISSION_BITS) !== expectedMode)
      return false;
    const [left, right] = yield* Effect.all([
      fs.readFile(entry.source),
      fs.readFile(entry.target),
    ]);
    return Buffer.compare(left, right) === 0;
  },
  Effect.catch((error) => {
    const cause = error.reason.cause as NodeJS.ErrnoException | undefined;
    return error.reason._tag === "NotFound" ||
      ["EINVAL", "EISDIR"].includes(cause?.code || "")
      ? Effect.succeed(false)
      : Effect.fail(error);
  }),
);

const hooks = Effect.fn("hooks")(function* (output: string) {
  const fs = yield* FileSystem.FileSystem;
  const entries = yield* readJsonFile(join(output, "public", HOOKS_FILE), HooksSchema);
  const hashes = join(state, "hook-state");
  const deferred = new Set(process.env.HJEM_DEFER_HOOKS?.split(","));
  yield* fs.makeDirectory(hashes, { recursive: true, mode: PRIVATE_DIRECTORY_MODE });
  for (const hook of entries.toSorted((a, b) => a.name.localeCompare(b.name))) {
    const marker = join(hashes, Bun.SHA256.hash(hook.name, "hex"));
    if (
      hook.fingerprint !== null &&
      (yield* exists(marker)) &&
      (yield* fs.readFileString(marker)) === hook.fingerprint
    )
      continue;
    if (deferred.has(hook.name)) {
      console.error(`Deferred ${hook.name}, leaving its activation pending`);
      continue;
    }
    console.error(`Applying ${hook.name}`);
    yield* run(hook.command);
    if (hook.fingerprint !== null)
      yield* fs.writeFileString(marker, hook.fingerprint, { mode: PRIVATE_FILE_MODE });
  }
});

const prepareManifest = Effect.fn("prepareManifest")(function* (
  output: string,
  managesAi: boolean,
) {
  const manifest = yield* publicFiles(output);
  const privateText = yield* commandOutput(
    [
      "uv",
      "run",
      "--locked",
      "--project",
      "tools/records",
      "records",
      "deploy",
      "--directory",
      join(output, "records"),
    ],
    commandOptions,
  );
  const privateManifest = yield* Schema.decodeUnknownEffect(
    Schema.fromJsonString(ManifestSchema),
  )(privateText.trim()).pipe(
    Effect.mapError(() => new Error("Invalid private manifest")),
  );
  manifest.files.push(...privateManifest.files);
  if (managesAi) {
    const directory = join(output, "ai");
    manifest.files.push(...(yield* preparedAi(directory)));
    const launcher = join(home, ".local/bin/rex");
    const rex = manifest.files.find((entry) => entry.target === launcher);
    if (!rex) return yield* Effect.fail(new Error("The home manifest is missing Rex"));
    // Render upstream's Claude hook before Hjem fingerprints its managed settings
    // The activation hook can then update skills without changing managed bytes
    yield* runCommand(
      [
        rex.source,
        "skill",
        "setup",
        "--agent",
        "claude",
        `--session-naming=${process.platform === "darwin"}`,
      ],
      {
        env: { ...environment, HOME: directory },
        capture: true,
        stdin: "ignore",
      },
    );
  }
  return manifest;
});

const prepareTargets = Effect.fn("prepareTargets")(function* (files: Entry[]) {
  const targets = new Map<string, Entry>();
  for (const entry of files) {
    if (targets.has(entry.target))
      return yield* Effect.fail(new Error(`Duplicate Hjem target: ${entry.target}`));
    targets.set(entry.target, entry);
    entry.clobber ??= true;
  }
  // Resolve aliases to prepared sources so activation order cannot break links
  for (const entry of files) {
    if (entry.type !== "symlink") continue;
    entry.source = resolve(entry.source);
    const visited = new Set([entry.target]);
    while (true) {
      const source = targets.get(entry.source);
      if (!source) break;
      if (visited.has(entry.source))
        return yield* Effect.fail(new Error(`Circular Hjem alias: ${entry.target}`));
      visited.add(entry.source);
      entry.source = source.source;
    }
  }
  return targets;
});

const showFileDiff = Effect.fn("showFileDiff")(function* (
  entry: Entry,
  output: string,
) {
  if (
    action !== "diff" ||
    entry.source.startsWith(join(output, "records")) ||
    entry.source.startsWith(join(output, "ai"))
  )
    return;
  yield* runCommand(
    [
      "diff",
      "-u",
      "--label",
      entry.target,
      "--label",
      entry.target,
      (yield* exists(entry.target)) ? entry.target : "/dev/null",
      entry.source,
    ],
    { check: false, stdin: "inherit", stderr: "inherit" },
  );
});

const showChanges = Effect.fn("showChanges")(function* (
  targets: ReadonlyMap<string, Entry>,
  output: string,
) {
  let changed = 0;
  for (const entry of targets.values()) {
    if (!selected(entry.target) || (yield* same(entry))) continue;
    console.log(relative(home, entry.target));
    changed++;
    yield* showFileDiff(entry, output);
  }
  for (const entry of (yield* activeManifest())?.files || []) {
    if (targets.has(entry.target) || !selected(entry.target)) continue;
    console.log(`removed ${relative(home, entry.target)}`);
    changed++;
  }
  console.error(`${changed} managed files differ`);
});

const buildHjem = Effect.fn("buildHjem")(function* () {
  const fs = yield* FileSystem.FileSystem;
  yield* fs.makeDirectory(join(state, "bootstrap"), {
    recursive: true,
    mode: PRIVATE_DIRECTORY_MODE,
  });
  const result = yield* commandOutput(
    [
      "nix",
      "build",
      `${repository}#hjem`,
      "--out-link",
      join(state, "bootstrap/hjem"),
      "--print-out-paths",
    ],
    commandOptions,
  );
  return join(result.trim().split("\n").at(-1) || "", "bin/hjem");
});

const completeActivation = Effect.fn("completeActivation")(function* (
  output: string,
  managesAi: boolean,
) {
  const fs = yield* FileSystem.FileSystem;
  yield* fs.remove(join(state, "dotfiles-manifest.json"), { force: true });
  if (managesAi) yield* run(["bun", "tools/setup/ai/ai.ts", "activate"]);
  yield* hooks(output);
});

const PinsSchema = Schema.Struct({ "ai-source": Schema.optionalKey(Schema.Unknown) });

const main = Effect.fn("applyHome")(function* () {
  const fs = yield* FileSystem.FileSystem;
  yield* fs.makeDirectory(state, { recursive: true, mode: PRIVATE_DIRECTORY_MODE });
  const lock = join(state, "dotfiles.lock");
  yield* Effect.acquireRelease(
    fs
      .makeDirectory(lock, { mode: PRIVATE_DIRECTORY_MODE })
      .pipe(
        Effect.mapError((error) =>
          error.reason._tag === "AlreadyExists"
            ? new Error(`Another Hjem operation holds ${lock}`)
            : error,
        ),
      ),
    () => fs.remove(lock, { recursive: true, force: true }).pipe(Effect.orDie),
  );
  if (action === "prune") {
    yield* pruneGenerations(yield* buildHjem());
    return;
  }
  const pins =
    process.platform === "linux"
      ? yield* readJsonFile(join(repository, ".tack/pins.lock.json"), PinsSchema)
      : undefined;
  const managesAi = Boolean(pins?.["ai-source"]);
  yield* fs.makeDirectory(rendered, {
    recursive: true,
    mode: PRIVATE_DIRECTORY_MODE,
  });
  let handedToHjem = false;
  const output = yield* Effect.acquireRelease(
    fs.makeTempDirectory({ directory: rendered, prefix: GENERATION_PREFIX }),
    (path) =>
      handedToHjem
        ? Effect.void
        : fs.remove(path, { recursive: true, force: true }).pipe(Effect.orDie),
  );
  const manifest = yield* prepareManifest(output, managesAi);
  const targets = yield* prepareTargets(manifest.files);
  if (action === "diff" || action === "status") {
    yield* showChanges(targets, output);
    return;
  }
  const manifestPath = join(output, MANIFEST_FILE);
  yield* fs.writeFileString(manifestPath, JSON.stringify(manifest, null, 2), {
    mode: PRIVATE_FILE_MODE,
  });
  const hjem = join(output, "public/bin/hjem");
  if (action === "build") {
    // Standalone builds record manifests that generation expiry never removes
    yield* run([hjem, "manifest", "validate", "--manifest", manifestPath, "--impure"]);
    return;
  }
  // Even a failed switch may leave live links to this render
  handedToHjem = true;
  yield* run([
    hjem,
    "standalone",
    "switch",
    "--manifest",
    manifestPath,
    "--state-dir",
    hjemState,
    "--impure",
  ]);
  yield* completeActivation(output, managesAi);
  yield* pruneGenerations(hjem).pipe(
    Effect.tapError((error) =>
      Effect.sync(() => console.error("Hjem activated, but cleanup failed:", error)),
    ),
    Effect.ignore,
  );
}, Effect.scoped);

runMain(main());
