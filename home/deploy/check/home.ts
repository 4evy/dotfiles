#!/usr/bin/env bun
import { basename, extname, isAbsolute, join, resolve } from "node:path";
import { readJsonFile } from "@dotfiles/core/files/read";
import { HooksSchema, ManifestSchema } from "@dotfiles/home/schema";
import { output, run } from "@dotfiles/runtime/process";
import { cliArgs, type RuntimeServices, runMain } from "@dotfiles/runtime/runtime";
import { runParser } from "@optique/core/facade";
import { argument } from "@optique/core/primitives";
import { choice } from "@optique/core/valueparser";
import { Effect, FileSystem } from "effect";

const repository = resolve(import.meta.dir, "../../..");
const SHEBANG_PREFIX = "#!";
const HJEM_SOURCE_NAME = /^[a-z0-9]{32}-hjem-/;
const HJEM_HOOK_PREFIX = "hjem-hook-";
type Validator = (
  contents: string,
  path: string,
) => Effect.Effect<unknown, Error, RuntimeServices>;
const bash: Validator = (_, path) => run(["bash", "-n", path], { cwd: repository });
const zsh: Validator = (_, path) => run(["zsh", "-n", path], { cwd: repository });
const transpiler = new Bun.Transpiler();
// Transpilers and parsers are synchronous foreign-library validation boundaries
const syntax =
  (parse: (contents: string) => unknown): Validator =>
  (contents) =>
    Effect.try({
      try: () => parse(contents),
      catch: (error) => new Error(String(error)),
    });
const transpile = (loader: Bun.JavaScriptLoader) =>
  syntax((contents) => transpiler.transformSync(contents, loader));
const js = transpile("js");
const ts = transpile("ts");
const scripts: Record<string, Validator> = {
  ".js": js,
  ".jxa": js,
  ".mjs": js,
  ".cjs": js,
  ".ts": ts,
  ".mts": ts,
  ".cts": ts,
  ".jsx": transpile("jsx"),
  ".tsx": transpile("tsx"),
  ".bash": bash,
  ".sh": bash,
  ".zsh": zsh,
};
const validators: Record<string, Validator> = {
  ...scripts,
  ".json": syntax(JSON.parse),
  ".toml": syntax(Bun.TOML.parse),
  ".zshenv": zsh,
  ".zshrc": zsh,
  ".zprofile": zsh,
  ".bashenv": bash,
  ".bashrc": bash,
  ".bash_profile": bash,
};
const shells: Record<string, Validator> = { bash, sh: bash, zsh };

function shebangValidator(contents: string) {
  if (!contents.startsWith(SHEBANG_PREFIX)) return undefined;
  const [interpreter, ...args] =
    contents.slice(SHEBANG_PREFIX.length).split("\n", 1)[0]?.trim().split(/\s+/) ?? [];
  const program = basename(interpreter ?? "");
  // env -S splits the remaining shebang into a command and its arguments
  const command = program === "env" ? args[args[0] === "-S" ? 1 : 0] : program;
  const shell = basename(command ?? "");
  return Object.hasOwn(shells, shell) ? shells[shell] : undefined;
}

function targetValidator(contents: string, target: string) {
  // A store source can lose its extension, and dotfiles have no extname
  const extension = extname(target) || basename(target);
  const validate = Object.hasOwn(validators, extension)
    ? validators[extension]
    : undefined;
  return validate ?? shebangValidator(contents);
}

const checkGeneratedFile = Effect.fn("checkGeneratedFile")(function* (
  source: string,
  target: string,
  platform: string,
  xml: string[],
) {
  const fs = yield* FileSystem.FileSystem;
  const info = yield* fs
    .stat(source)
    .pipe(
      Effect.catchReason("PlatformError", "NotFound", () => Effect.succeed(undefined)),
    );
  if (info?.type !== "File") return false;
  if (/\.(plist|xml|tmTheme)$/.test(target)) {
    xml.push(source);
    return true;
  }
  const contents = yield* fs.readFileString(source);
  const validate = targetValidator(contents, target);
  if (!validate) return false;
  yield* validate(contents, source).pipe(
    Effect.mapError(
      (cause) =>
        new Error(`Generated Hjem target: ${target} from ${source} (${platform})`, {
          cause,
        }),
    ),
  );
  return true;
});

runMain(
  Effect.gen(function* () {
    const platform = runParser(
      argument(choice(["darwin", "linux", "nixos"])),
      ...cliArgs("home/deploy/check/home.ts"),
    );
    const built = yield* output(
      ["nix", "build", ".#hjem-files", "--impure", "--no-link", "--print-out-paths"],
      {
        cwd: repository,
        env: { HJEM_WORKING_TREE: repository, HJEM_PLATFORM: platform },
        stderr: "inherit",
      },
    );
    const manifestPath = join(built, "manifest.json");
    yield* run([
      join(built, "bin/hjem"),
      "manifest",
      "validate",
      "--manifest",
      manifestPath,
    ]);
    const manifest = yield* readJsonFile(manifestPath, ManifestSchema);
    const hooks = yield* readJsonFile(join(built, "hooks.json"), HooksSchema);
    const paths = [
      // Only Nix-generated home sources need this check, not external packages
      ...manifest.files.filter(({ source }) => HJEM_SOURCE_NAME.test(basename(source))),
      ...hooks.flatMap(({ command }) =>
        command
          .filter(
            (path) =>
              isAbsolute(path) &&
              (basename(path).startsWith(HJEM_HOOK_PREFIX) || scripts[extname(path)]),
          )
          .map((source) => ({ source, target: source })),
      ),
    ];
    let checked = 0;
    const xml: string[] = [];
    for (const { source, target } of paths)
      if (yield* checkGeneratedFile(source, target, platform, xml)) checked++;
    if (xml.length)
      yield* run(
        [
          "uv",
          "run",
          "--no-project",
          "--script",
          "home/deploy/check/validate_xml.py",
          ...xml,
        ],
        { cwd: repository },
      );
    console.log(`${platform}: checked ${checked} generated home files and hooks`);
  }),
);
