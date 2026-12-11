#!/usr/bin/env bun
import { output } from "@dotfiles/core/commands";
import { runMain } from "@dotfiles/core/runtime";
import { object, or } from "@optique/core/constructs";
import { message } from "@optique/core/message";
import { flag, option } from "@optique/core/primitives";
import { string } from "@optique/core/valueparser";
import { Effect } from "effect";
import { parseDarwinOptions } from "../cli.ts";
import { clients, installedArctisVolumeKeys } from "./clients.ts";
import { notificationPermissions } from "./notifications/notifications.ts";
import { reconcileCaptureReminders } from "./replaykit.ts";
import * as tcc from "./tcc/tcc.ts";

const rootUid = 0;
const rootUsername = "root";

// Grant broadly only to declared clients, never to a directory's contents
// TCC grants do not replace entitlements, usage descriptions, or browser policy

type ReconcileOptions = {
  user: string;
  mode: tcc.Mode;
  noBackup: boolean;
};

const canInspectTcc = Effect.fn(function* (mode: tcc.Mode) {
  if (process.platform !== "darwin")
    return yield* Effect.fail(new Error("TCC permissions require macOS"));
  if (process.getuid?.() !== rootUid)
    return yield* Effect.fail(new Error("Run with sudo to access the TCC databases"));
  const sip = yield* output(["/usr/bin/csrutil", "status"]);
  if (!sip.includes("status: disabled.")) {
    if (mode !== "apply")
      return yield* Effect.fail(
        new Error("Cannot inspect private macOS permission stores with SIP enabled"),
      );
    console.log("Skipping macOS permissions: SIP is not disabled. No changes made");
    return false;
  }
  return true;
});

const resolveAccount = Effect.fn(function* (user: string) {
  if (!/^[a-zA-Z0-9_-]+$/.test(user) || user === rootUsername)
    return yield* Effect.fail(new Error("Expected a non-root local username"));
  const account = yield* output([
    "/usr/bin/dscl",
    ".",
    "-read",
    `/Users/${user}`,
    "NFSHomeDirectory",
    "UniqueID",
  ]);
  const home = account.match(/^NFSHomeDirectory: (.+)$/m)?.[1];
  const uid = account.match(/^UniqueID: (\d+)$/m)?.[1];
  if (!home?.startsWith("/") || !uid)
    return yield* Effect.fail(new Error(`Could not resolve account: ${user}`));
  return { home, uid };
});

const reconcile = Effect.fn(function* (options: ReconcileOptions) {
  const { user, mode, noBackup } = options;
  if (!(yield* canInspectTcc(mode))) return;
  const { home, uid } = yield* resolveAccount(user);
  const userPath = yield* tcc.userDatabase(uid, home);
  const discovered = yield* clients(home, uid, user);
  const installed = discovered.filter((client) => client.grantPermissions);
  const targets = discovered.filter((client) => client.bundle);
  const arctis = yield* installedArctisVolumeKeys(home);
  if (mode === "dry-run") {
    for (const client of installed) console.log(`Managed client: ${client.identifier}`);
    if (arctis) console.log(`Managed Input Monitoring client: ${arctis.identifier}`);
  }
  const changes = yield* tcc.inspect(installed, targets, userPath, mode, arctis);
  if (mode === "apply") yield* changes.apply(uid, !noBackup);
  const captureClients = yield* changes.screenCaptureClients;
  const approvalCount = yield* reconcileCaptureReminders(
    captureClients,
    home,
    uid,
    user,
    mode,
  );
  const notifications = notificationPermissions(
    installed.flatMap((client) =>
      client.bundleIdentifier ? [client.bundleIdentifier] : [],
    ),
    user,
    uid,
    home,
    mode,
  );
  const notificationCount = yield* notifications;
  if (
    mode === "check" &&
    changes.persistentDrift + approvalCount + notificationCount > 0
  )
    return yield* Effect.fail(
      new Error(
        `${changes.persistentDrift} local TCC differences, ${approvalCount} screen capture reminders and ${notificationCount} notification grants differ`,
      ),
    );
});

const parser = object({
  user: option("--user", string({ metavar: "USER" }))
    .multiple()
    .map((values) => values.at(-1) ?? process.env.SUDO_USER ?? process.env.USER),
  mode: or(
    flag("--check")
      .multiple({ min: 1 })
      .map(() => "check" as const),
    flag("--dry")
      .multiple({ min: 1 })
      .map(() => "dry-run" as const),
  ).withDefault("apply"),
  noBackup: flag("--no-backup", {
    description: message`Skip database backups during apply`,
  })
    .map(() => true)
    .withDefault(false),
});

if (import.meta.main)
  runMain(
    Effect.gen(function* () {
      const values = yield* Effect.try({
        try: () =>
          parseDarwinOptions(
            parser,
            "dotfiles-permissions",
            Bun.argv.slice(2),
            message`Replace local macOS TCC decisions and reconcile declared permission preferences`,
            message`Apply is automatic and preserves managed policy. Use --dry to preview or --check to detect drift without writes. A null reminderKey in data/macos/permissions.json leaves that app’s ReplayKit reminders unchanged`,
          ),
        catch: (cause) => new Error(String(cause)),
      });
      if (!values) return;
      if (!values.user)
        return yield* Effect.fail(
          new Error("Specify --user and at most one check mode"),
        );
      if (values.noBackup && values.mode !== "apply")
        return yield* Effect.fail(
          new Error("--no-backup cannot be combined with --check or --dry"),
        );
      yield* reconcile({ ...values, user: values.user });
    }),
  );
