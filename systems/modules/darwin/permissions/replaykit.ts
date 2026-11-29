import { join } from "node:path";
import { run } from "@dotfiles/core/commands";
import { DotfilesError } from "@dotfiles/core/errors";
import policy from "@dotfiles/repo/data/macos/permissions";
import { Effect } from "effect";
import type { Client } from "./clients.ts";
import { screenCaptureApplications } from "./grants.ts";

const lastAlerted = "kScreenCaptureApprovalLastAlerted";
const lastUsed = "kScreenCaptureApprovalLastUsed";
const privacyHint = "kScreenCapturePrivacyHintDate";
const idleReminderMs = 30 * 24 * 60 * 60 * 1000;

function captureReminderKeys(clients: readonly Client[]) {
  const keys = new Set<string>();
  // ReplayKit's canonical identity is not necessarily the TCC signing identity
  for (const { identifier } of clients) {
    const key = screenCaptureApplications.get(identifier)?.reminderKey;
    if (key != null) keys.add(key);
  }
  return keys;
}

export const reconcileCaptureReminders = Effect.fn(function* (
  clients: readonly Client[],
  home: string,
  uid: string,
  user: string,
  mode: "apply" | "check" | "dry-run",
) {
  const keys = captureReminderKeys(clients);
  if (keys.size === 0) return 0;

  const { domain, suppressUntil } = policy.replayKit;
  const path = join(home, domain);
  const defaults = [
    "/bin/launchctl",
    "asuser",
    uid,
    "/usr/bin/sudo",
    "-H",
    "-u",
    user,
    "/usr/bin/defaults",
  ];

  const isCurrent = Effect.fn(function* (key: string) {
    const { code, stdout, stderr } = yield* run([...defaults, "read", path, key], {
      capture: true,
      check: false,
    });
    if (
      code === 1 &&
      (stderr.startsWith("Error: Could not find key ") ||
        stderr.trimEnd().endsWith("does not exist"))
    )
      return false;
    if (code !== 0)
      return yield* Effect.fail(
        new DotfilesError(`Cannot read ReplayKit approval: ${stderr.trim()}`),
      );
    // On 26B131, replayd uses LastUsed for the idle reminder and rewrites it
    // during capture. The other dates alone do not imply the reminder is quiet
    const used = stdout.match(/^\s*kScreenCaptureApprovalLastUsed = "([^"]+)";$/m)?.[1];
    return (
      used !== undefined &&
      Date.parse(used) > Date.now() - idleReminderMs &&
      [lastAlerted, privacyHint].every((key) =>
        stdout.includes(`${key} = "${suppressUntil}";`),
      )
    );
  });

  const pending: string[] = [];
  for (const key of keys) {
    if (!(yield* isCurrent(key))) pending.push(key);
  }
  for (const key of pending) {
    console.log(`ReplayKit reminder differs: ${key}`);
  }
  if (mode !== "apply" || pending.length === 0) return pending.length;

  // On 26B131, replayd's SCAlertStatsManager reads these date fields from
  // ScreenCaptureApprovals.plist. That store does not grant capture in TCC
  const dates = [lastAlerted, lastUsed, privacyHint].flatMap((key) => [
    key,
    "-date",
    suppressUntil,
  ]);
  for (const key of pending) {
    yield* run([...defaults, "write", path, key, "-dict-add", ...dates], {
      capture: true,
    });
    if (!(yield* isCurrent(key)))
      return yield* Effect.fail(
        new DotfilesError(`ReplayKit approval did not persist: ${key}`),
      );
  }
  // On 26B131, replayd handles SIGTERM for orderly shutdown and reads the
  // store at startup. Signal delivery does not acknowledge a store reload
  const signal = yield* run(["/usr/bin/pkill", "-TERM", "-u", uid, "-x", "replayd"], {
    capture: true,
    check: false,
  });
  // An absent process will read the file on its next launch
  if (signal.code !== 0 && (signal.code !== 1 || signal.stderr)) {
    return yield* Effect.fail(
      new DotfilesError(`Cannot signal ReplayKit: ${signal.stderr.trim()}`),
    );
  }
  console.log(`Updated ${pending.length} ReplayKit reminder records`);
  return pending.length;
});
