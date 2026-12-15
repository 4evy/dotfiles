import { homedir } from "node:os";
import { join } from "node:path";
import { run } from "@dotfiles/core/commands";
import { isExecutable } from "@dotfiles/core/commands/executables";
import { UsageError } from "@dotfiles/core/errors";
import { writeJson } from "@dotfiles/core/files";
import { configHome } from "@dotfiles/core/paths";
import { shellWords } from "@dotfiles/core/shell";
import { object } from "@optique/core/constructs";
import { formatMessage } from "@optique/core/message";
import { map, multiple } from "@optique/core/modifiers";
import { parseSync } from "@optique/core/parser";
import { flag } from "@optique/core/primitives";
import {
  Effect,
  FileSystem,
  Option,
  Predicate,
  Schema,
  SchemaTransformation,
} from "effect";
import { forwardedArguments } from "./lib/arguments.ts";

const PRIVATE_SETTINGS_MODE = 0o600;

// Validate existing values, but don't coerce them just to overwrite them
const switchValue = Schema.optionalKey(
  Schema.Union([
    Schema.Boolean,
    Schema.Literals([0, 1]),
    Schema.String.check(Schema.isPattern(/^(?:[01tfyn]|on|off|true|false|yes|no)$/i)),
  ]),
);
const switches = Schema.StructWithRest(
  Schema.Struct({ force_high_performance_gpu: switchValue }),
  [Schema.Record(Schema.String, Schema.Unknown)],
);
const settingsSchema = Schema.StructWithRest(
  Schema.Struct({
    enableHardwareAcceleration: switchValue,
    DANGEROUS_ENABLE_DEVTOOLS_ONLY_ENABLE_IF_YOU_KNOW_WHAT_YOURE_DOING: switchValue,
    chromiumSwitches: Schema.Unknown.pipe(
      Schema.decode<typeof Schema.Unknown>(
        SchemaTransformation.transform<unknown, unknown>({
          decode: (value) => (Predicate.isObject(value) ? value : {}),
          encode: (value) => value,
        }),
      ),
      Schema.decodeTo(switches),
      Schema.withDecodingDefault(Effect.succeed({})),
    ),
  }),
  [Schema.Record(Schema.String, Schema.Unknown)],
);

const configureGPU = Effect.fn("configureGPU")(function* (directory: string) {
  const fs = yield* FileSystem.FileSystem;
  const path = join(directory, "settings.json");
  const input = (yield* fs.exists(path)) ? yield* fs.readFileString(path) : "{}";
  const settings = yield* Schema.decodeUnknownEffect(
    Schema.fromJsonString(settingsSchema),
  )(input).pipe(
    Effect.mapError(() => new Error(`Invalid Discord settings JSON: ${path}`)),
  );
  yield* writeJson(
    path,
    {
      ...settings,
      enableHardwareAcceleration: true,
      DANGEROUS_ENABLE_DEVTOOLS_ONLY_ENABLE_IF_YOU_KNOW_WHAT_YOURE_DOING: true,
      chromiumSwitches: {
        ...settings.chromiumSwitches,
        force_high_performance_gpu: true,
      },
    },
    PRIVATE_SETTINGS_MODE,
  );
});

export const discord = Effect.fn("discord")(function* (args: string[]) {
  const parsed = parseSync(
    object({
      configureOnly: map(
        multiple(flag("--configure-only")),
        (values) => values.length > 0,
      ),
      arguments: forwardedArguments,
    }),
    args,
  );
  if (!parsed.success)
    return yield* Effect.fail(new UsageError(formatMessage(parsed.error)));
  if (process.platform === "darwin")
    return yield* Effect.fail(new Error("Discord on macOS is managed by Nixcord"));
  const fs = yield* FileSystem.FileSystem;
  const state = process.env.XDG_STATE_HOME ?? join(homedir(), ".local/state");
  const executable = yield* Effect.findFirst(
    [
      "/run/current-system/sw/bin/Discord",
      join(state, "hjem/standalone/current-profile/bin/Discord"),
      join(homedir(), ".nix-profile/bin/Discord"),
    ],
    isExecutable,
  );
  if (Option.isNone(executable)) {
    if (parsed.value.configureOnly) return 0;
    return yield* Effect.fail(
      new Error("Nix-managed Discord was not found, run just nix"),
    );
  }
  const config = yield* configHome();
  yield* configureGPU(join(config, "discord"));
  if (parsed.value.configureOnly) return 0;
  const path = join(config, "discord-flags.conf");
  const text = (yield* fs.exists(path)) ? yield* fs.readFileString(path) : "";
  const flags = yield* Effect.try({
    try: () => shellWords(text),
    catch: (error) => (error instanceof Error ? error : new Error(String(error))),
  });
  return (yield* run([executable.value, ...flags, ...args], { check: false })).code;
});
