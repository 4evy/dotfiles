import { Database } from "bun:sqlite";
import { join } from "node:path";
import { output, run } from "@dotfiles/core/commands";
import policy from "@dotfiles/repo/data/macos/permissions";
import { Effect, FileSystem } from "effect";
import type { Client } from "../clients.ts";
import {
  describeGrant,
  type Grant,
  type GrantPlan,
  grantKey,
  matches,
  plansFor,
} from "../grants.ts";
import { tccServicePrefix } from "../schema.ts";
import { type Baseline, compareSchema, createBaseline } from "./baseline.ts";
import {
  type AccessReset,
  prepareInsert,
  prepareLookup,
  prepareReset,
  type StoredDecision,
} from "./store.ts";

type Plan = {
  path: string;
  db: Database;
  lookup: ReturnType<typeof prepareLookup>;
  seed: Grant[];
  reset: AccessReset;
};

export type Mode = "apply" | "check" | "dry-run";

const millisecondsPerSecond = 1000;
const backupDirectoryMode = 0o700;
const backupFileMode = 0o600;
const daemon = "tccd";
const lsofPathField = "n";
const lsofAbsolutePathPrefix = `${lsofPathField}/`;
const rootUid = "0";
const pgrepNoMatches = 1;
const screenCaptureService = `${tccServicePrefix}ScreenCapture`;

const findDaemons = (uid: string) =>
  run(["/usr/bin/pgrep", "-u", uid, "-x", daemon], { capture: true, check: false });
const readPids = (stdout: string) => stdout.match(/\S+/g) ?? [];
const unixSeconds = () => Math.floor(Date.now() / millisecondsPerSecond);

const attempt = <A>(action: () => A) =>
  Effect.try({
    try: action,
    catch: (cause) => new Error(String(cause)),
  });

export const userDatabase = Effect.fn(function* (uid: string, home: string) {
  const fs = yield* FileSystem.FileSystem;
  const traditional = policy.databases.user.replaceAll("{home}", home);
  // Discover the user daemon's open file rather than assume a container path
  const process = yield* findDaemons(uid);
  for (const pid of readPids(process.stdout)) {
    const handles = yield* output(["/usr/sbin/lsof", "-a", "-p", pid, "-Fn"]);
    const paths = handles
      .split("\n")
      .filter(
        (line) =>
          line.startsWith(lsofAbsolutePathPrefix) &&
          line.endsWith(policy.databases.suffix),
      );
    const [path] = paths;
    if (paths.length === 1 && path) return path.slice(lsofPathField.length);
  }
  if (yield* fs.exists(traditional)) return traditional;
  return yield* Effect.fail(
    new Error("No existing user TCC database found. Log in as the target user first"),
  );
});

function isCurrentMatch(decision: StoredDecision, grant: Grant, now: number) {
  const { exact, overlap, managed } = decision;
  if (overlap || managed || !exact || !matches(exact, grant)) return false;
  if (
    grant.expirySeconds !== undefined &&
    now - exact.lastModified >= grant.expirySeconds
  )
    return false;
  return true;
}

function reviewGrants(plan: Plan, grants: Grant[], mode: Mode) {
  const policyLookup = prepareLookup(plan.db, true);
  let accounted = 0;
  let different = 0;
  for (const grant of grants) {
    const key = grantKey(grant);
    const policyDecision = policyLookup(key);
    if (policyDecision.exact || policyDecision.overlap || policyDecision.managed)
      continue;
    if (mode !== "check") {
      plan.seed.push(grant);
      continue;
    }

    const { exact } = plan.lookup(key);
    if (exact?.policyId === null) {
      accounted++;
      if (matches(exact, grant) && exact.authReason === policy.authorization.reason)
        continue;
    }
    if (grant.expirySeconds === undefined) {
      different++;
      console.log(`Declared decision differs: ${describeGrant(grant)}`);
    }
  }
  if (mode === "check") {
    const extra = plan.reset.count - accounted;
    console.log(
      `${plan.path}: ${different} declared decisions differ, ${extra} extra local decisions`,
    );
    return different + extra;
  }
  console.log(
    `${plan.path}: reset would remove ${plan.reset.count} local decisions and seed ` +
      `${plan.seed.length} declared decisions; ${grants.length - plan.seed.length} declarations covered or blocked by policy`,
  );
  return 0;
}

const openDatabase = (path: string, readonly: boolean) =>
  Effect.acquireRelease(
    attempt(() => new Database(path, { create: false, readonly, strict: true })),
    (db) => Effect.sync(() => db.close()),
  );

const inspectPlans = Effect.fn(function* (plans: GrantPlan[], mode: Mode) {
  const baseline = yield* attempt(() => createBaseline(mode === "apply"));

  let persistentDrift = 0;
  const captures = new Map<Grant, Plan["lookup"]>();
  const changes: Plan[] = [];
  for (const { path, grants } of plans) {
    const db = yield* openDatabase(path, mode !== "apply");
    const plan = yield* attempt(() => {
      compareSchema(db, baseline);
      if (grants.length === 0)
        throw new Error(`${path}: refusing to reset TCC without any declared grants`);
      const prepared: Plan = {
        path,
        db,
        lookup: prepareLookup(db),
        seed: [],
        reset: prepareReset(db),
      };
      persistentDrift += reviewGrants(prepared, grants, mode);
      for (const grant of grants)
        if (grant.service === screenCaptureService)
          captures.set(grant, prepared.lookup);
      return prepared;
    });
    changes.push(plan);
  }
  return {
    persistentDrift,
    screenCaptureClients: attempt(() => {
      const clients: Client[] = [];
      const now = unixSeconds();
      for (const [grant, lookup] of captures)
        if (isCurrentMatch(lookup(grantKey(grant)), grant, now))
          clients.push(grant.client);
      return clients;
    }),
    apply: (uid: string, backup = true) => applyChanges(changes, uid, baseline, backup),
  };
});

export const inspect = Effect.fn(function* (
  installed: Client[],
  targets: Client[],
  userPath: string,
  mode: Mode,
  arctis: Client | undefined,
) {
  const fs = yield* FileSystem.FileSystem;
  const plans = yield* attempt(() => plansFor(installed, targets, userPath, arctis));
  const systemPath = yield* fs.realPath(policy.databases.system);
  if (systemPath === (yield* fs.realPath(userPath)))
    return yield* Effect.fail(
      new Error("System and user TCC database paths resolve to the same file"),
    );
  return yield* inspectPlans(plans, mode);
});

const applyPlan = (plan: Plan, baseline: Baseline) =>
  attempt(() =>
    plan.db
      .transaction(() => {
        compareSchema(plan.db, baseline);
        const insert = prepareInsert(plan.db);
        plan.reset.clear();
        const lastModified = unixSeconds();
        for (const grant of plan.seed) {
          const key = grantKey(grant);
          insert(grant, key, lastModified);
          const saved = plan.lookup(key).exact;
          if (
            !saved ||
            !matches(saved, grant) ||
            saved.authReason !== policy.authorization.reason ||
            saved.policyId !== null ||
            saved.lastModified !== lastModified
          )
            throw new Error(`Could not verify TCC insert: ${describeGrant(grant)}`);
        }
      })
      .immediate(),
  );

const backupPlans = Effect.fn(function* (plans: Plan[], uid: string) {
  const fs = yield* FileSystem.FileSystem;
  const backup = join(policy.backups, new Date().toISOString().replaceAll(":", "-"));
  yield* fs.makeDirectory(backup, { recursive: true, mode: backupDirectoryMode });
  for (const plan of plans) {
    const path = join(
      backup,
      plan.path === policy.databases.system ? "system.db" : `user-${uid}.db`,
    );
    yield* fs.writeFile(path, yield* attempt(() => plan.db.serialize()), {
      mode: backupFileMode,
    });
  }
  console.log(`TCC backups: ${backup}`);
});

const applyChanges = Effect.fn(function* (
  plans: Plan[],
  uid: string,
  baseline: Baseline,
  backup: boolean,
) {
  const pending = plans.filter((plan) => plan.seed.length > 0 || plan.reset.count > 0);
  if (pending.length === 0) return;
  for (const plan of pending) yield* attempt(() => plan.reset.verify());
  if (backup) yield* backupPlans(pending, uid);

  const committed: string[] = [];
  for (const plan of pending) {
    yield* applyPlan(plan, baseline).pipe(
      Effect.mapError((error) => {
        const previous =
          committed.length === 0
            ? "No TCC database committed"
            : `Already committed: ${committed.join(", ")}`;
        return new Error(
          `${plan.path}: ${error.message}. ${previous}. Daemons not refreshed`,
        );
      }),
    );
    committed.push(plan.path);
    console.log(
      `${plan.path}: removed ${plan.reset.count} local TCC decisions; seeded ${plan.seed.length} declared decisions`,
    );
  }
  yield* refreshDaemons(committed, uid);
  console.log("Stored TCC decisions changed. Running apps may need relaunching");
});

const refreshDaemons = Effect.fn(function* (committed: string[], uid: string) {
  // Leave already committed rows intact if a daemon refresh fails
  const owners = committed.map((path) =>
    path === policy.databases.system ? rootUid : uid,
  );
  for (const owner of owners) {
    const pids = yield* findDaemons(owner);
    if (pids.code !== 0 && pids.code !== pgrepNoMatches)
      return yield* Effect.fail(
        new Error(
          `TCC committed, but could not find the daemon for UID ${owner}: ${pids.stderr.trim()}`,
        ),
      );
    const values = readPids(pids.stdout);
    if (values.length > 0)
      yield* run(["/bin/kill", "-TERM", ...values], { capture: true }).pipe(
        Effect.mapError(
          (error) =>
            new Error(
              `TCC committed, but daemon refresh failed for UID ${owner}: ${error.message}`,
            ),
        ),
      );
  }
});
