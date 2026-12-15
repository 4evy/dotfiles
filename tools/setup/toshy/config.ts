import { basename, join, resolve } from "node:path";
import { run } from "@dotfiles/core/commands";
import { writeIfChanged } from "@dotfiles/core/files";
import { runMain } from "@dotfiles/core/runtime";
import { Effect, FileSystem } from "effect";

const policy = resolve(import.meta.dir, "../../../packages/toshy/user");
const sliceMarker =
  /^(?<start>### {2}SLICE_MARK_START: (?<name>\w+) {2}###[^\n]*\n)(?<body>.*?)(?<end>^### {2}SLICE_MARK_END: \k<name> {2}###[^\n]*$)/gms;

const readSlices = Effect.fn(function* (upstream: string) {
  const fs = yield* FileSystem.FileSystem;
  const directory = join(policy, "slices");
  const slices = new Map<string, string>();
  for (const entry of yield* fs.readDirectory(directory)) {
    if (!entry.endsWith(".py")) continue;
    const content = yield* fs.readFileString(join(directory, entry));
    slices.set(basename(entry, ".py"), content.trim());
  }
  if (!slices.size)
    return yield* Effect.fail(new Error(`No Toshy slice files found in ${directory}`));

  // Always restore the API slice from the installed Toshy version
  const api = "keymapper_api";
  if (slices.has(api))
    return yield* Effect.fail(
      new Error(`Slice ${api} cannot be both reset and dotfiles-managed`),
    );
  const body = upstream
    .matchAll(sliceMarker)
    .find((match) => match.groups?.name === api)?.groups?.body;
  if (body === undefined)
    return yield* Effect.fail(
      new Error(`Upstream config is missing Toshy slice: ${api}`),
    );
  slices.set(api, body.trim());
  return slices;
});

runMain(
  Effect.gen(function* () {
    const [runtime, directory] = Bun.argv.slice(2);
    if (!runtime || !directory)
      return yield* Effect.fail(new Error("Expected Toshy runtime and config paths"));
    const fs = yield* FileSystem.FileSystem;
    const file = join(directory, "toshy_config.py");
    const current = yield* fs.readFileString(file);
    const upstream = yield* fs.readFileString(
      join(
        runtime,
        "share/toshy/source/default-toshy-config/toshy_config_barebones.py",
      ),
    );
    const slices = yield* readSlices(upstream);
    const missing = new Set(slices.keys());
    const merged = current
      .replaceAll(/\r\n?/g, "\n")
      .replace(sliceMarker, (match, start, name, _body, end) => {
        const replacement = slices.get(name);
        if (replacement === undefined) return match;
        missing.delete(name);
        return `${start}\n${replacement}\n\n${end}`;
      });
    if (missing.size)
      return yield* Effect.fail(
        new Error(
          `Config is missing Toshy slice marker(s): ${[...missing].sort().join(", ")}`,
        ),
      );

    yield* run(
      [
        join(runtime, "bin/python"),
        "-c",
        "import sys; compile(sys.stdin.buffer.read(), sys.argv[1], 'exec')",
        file,
      ],
      { input: merged },
    );
    const policyChanged = yield* writeIfChanged(
      join(directory, "app-classes.toml"),
      yield* fs.readFileString(join(policy, "app-classes.toml")),
    );
    if (current !== merged) yield* fs.writeFileString(file, merged);
    if (current !== merged || policyChanged) console.log("changed");
  }),
);
