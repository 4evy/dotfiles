import policy from "@dotfiles/repo/data/macos/permissions";
import type { Client, Clients } from "./clients.ts";
import {
  tccAnyTarget,
  tccClientTypes,
  tccNoTarget,
  tccNoTargetType,
  tccServicePrefix,
} from "./schema.ts";

export const screenCaptureApplications = new Map<
  string,
  { reminderKey: string | null }
>(Object.entries(policy.screenCapture));

export type Grant = {
  service: string;
  client: Client;
  target:
    | {
        identifier: string;
        type: number | null;
        requirement: Buffer | null;
      }
    | undefined;
  authValue: number;
  authVersion: number;
};

export type GrantPlan = { path: string; grants: Grant[] };

type Target = NonNullable<Grant["target"]>;

// The projection consumed by grant matching, not the SQLite table schema
export type Access = {
  authValue: number;
  authReason: number;
  authVersion: number;
  csreq: Uint8Array | null;
  policyId: number | null;
  indirectObjectIdentifierType: number | null;
  indirectObjectIdentifier: string;
  indirectObjectCodeIdentity: Uint8Array | null;
  flags: number | null;
  lastModified: number;
};

type Authorization = {
  value: number;
  version: number;
};

const authorizationOverrides: Record<string, Authorization> =
  policy.authorization.serviceOverrides;

function grantFor(service: string, client: Client, target?: Target): Grant {
  const authorization = authorizationOverrides[service] ?? policy.authorization;
  return {
    service: `${tccServicePrefix}${service}`,
    client,
    target,
    authValue: authorization.value,
    authVersion: authorization.version,
  };
}

export type GrantKey = {
  service: string;
  client: string;
  clientType: number;
  target: string;
};

export function grantKey(grant: Grant): GrantKey {
  return {
    service: grant.service,
    client: grant.client.identifier,
    clientType: grant.client.type,
    target: grant.target?.identifier ?? tccNoTarget,
  };
}

export function describeGrant(grant: Grant): string {
  const { service, client, target } = grantKey(grant);
  return `${service.slice(tccServicePrefix.length)}: ${JSON.stringify(client)}${
    target === tccNoTarget ? "" : ` → ${JSON.stringify(target)}`
  }`;
}

export function targetType(grant: Grant): number | null {
  return grant.target ? grant.target.type : tccNoTargetType;
}

function equalRequirement(left: Uint8Array | null, right: Uint8Array | null): boolean {
  return left === null
    ? right === null
    : right !== null && Buffer.compare(left, right) === 0;
}

type PendingPlan = { path: string; grants: Map<string, Grant> };

function collectGrant(plan: PendingPlan, grant: Grant) {
  const { service, client, clientType, target } = grantKey(grant);
  if (grant.target && (target === tccNoTarget || target === tccAnyTarget))
    throw new Error(`Reserved TCC target: ${describeGrant(grant)}`);
  // The native primary key excludes both signing requirements and target type
  const key = JSON.stringify([service, client, clientType, target]);
  const previous = plan.grants.getOrInsert(key, grant);
  if (previous === grant) return;
  if (
    previous.authValue !== grant.authValue ||
    previous.authVersion !== grant.authVersion ||
    targetType(previous) !== targetType(grant) ||
    !equalRequirement(previous.client.requirement, grant.client.requirement) ||
    !equalRequirement(
      previous.target?.requirement ?? null,
      grant.target?.requirement ?? null,
    )
  ) {
    throw new Error(`Conflicting TCC plan for ${describeGrant(grant)} in ${plan.path}`);
  }
}

function collectServices(
  plan: PendingPlan,
  subjects: ReadonlyMap<string, Client>,
  services: Record<string, string[]>,
) {
  for (const [service, identifiers] of Object.entries(services)) {
    for (const identifier of identifiers) {
      const subject = subjects.get(identifier);
      if (subject) collectGrant(plan, grantFor(service, subject));
    }
  }
}

function collectTargetedGrants(
  plan: PendingPlan,
  subjects: ReadonlyMap<string, Client>,
  targets: ReadonlyMap<string, Client>,
) {
  for (const [service, pairs] of Object.entries(policy.services.applicationTargets)) {
    for (const [identifier, receivers] of Object.entries(pairs)) {
      const subject = subjects.get(identifier);
      if (!subject) continue;
      for (const receiver of receivers) {
        const target = targets.get(receiver);
        if (target) collectGrant(plan, grantFor(service, subject, target));
      }
    }
  }
}

export function plansFor(clients: Clients, userPath: string): GrantPlan[] {
  const system = { path: policy.databases.system, grants: new Map<string, Grant>() };
  const user = { path: userPath, grants: new Map<string, Grant>() };
  if (clients.arctis) collectGrant(system, grantFor("ListenEvent", clients.arctis));
  for (const client of clients.fullDiskAccess)
    collectGrant(system, grantFor("SystemPolicyAllFiles", client));

  // Discovery establishes identity, not permission. Never match an unsigned
  // executable by its bundle's self-reported identifier
  const targets = new Map<string, Client>();
  const subjects = new Map<string, Client>();
  for (const app of clients.applications) {
    if (app.type !== tccClientTypes.bundleIdentifier) continue;
    targets.set(app.identifier, app);
    if (app.grantPermissions) subjects.set(app.identifier, app);
  }
  collectServices(system, subjects, policy.services.system);
  collectServices(user, subjects, policy.services.user);
  for (const identifier of screenCaptureApplications.keys()) {
    const subject = subjects.get(identifier);
    if (subject) collectGrant(system, grantFor("ScreenCapture", subject));
  }
  collectTargetedGrants(user, subjects, targets);
  return [system, user].map(({ path, grants }) => ({
    path,
    grants: [...grants.values()],
  }));
}

export function matches(row: Access, grant: Grant): boolean {
  return (
    row.authValue === grant.authValue &&
    row.authVersion === grant.authVersion &&
    row.flags === policy.authorization.flags &&
    row.indirectObjectIdentifierType === targetType(grant) &&
    equalRequirement(row.csreq, grant.client.requirement) &&
    equalRequirement(row.indirectObjectCodeIdentity, grant.target?.requirement ?? null)
  );
}
