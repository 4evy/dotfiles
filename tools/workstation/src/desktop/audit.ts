import { freemem, loadavg, totalmem } from "node:os";
import { run } from "@dotfiles/core/commands";
import audit from "@dotfiles/workstation/assets/audit" with { type: "text" };
import { desktopArguments } from "@dotfiles/workstation/desktop";
import { Effect } from "effect";

export const desktopAudit = Effect.fn("desktopAudit")(function* () {
  // Feed the script on stdin so its search patterns don't appear in ps output
  const { code } = yield* run(
    [
      "bash",
      "-s",
      "--",
      JSON.stringify(loadavg()),
      ((1 - freemem() / totalmem()) * 100).toFixed(1),
      ...desktopArguments("flatpak-runtimes"),
    ],
    { input: audit, check: false },
  );
  if (code !== 0) return yield* Effect.fail(new Error(`Audit exited with ${code}`));
});
