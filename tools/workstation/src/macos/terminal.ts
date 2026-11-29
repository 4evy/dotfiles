import { run } from "@dotfiles/core/commands";
import { DotfilesError } from "@dotfiles/core/errors";
import ansiRoles from "@dotfiles/home/ansi";
import { palettes } from "@dotfiles/workstation/theme";
import { Effect } from "effect";
import { nativeTerminal } from "./native.ts";
import settings from "./terminal.json";

export const terminalProfile = Effect.fn("terminalProfile")(function* () {
  if (process.platform !== "darwin") return;
  const { ansiKeys, ...defaults } = settings;
  if (ansiKeys.length !== ansiRoles.length)
    return yield* Effect.fail(
      new DotfilesError("Terminal ANSI palette length mismatch"),
    );
  const policy = {
    ...defaults,
    colorRoles: {
      ...defaults.colorRoles,
      ...Object.fromEntries(ansiRoles.map((role, index) => [ansiKeys[index], role])),
    },
  };
  yield* run(
    [
      "/usr/bin/osascript",
      "-l",
      "JavaScript",
      "-e",
      `(${nativeTerminal.toString()})(${JSON.stringify(palettes)},${JSON.stringify(policy)})`,
    ],
    { outputMode: "discard" },
  );
});
