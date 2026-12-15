import { basename, dirname, join, resolve } from "node:path";
import { isDeepStrictEqual } from "node:util";
import { safeRelativePath } from "@dotfiles/core/paths";
import { exitCode } from "@dotfiles/runtime/process";
import {
  Data,
  Effect,
  Record as EffectRecord,
  Equivalence,
  FileSystem,
  Predicate,
  Stream,
} from "effect";
import { ChildProcess } from "effect/process";
import * as v from "valibot";
import { walkUp } from "walk-up-path";
import {
  isExecutable,
  isRegular,
  marshalJSON,
  parseJSON,
  privateDirectoryMode,
  RecordValidationError,
  replaceTextFile,
  validate,
  writeOutput,
  writePrivate,
} from "./files.ts";

export const formatVersion = 1;
export const layoutVersion = 2;
const recordIndexDigits = 3;
const vaultRelativePath = "secrets/records.yaml";
const sopsConfigFilename = ".sops.yaml";
const sopsItemsPath = '["items"]';

export interface RecordRef {
  collection: string;
  index: number;
  record: RecordItem;
}

export function* records(value: Record<string, RecordItem[]>): Generator<RecordRef> {
  for (const collection of collectionNames) {
    for (const [index, record] of (value[collection] ?? []).entries()) {
      yield { collection, index, record };
    }
  }
}

export function validRelativePath(value: string): boolean {
  return value.isWellFormed() && !value.includes("\0") && safeRelativePath(value);
}

const systemSchema = v.picklist(["darwin", "linux"]);
const bodySchema = v.pipe(
  v.string(),
  v.check((value) => value.isWellFormed()),
);
// Serialized records have no defaults and reject unknown fields at every level
const recordSchema = v.strictObject({
  body: bodySchema,
  executable: v.boolean(),
  paths: v.pipe(
    v.array(v.pipe(v.string(), v.check(validRelativePath))),
    v.minLength(1),
    v.check((paths) => new Set(paths).size === paths.length),
  ),
  private: v.boolean(),
  render: v.boolean(),
  systems: v.pipe(
    v.array(systemSchema),
    v.check((systems) => new Set(systems).size === systems.length),
  ),
  variants: v.exactOptional(
    v.array(
      v.strictObject({
        system: systemSchema,
        hostname: v.exactOptional(v.pipe(bodySchema, v.minLength(1))),
        body: bodySchema,
      }),
    ),
  ),
});
export type RecordItem = v.InferOutput<typeof recordSchema>;
export const collectionNames: readonly string[] = ["t0"];

export function indexName(index: number): string {
  return String(index).padStart(recordIndexDigits, "0");
}

function recordLabel(collection: string, index: number): string {
  return `${collection} record ${indexName(index)}`;
}

export function decodeRecord(
  value: unknown,
  collection: string,
  index: number,
): RecordItem {
  const label = recordLabel(collection, index);
  if (!collectionNames.includes(collection))
    throw new RecordValidationError(`unknown collection: ${collection}`);
  const result = v.safeParse(recordSchema, value, { abortEarly: true });
  if (!result.success) {
    // Report schema paths and constraints, never private values or messages
    const failure = result.issues[0];
    const location =
      failure.type === "strict_object" ? failure.path?.slice(0, -1) : failure.path;
    const path = location?.map((item) => String(item.key)).join("/") ?? "";
    throw new RecordValidationError(
      `${label} invalid field /${path} (${failure.type})`,
    );
  }
  return result.output;
}

function validateVariants(record: RecordItem, collection: string, index: number): void {
  const selectors = new Set<string>();
  for (const variant of record.variants ?? []) {
    const selector = `${variant.system}\0${variant.hostname ?? ""}`;
    if (selectors.has(selector)) {
      throw new RecordValidationError(
        `${recordLabel(collection, index)} has duplicate platform variants`,
      );
    }
    selectors.add(selector);
  }
}

export function validateCollections(value: Record<string, RecordItem[]>): void {
  if (
    Object.keys(value).length !== collectionNames.length ||
    !collectionNames.every((key) => Object.hasOwn(value, key))
  ) {
    throw new RecordValidationError(
      `manifest must contain exactly ${collectionNames.join(", ")}`,
    );
  }
  for (const collection of collectionNames) {
    const items = value[collection];
    if (!Array.isArray(items))
      throw new RecordValidationError(`${collection} manifest must be an array`);
    const targets = new Set<string>();
    for (const [index, item] of items.entries()) {
      const record = decodeRecord(item, collection, index);
      validateVariants(record, collection, index);
      for (const target of record.paths) {
        if (targets.has(target))
          throw new RecordValidationError(`${collection} destinations must be unique`);
        targets.add(target);
      }
    }
  }
}

// Workspace metadata omits empty variant lists
export function comparableRecord(record: RecordItem) {
  if (record.variants?.length !== 0) return record;
  const { variants: _, ...base } = record;
  return base;
}

export const equalCollections = Equivalence.Record(
  Equivalence.Array(Equivalence.mapInput(isDeepStrictEqual, comparableRecord)),
);

export function recordCount(value: Record<string, RecordItem[]>): number {
  return Object.values(value).reduce((count, items) => count + items.length, 0);
}

export class Vault extends Data.Class<{
  repository: string;
  file: string;
  marker: string;
  source: string;
  searchIgnore: string;
  sops: string;
}> {
  stdout(value: string) {
    return writeOutput("stdout", value);
  }

  stderr(value: string) {
    return writeOutput("stderr", value);
  }

  static create() {
    return Effect.gen(function* () {
      const fs = yield* FileSystem.FileSystem;
      const configured = process.env.RECORDS_REPOSITORY;
      const repository = yield* fs
        .realPath(configured ?? (yield* defaultRepository()))
        .pipe(
          Effect.map(resolve),
          Effect.mapError(() => new Error("resolve records repository failed")),
        );
      return new Vault({
        repository,
        file: resolve(process.env.RECORDS_FILE ?? join(repository, vaultRelativePath)),
        marker: resolve(
          process.env.RECORDS_MARKER ?? join(repository, ".records-unpacked"),
        ),
        source: resolve(
          process.env.RECORDS_SOURCE ?? join(repository, "home", "records"),
        ),
        searchIgnore: resolve(
          process.env.RECORDS_SEARCH_IGNORE ?? join(repository, ".ignore"),
        ),
        sops: process.env.RECORDS_SOPS ?? "sops",
      });
    });
  }

  decryptCollections(file: string = this.file) {
    return Effect.gen({ self: this }, function* () {
      const output = yield* this.runSOPS(
        undefined,
        "decrypt",
        "--input-type",
        "yaml",
        "--output-type",
        "json",
        "--extract",
        sopsItemsPath,
        file,
      );
      return yield* validate(() => {
        const items = parseJSON(output, "encrypted manifest");
        if (!Predicate.isObject(items))
          throw new RecordValidationError("encrypted manifest must be an object");
        const result: Record<string, RecordItem[]> = {};
        for (const collection of collectionNames) {
          if (!Object.hasOwn(items, collection))
            throw new RecordValidationError(
              `encrypted manifest is missing a collection (${collection})`,
            );
          const manifest = items[collection];
          if (typeof manifest !== "string")
            throw new RecordValidationError(
              `encrypted ${collection} manifest must be a string`,
            );
          const rawRecords = parseJSON(manifest, "encrypted manifest");
          if (!Array.isArray(rawRecords))
            throw new RecordValidationError(`${collection} manifest must be an array`);
          result[collection] = rawRecords.map((record, index) =>
            decodeRecord(record, collection, index),
          );
        }
        validateCollections(result);
        return result;
      });
    });
  }

  packCollections(value: Record<string, RecordItem[]>) {
    return Effect.gen({ self: this }, function* () {
      const encoded = yield* validate(() => {
        validateCollections(value);
        return marshalJSON(EffectRecord.map(value, marshalJSON));
      });
      yield* this.replaceVault(encoded, value);
      yield* this.stdout(
        `packed ${recordCount(value)} records into the encrypted vault\n`,
      );
    });
  }

  private replaceVault(encodedItems: string, expected: Record<string, RecordItem[]>) {
    return Effect.scoped(
      Effect.gen({ self: this }, function* () {
        const fs = yield* FileSystem.FileSystem;
        const info = yield* fs.stat(this.file);
        const directory = yield* fs.makeTempDirectoryScoped({
          directory: dirname(this.file),
          prefix: `${basename(this.file)}.sops.`,
        });
        yield* fs.chmod(directory, privateDirectoryMode);
        const scratch = join(directory, "vault.yaml");
        yield* writePrivate(scratch, yield* fs.readFile(this.file));
        yield* this.runSOPS(
          encodedItems,
          "--filename-override",
          this.file,
          "set",
          "--input-type",
          "yaml",
          "--output-type",
          "yaml",
          "--idempotent",
          "--value-stdin",
          scratch,
          sopsItemsPath,
        );
        const roundTrip = yield* this.decryptCollections(scratch);
        if (!equalCollections(roundTrip, expected))
          return yield* Effect.fail(new Error("encrypted vault did not round-trip"));
        yield* replaceTextFile(this.file, yield* fs.readFile(scratch), info.mode);
      }),
    );
  }

  private runSOPS(input: string | undefined, ...arguments_: string[]) {
    return Effect.scoped(
      Effect.gen({ self: this }, function* () {
        const env = { ...process.env };
        const config = join(this.repository, sopsConfigFilename);
        if (
          !env.SOPS_CONFIG &&
          (yield* isRegular(config).pipe(Effect.orElseSucceed(() => false)))
        )
          env.SOPS_CONFIG = config;
        const helper = join(
          this.repository,
          "home",
          "files",
          ".local",
          "lib",
          "sops",
          "sops.sh",
        );
        if (
          !env.SOPS_AGE_KEY_CMD &&
          process.platform === "darwin" &&
          (yield* isExecutable(helper).pipe(Effect.orElseSucceed(() => false)))
        )
          env.SOPS_AGE_KEY_CMD = helper;
        const child = yield* ChildProcess.make(this.sops, arguments_, {
          env,
          extendEnv: true,
          // Key helpers may need the controlling terminal with piped stdio
          detached: false,
          stdin:
            input === undefined
              ? "ignore"
              : Stream.make(new TextEncoder().encode(input)),
          stdout: "pipe",
          // SOPS diagnostics can contain malformed decrypted values
          stderr: "ignore",
        }).pipe(
          Effect.catchDefect(() => Effect.fail(new Error("sops command failed"))),
        );
        const result = yield* Effect.all(
          { code: exitCode(child), chunks: Stream.runCollect(child.stdout) },
          { concurrency: "unbounded" },
        );
        if (result.code !== 0)
          return yield* Effect.fail(new Error("sops command failed"));
        return yield* Effect.try({
          try: () =>
            new TextDecoder("utf-8", { fatal: true, ignoreBOM: true }).decode(
              Buffer.concat(result.chunks),
            ),
          catch: () => new Error("sops command failed"),
        });
      }),
    ).pipe(Effect.mapError(() => new Error("sops command failed")));
  }
}

function defaultRepository() {
  return Effect.gen(function* () {
    const cwd = process.cwd();
    const candidates = [cwd, dirname(process.execPath), import.meta.dir];
    const missingOnError = Effect.orElseSucceed(() => false);
    for (const directory of candidates.values().flatMap(walkUp)) {
      if (!(yield* isRegular(join(directory, vaultRelativePath)).pipe(missingOnError)))
        continue;
      if (yield* isRegular(join(directory, sopsConfigFilename)).pipe(missingOnError))
        return directory;
    }
    return cwd;
  });
}
