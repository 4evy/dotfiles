import { basename, dirname, join, resolve } from "node:path";
import { Effect, FileSystem } from "effect";
import {
  isDirectory,
  isWithin,
  marshalPrettyJSON,
  parseJSONObject,
  pathExists,
  privateDirectoryMode,
  RecordValidationError,
  readUTF8,
  validate,
  writePrivate,
} from "./files.ts";
import {
  collectionNames,
  comparableRecord,
  decodeRecord,
  equalCollections,
  formatVersion,
  indexName,
  type RecordItem,
  recordCount,
  type Vault,
  validateCollections,
} from "./vault.ts";

const groupAndOtherPermissionBits = 0o077;
const formatFilename = "format.json";
const metadataFilename = "metadata.json";
const bodyFilename = "body";
// Match the signed 64-bit index bound accepted by the records command
const maxRecordIndex = (1n << 63n) - 1n;

export function unpackWorkspace(v: Vault, destination: string) {
  return Effect.gen(function* () {
    const fs = yield* FileSystem.FileSystem;
    const { root, created } = yield* prepareDestination(v, destination);
    const value = yield* v.decryptCollections();
    const plan = yield* validate(() => planWorkspace(root, value));
    const write = writeWorkspacePlan(plan).pipe(
      Effect.andThen(v.stdout(`unpacked ${recordCount(value)} records into ${root}\n`)),
    );
    const cleanup = Effect.gen(function* () {
      if (created) return yield* fs.remove(root, { recursive: true, force: true });
      if (!(yield* directoryEmpty(root)))
        yield* v.stderr(`records: protected workspace retained at ${root}\n`);
    });
    yield* Effect.uninterruptibleMask((restore) =>
      Effect.gen(function* () {
        if (created) yield* fs.makeDirectory(root, { mode: privateDirectoryMode });
        yield* restore(write).pipe(Effect.onError(() => Effect.ignore(cleanup)));
      }),
    );
  });
}

export function packWorkspace(v: Vault, source: string) {
  return Effect.gen(function* () {
    const root = yield* existingWorkspace(v, source);
    const value = yield* readWorkspace(root);
    const current = yield* v.decryptCollections();
    if (equalCollections(value, current)) {
      yield* v.stdout("records unchanged\n");
      return;
    }
    yield* v.packCollections(value);
  });
}

function prepareDestination(v: Vault, destination: string) {
  return Effect.gen(function* () {
    const fs = yield* FileSystem.FileSystem;
    const path = resolve(destination);
    if (yield* pathExists(path)) {
      if (
        !(yield* isDirectory(path)) ||
        !(yield* directoryEmpty(path).pipe(Effect.orElseSucceed(() => false)))
      )
        return yield* Effect.fail(
          new Error(`workspace must be an empty directory: ${path}`),
        );
      return { root: yield* existingWorkspace(v, path), created: false };
    }
    if (!(yield* isDirectory(dirname(path))))
      return yield* Effect.fail(
        new Error(`workspace parent does not exist: ${dirname(path)}`),
      );
    const parent = yield* fs.realPath(dirname(path));
    const root = join(parent, basename(path));
    if (isWithin(v.repository, root))
      return yield* Effect.fail(
        new Error("plaintext workspaces must be outside the repository"),
      );
    return { root, created: true };
  });
}

export function existingWorkspace(v: Vault, source: string) {
  return Effect.gen(function* () {
    const fs = yield* FileSystem.FileSystem;
    const requested = resolve(source);
    const info = yield* fs
      .lstat(requested)
      .pipe(
        Effect.mapError(() => new Error(`workspace is not a directory: ${requested}`)),
      );
    if (info.type === "SymbolicLink")
      return yield* Effect.fail(
        new Error(`workspace must not be a symlink: ${requested}`),
      );
    if (info.type !== "Directory")
      return yield* Effect.fail(
        new Error(`workspace is not a directory: ${requested}`),
      );
    const path = yield* fs.realPath(requested);
    if (isWithin(v.repository, path))
      return yield* Effect.fail(
        new Error("plaintext workspaces must be outside the repository"),
      );
    const resolvedInfo = yield* fs.lstat(path);
    if ((resolvedInfo.mode & groupAndOtherPermissionBits) !== 0)
      return yield* Effect.fail(
        new Error("workspace permissions must not grant group or other access"),
      );
    return path;
  });
}

type WorkspaceEntry = { path: string; body?: string };

function planWorkspace(
  root: string,
  value: Record<string, RecordItem[]>,
): WorkspaceEntry[] {
  validateCollections(value);
  const plan: WorkspaceEntry[] = [
    {
      path: join(root, formatFilename),
      body: `${marshalPrettyJSON({ collections: collectionNames, version: formatVersion })}\n`,
    },
  ];
  for (const collection of collectionNames) {
    const collectionRoot = join(root, collection);
    plan.push({ path: collectionRoot });
    const items = value[collection];
    if (!items) throw new RecordValidationError(`missing collection: ${collection}`);
    for (const [index, item] of items.entries()) {
      const recordRoot = join(collectionRoot, indexName(index));
      const { body, ...metadata } = comparableRecord(item);
      plan.push(
        { path: recordRoot },
        {
          path: join(recordRoot, metadataFilename),
          body: `${marshalPrettyJSON(metadata)}\n`,
        },
        { path: join(recordRoot, bodyFilename), body },
      );
    }
  }
  return plan;
}

function writeWorkspacePlan(plan: WorkspaceEntry[]) {
  return Effect.gen(function* () {
    const fs = yield* FileSystem.FileSystem;
    for (const entry of plan) {
      if (entry.body === undefined)
        yield* fs.makeDirectory(entry.path, { mode: privateDirectoryMode });
      else yield* writePrivate(entry.path, entry.body);
    }
  });
}

export function writeWorkspace(root: string, value: Record<string, RecordItem[]>) {
  return validate(() => planWorkspace(root, value)).pipe(
    Effect.flatMap(writeWorkspacePlan),
  );
}

export function readWorkspace(root: string) {
  return Effect.gen(function* () {
    const fs = yield* FileSystem.FileSystem;
    yield* assertEntries(root, [formatFilename, ...collectionNames]);
    const formatPath = join(root, formatFilename);
    const format = yield* parseJSONObject(formatPath, "workspace format");
    if (Object.keys(format).some((key) => key !== "collections" && key !== "version"))
      return yield* Effect.fail(
        new Error("workspace format is not valid JSON (unknown field)"),
      );
    if (
      format.version !== formatVersion ||
      !Array.isArray(format.collections) ||
      !equalNames(format.collections, collectionNames)
    )
      return yield* Effect.fail(new Error("unsupported workspace format"));
    const result: Record<string, RecordItem[]> = {};
    for (const collection of collectionNames) {
      const collectionRoot = join(root, collection);
      if (!(yield* isDirectory(collectionRoot)))
        return yield* Effect.fail(
          new Error(`missing collection directory: ${collection}`),
        );
      const entries = (yield* fs.readDirectory(collectionRoot)).sort();
      const items: RecordItem[] = [];
      for (const [index, name] of entries.entries()) {
        const recordRoot = join(collectionRoot, name);
        if (name !== indexName(index) || !(yield* isDirectory(recordRoot)))
          return yield* Effect.fail(
            new Error(
              `${collection} record directories must be contiguous and zero-padded`,
            ),
          );
        items.push(yield* readWorkspaceRecord(recordRoot, collection, index));
      }
      result[collection] = items;
    }
    yield* validate(() => validateCollections(result));
    return result;
  });
}

function readWorkspaceRecord(root: string, collection: string, index: number) {
  return Effect.gen(function* () {
    yield* assertEntries(root, [bodyFilename, metadataFilename]);
    const label = `${collection} record ${indexName(index)}`;
    const metadata = yield* parseJSONObject(
      join(root, metadataFilename),
      `${label} metadata`,
    );
    const bodyPath = join(root, bodyFilename);
    metadata.body = yield* readUTF8(
      bodyPath,
      `${label} body`,
      `${label} body must be a regular file`,
    );
    return yield* validate(() => decodeRecord(metadata, collection, index));
  });
}

function assertEntries(directory: string, expected: readonly string[]) {
  return Effect.gen(function* () {
    const fs = yield* FileSystem.FileSystem;
    if (!equalNames(yield* fs.readDirectory(directory), expected))
      return yield* Effect.fail(
        new Error(`unexpected files in protected workspace: ${directory}`),
      );
  });
}

function equalNames(actual: readonly unknown[], expected: readonly string[]): boolean {
  const names = new Set(actual);
  return names.size === expected.length && expected.every((name) => names.has(name));
}

export function directoryEmpty(path: string) {
  return Effect.gen(function* () {
    const fs = yield* FileSystem.FileSystem;
    return (yield* fs.readDirectory(path)).length === 0;
  });
}

export function validateEditTarget(collection: string, index: string): void {
  if (index !== "" && collection === "")
    throw new RecordValidationError("an index requires a collection");
  if (collection !== "" && !collectionNames.includes(collection))
    throw new RecordValidationError(`unknown collection: ${collection}`);
  if (index === "") return;
  if (/^[+-]?\d+$/.test(index)) {
    const value = BigInt(index);
    if (value >= 0n && value <= maxRecordIndex) return;
  }
  throw new RecordValidationError("record index must be a non-negative integer");
}
