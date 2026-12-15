import type { Database } from "bun:sqlite";
import policy from "@dotfiles/repo/data/macos/permissions";
import { type Access, type Grant, type GrantKey, targetType } from "../grants.ts";
import { tccAnyTarget, tccIndirectObjectTypes, tccNoTarget } from "../schema.ts";
import type { Baseline } from "./baseline.ts";

export type StoredDecision = {
  exact: Access | undefined;
  overlap: boolean;
  managed: boolean;
};

export type FineGrainedDecision = {
  authValue: number;
  authReason: number;
};

type AccessColumn = {
  name: string;
  notnull: 0 | 1;
  dflt_value: string | null;
  hidden: 0 | 1 | 2 | 3;
};

// pragma_table_xinfo uses nonzero values for hidden or generated columns
const normalColumn = 0;
const fineGrainedTablePattern = /^fine_grained_table_[A-Za-z0-9_]+$/;

// Fields supplied by the grant writer, not a declaration of Apple's schema
const writeColumns = [
  "service",
  "client",
  "client_type",
  "auth_value",
  "auth_reason",
  "auth_version",
  "csreq",
  "policy_id",
  "indirect_object_identifier_type",
  "indirect_object_identifier",
  "indirect_object_code_identity",
  "flags",
  "last_modified",
] as const;

const fineGrainedWriteColumns = [
  "service",
  "category",
  "category_type",
  "client",
  "client_type",
  "auth_value",
  "auth_reason",
  "indirect_object_identifier",
] as const;

function quoteFineGrainedTable(tableName: string) {
  if (!fineGrainedTablePattern.test(tableName))
    throw new Error(`Invalid TCC fine-grained table name: ${tableName}`);
  return `main."${tableName}"`;
}

function hasTable(db: Database, tableName: string) {
  return (
    db
      .query<{ present: 1 }, [string]>(
        "SELECT 1 AS present FROM main.sqlite_schema WHERE type = 'table' AND name = ?",
      )
      .get(tableName) != null
  );
}

export function prepareLookup(db: Database, baseline: Baseline, policyOnly = false) {
  // Treat overlapping rows as possible decisions, not as effective-access proof
  const accessRows = db.prepare<
    Access,
    [
      service: GrantKey["service"],
      client: GrantKey["client"],
      clientType: GrantKey["clientType"],
      target: GrantKey["target"],
      anyTarget: typeof tccAnyTarget,
      noTarget: typeof tccNoTarget,
    ]
  >(`
    SELECT auth_value AS authValue, auth_reason AS authReason, auth_version AS authVersion,
           csreq, policy_id AS policyId, flags, last_modified AS lastModified,
           indirect_object_identifier_type AS indirectObjectIdentifierType,
           indirect_object_identifier AS indirectObjectIdentifier,
           indirect_object_code_identity AS indirectObjectCodeIdentity
    FROM main.access
    WHERE service = ?1 AND client = ?2 AND client_type = ?3
      AND (indirect_object_identifier IN (?4, ?5, ?6) OR ?4 = ?6)
      ${policyOnly ? "AND policy_id IS NOT NULL" : ""}
  `);
  // Some TCC schemas omit this table. Where present, tccd probes it by client
  // and service (plus composed parent services) without an indirect target
  const managed = hasTable(db, "managed_overrides")
    ? db.prepare<{ present: 1 }, [string, string, number]>(
        "SELECT 1 AS present FROM main.managed_overrides WHERE service = ? AND client = ? AND client_type = ? LIMIT 1",
      )
    : undefined;
  const hasManagedOverride = (key: GrantKey) => {
    if (!managed) return false;
    if (managed.get(key.service, key.client, key.clientType) != null) return true;
    const parents = baseline.compositionParents.get(key.service);
    return (
      parents?.some(
        (parent) => managed.get(parent, key.client, key.clientType) != null,
      ) ?? false
    );
  };
  return (key: GrantKey): StoredDecision => {
    const rows = accessRows.all(
      key.service,
      key.client,
      key.clientType,
      key.target,
      tccAnyTarget,
      tccNoTarget,
    );
    let exact: Access | undefined;
    let overlap = false;
    for (const row of rows) {
      if (row.indirectObjectIdentifier === key.target) exact ??= row;
      else overlap = true;
      if (exact && overlap) break;
    }
    return {
      exact,
      overlap,
      managed: hasManagedOverride(key),
    };
  };
}

export function prepareFineGrainedLookup(db: Database, tableName: string) {
  const table = quoteFineGrainedTable(tableName);
  if (!hasTable(db, tableName)) return () => undefined;
  const statement = db.prepare<
    FineGrainedDecision,
    [
      service: string,
      category: string,
      categoryType: number,
      client: string,
      clientType: number,
      indirectObjectIdentifier: typeof tccNoTarget,
    ]
  >(`
    SELECT auth_value AS authValue, auth_reason AS authReason
    FROM ${table}
    WHERE service = ?1 AND category = ?2 AND category_type = ?3
      AND client = ?4 AND client_type = ?5 AND indirect_object_identifier = ?6
  `);
  return (grant: Grant, category: string): FineGrainedDecision | undefined =>
    statement.get(
      grant.service,
      category,
      tccIndirectObjectTypes.dataContainerOwnerIdentifier,
      grant.client.identifier,
      grant.client.type,
      tccNoTarget,
    ) ?? undefined;
}

export type AccessReset = {
  count: number;
  fineGrainedCount: number;
  verify: () => void;
  clear: () => void;
};

type FineGrainedResetTarget = {
  table: string;
  preserved: number;
  removable: number;
  countTotal: ReturnType<Database["prepare"]>;
  countRemovable: ReturnType<Database["prepare"]>;
  deleteOrphans: ReturnType<Database["prepare"]>;
};

function prepareFineGrainedResetTargets(
  db: Database,
  baseline: Baseline,
): FineGrainedResetTarget[] {
  const targets: FineGrainedResetTarget[] = [];
  for (const tableName of baseline.fineGrainedTables.keys()) {
    if (!hasTable(db, tableName)) continue;
    const table = quoteFineGrainedTable(tableName);
    const countTotal = db.prepare<{ count: number }, []>(
      `SELECT count(*) AS count FROM ${table}`,
    );
    const countRemovable = db.prepare<{ count: number }, []>(`
      SELECT count(*) AS count
      FROM ${table} fg
      LEFT JOIN main.access a
        ON a.service = fg.service
        AND a.client = fg.client
        AND a.client_type = fg.client_type
        AND a.indirect_object_identifier = fg.indirect_object_identifier
      WHERE a.policy_id IS NULL
    `);
    const deleteOrphans = db.prepare(`
      DELETE FROM ${table}
      WHERE NOT EXISTS (
        SELECT 1 FROM main.access a
        WHERE a.service = ${table}.service
          AND a.client = ${table}.client
          AND a.client_type = ${table}.client_type
          AND a.indirect_object_identifier = ${table}.indirect_object_identifier
      )
    `);
    const total = countTotal.get()?.count ?? 0;
    const removable = countRemovable.get()?.count ?? 0;
    targets.push({
      table,
      preserved: total - removable,
      removable,
      countTotal,
      countRemovable,
      deleteOrphans,
    });
  }
  return targets;
}

export function prepareReset(db: Database, baseline: Baseline): AccessReset {
  const version = db.prepare<{ data_version: number }, []>("PRAGMA main.data_version");
  const before = version.get()?.data_version;
  const localRows = "main.access WHERE policy_id IS NULL";
  const count =
    db
      .prepare<{ count: number }, []>(`SELECT count(*) AS count FROM ${localRows}`)
      .get()?.count ?? 0;
  const fineGrainedTargets = prepareFineGrainedResetTargets(db, baseline);
  const fineGrainedCount = fineGrainedTargets.reduce(
    (sum, target) => sum + target.removable,
    0,
  );
  const verify = () => {
    if (version.get()?.data_version !== before)
      throw new Error("TCC changed since preview. Review the reset again");
  };
  return {
    count,
    fineGrainedCount,
    verify,
    clear() {
      verify();
      const { changes } = db.prepare(`DELETE FROM ${localRows}`).run();
      if (changes !== count)
        throw new Error("TCC reset did not remove the previewed rows");
      for (const target of fineGrainedTargets) {
        target.deleteOrphans.run();
        const remaining = (target.countTotal.get() as { count: number } | null)?.count;
        const remainingRemovable = (
          target.countRemovable.get() as { count: number } | null
        )?.count;
        if (remaining !== target.preserved || remainingRemovable !== 0)
          throw new Error(
            `TCC reset did not remove the previewed rows in ${target.table}`,
          );
      }
    },
  };
}

function validateTableColumns(
  db: Database,
  tableName: string,
  expectedColumns: readonly string[],
) {
  const columns = db
    .query<AccessColumn, [string]>(
      `SELECT name, "notnull", dflt_value, hidden FROM pragma_table_xinfo(?, 'main')`,
    )
    .all(tableName);
  const writable = new Map<string, AccessColumn>();
  for (const column of columns) {
    if (column.hidden === normalColumn) writable.set(column.name.toLowerCase(), column);
  }
  for (const name of expectedColumns) {
    if (!writable.delete(name))
      throw new Error(`${db.filename}: ${tableName}.${name} is not a writable column`);
  }
  for (const { name, notnull, dflt_value } of writable.values()) {
    if (notnull && (dflt_value === null || /^[\s()]*null[\s()]*$/i.test(dflt_value)))
      throw new Error(
        `${db.filename}: ${tableName}.${name} requires a value with no usable default`,
      );
  }
}

export function validateWrites(db: Database) {
  validateTableColumns(db, "access", writeColumns);
}

export function validateFineGrainedWrites(db: Database, tableName: string) {
  validateTableColumns(db, tableName, fineGrainedWriteColumns);
}

export function prepareInsert(db: Database) {
  const insert = db.prepare(
    `INSERT INTO main.access (${writeColumns.join(", ")}) VALUES (${writeColumns.map(() => "?").join(", ")})`,
  );
  return (grant: Grant, key: GrantKey, lastModified: number) => {
    insert.run(
      key.service,
      key.client,
      key.clientType,
      grant.authValue,
      policy.authorization.reason,
      grant.authVersion,
      grant.client.requirement,
      null,
      targetType(grant),
      key.target,
      grant.target?.requirement ?? null,
      policy.authorization.flags,
      lastModified,
    );
  };
}

export function prepareFineGrainedInsert(db: Database, tableName: string) {
  const table = quoteFineGrainedTable(tableName);
  const insert = db.prepare(
    `INSERT INTO ${table} (${fineGrainedWriteColumns.join(", ")}) VALUES (${fineGrainedWriteColumns.map(() => "?").join(", ")})`,
  );
  return (grant: Grant, category: string) => {
    insert.run(
      grant.service,
      category,
      tccIndirectObjectTypes.dataContainerOwnerIdentifier,
      grant.client.identifier,
      grant.client.type,
      grant.authValue,
      policy.authorization.reason,
      tccNoTarget,
    );
  };
}
