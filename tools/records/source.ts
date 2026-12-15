import { homedir } from "node:os";
import { dirname, isAbsolute, join, relative, resolve } from "node:path";
import { output, run } from "@dotfiles/core/commands";
import { Effect, Exit, FileSystem } from "effect";
import { split } from "shellwords-ts";
import * as schema from "valibot";
import { walkUp } from "walk-up-path";
import {
  isDirectory,
  isRegular,
  isWithin,
  marshalJSON,
  parseJSON,
  pathExists,
  pathInfo,
  privateDirectoryMode,
  privateExecutableMode,
  privateFileMode,
  RecordValidationError,
  readUTF8,
  removeEmptyDirectory,
  replaceTextFile,
  validate,
  validateDirectoryChain,
  validatePathOverlaps,
  writePrivate,
} from "./files.ts";
import {
  indexName,
  layoutVersion,
  type RecordItem,
  type RecordRef,
  recordCount,
  records,
  type Vault,
  validRelativePath,
} from "./vault.ts";
import {
  directoryEmpty,
  existingWorkspace,
  packWorkspace,
  readWorkspace,
  validateEditTarget,
  writeWorkspace,
} from "./workspace.ts";

type SourceFile = {
  path: string;
  entry: Pick<RecordItem, "body">;
  mode: number;
  current: RecordRef;
};
const editorOptions = {
  stdin: "inherit",
  outputMode: "inherit",
  stderr: "inherit",
} as const;
const layoutPaddedColumns = 4;
const layoutColumnGap = 2;

export function check(v: Vault, source = "") {
  return Effect.gen(function* () {
    const value =
      source === ""
        ? yield* v.decryptCollections()
        : yield* readWorkspace(yield* existingWorkspace(v, source));
    if (source === "" && (yield* pathExists(v.marker)))
      yield* checkMaterialized(v, value);
    yield* v.stdout(`validated ${recordCount(value)} records\n`);
  });
}

function delimitedBlock(begin: string, end: string) {
  const pattern = new RegExp(`^${begin}\\n.*?^${end}\\n?`, "ms");
  const remove = (content: string) => content.replace(pattern, "");
  return {
    remove,
    replace: (content: string, entries: string[]) =>
      [remove(content).trimEnd(), begin, ...entries, end].filter(Boolean).join("\n"),
  };
}
const localExcludeBlock = delimitedBlock(
  "# BEGIN dotfiles encrypted records",
  "# END dotfiles encrypted records",
);
const searchIgnoreBlock = delimitedBlock(
  "# BEGIN dotfiles decrypted records",
  "# END dotfiles decrypted records",
);

function sourcePathFor(v: Vault, target: string): string {
  if (!validRelativePath(target))
    throw new RecordValidationError("record target must be a safe relative path");
  return join(v.source, target);
}

function variantSourcePath(
  v: Vault,
  current: RecordRef,
  target: string,
  variant: number,
): string {
  return join(
    v.source,
    ".variants",
    current.collection,
    indexName(current.index),
    indexName(variant),
    target,
  );
}

function* recordSourceFiles(v: Vault, current: RecordRef): Generator<SourceFile> {
  const { record } = current;
  const mode = record.executable ? privateExecutableMode : privateFileMode;
  for (const target of record.paths)
    yield { path: sourcePathFor(v, target), entry: record, mode, current };
  for (const [index, entry] of (record.variants ?? []).entries())
    for (const target of record.paths)
      yield {
        path: variantSourcePath(v, current, target, index),
        entry,
        mode,
        current,
      };
}

function sourceFiles(v: Vault, value: Record<string, RecordItem[]>): SourceFile[] {
  const seen = new Set<string>();
  const result: SourceFile[] = [];
  for (const source of records(value).flatMap((record) =>
    recordSourceFiles(v, record),
  )) {
    const { path, current } = source;
    if (seen.has(path))
      throw new RecordValidationError(
        `${current.collection} record ${indexName(current.index)} has a duplicate source path`,
      );
    if (path === v.marker || path === v.searchIgnore)
      throw new RecordValidationError(
        "plaintext records must not overlap records metadata",
      );
    seen.add(path);
    result.push(source);
  }
  validatePathOverlaps(
    v.source,
    seen,
    "plaintext record destinations must not overlap",
  );
  return result;
}

function validateSourceParents(path: string) {
  return validateDirectoryChain(
    dirname(path),
    "plaintext record directories must not contain symlinks or non-directories",
  );
}

export function unpackSource(v: Vault) {
  return Effect.gen(function* () {
    const fs = yield* FileSystem.FileSystem;
    const value = yield* v.decryptCollections();
    const sources = yield* validate(() => sourceFiles(v, value));
    const conflicts: string[] = [];
    for (const source of sources) {
      yield* validateSourceParents(source.path);
      const info = yield* pathInfo(source.path);
      if (!info) continue;
      if (info.type === "File" && (yield* matchesSource(source))) continue;
      conflicts.push(relative(v.repository, source.path));
    }
    if (conflicts.length)
      return yield* Effect.fail(
        new Error(
          `refusing to overwrite changed plaintext records: ${conflicts.join(", ")}`,
        ),
      );
    yield* validateSourceParents(v.marker);
    if ((yield* pathExists(v.marker)) && !(yield* isRegular(v.marker)))
      return yield* Effect.fail(
        new Error(`records marker must be a regular file: ${v.marker}`),
      );
    // Resolve every conflict and calculate all metadata before changing Git excludes
    const overlay = yield* planSearchIgnore(v, sources);
    const paths = localExcludePaths(v, sources);
    const exclude = yield* planLocalExcludes(v, paths);
    yield* replaceTextFile(exclude.path, exclude.body, exclude.mode);
    yield* verifyGitExcludes(v, paths);
    const created: string[] = [];
    yield* Effect.gen(function* () {
      for (const source of sources) {
        if (!(yield* pathExists(source.path))) {
          yield* fs.makeDirectory(dirname(source.path), {
            recursive: true,
            mode: privateDirectoryMode,
          });
          yield* Effect.uninterruptible(
            Effect.gen(function* () {
              yield* writePrivate(source.path, source.entry.body);
              created.push(source.path);
            }),
          );
        }
        yield* fs.chmod(source.path, source.mode);
      }
      yield* replaceTextFile(v.searchIgnore, overlay.body, overlay.mode);
      yield* fs.chmod(v.searchIgnore, privateFileMode);
      yield* writeMarker(v);
    }).pipe(
      Effect.onError(() =>
        Effect.gen(function* () {
          for (const path of created.reverse())
            if (yield* isRegular(path)) yield* fs.remove(path);
        }).pipe(Effect.orDie),
      ),
    );
    yield* v.stdout(`unpacked ${sources.length} plaintext files into ${v.source}\n`);
  });
}

export function packSource(v: Vault) {
  return Effect.gen(function* () {
    const fs = yield* FileSystem.FileSystem;
    yield* requireUnpackedMarker(v);
    const current = yield* v.decryptCollections();
    const sources = yield* validate(() => sourceFiles(v, current));
    yield* validateSearchIgnore(v, sources);
    const edits = yield* sourceEdits(v, sources);
    if (edits.size) {
      for (const [entry, body] of edits) entry.body = body;
      yield* v.packCollections(current);
    } else yield* v.stdout("records unchanged\n");
    for (const source of sources) {
      if (!(yield* matchesSource(source)))
        yield* replaceTextFile(source.path, source.entry.body, source.mode);
      yield* fs.chmod(source.path, source.mode);
    }
    yield* concealSourceFiles(v, sources);
  });
}

export function layout(v: Vault) {
  return Effect.gen(function* () {
    const value = yield* v.decryptCollections();
    const output = yield* validate(() => {
      const rows: string[][] = [];
      for (const current of records(value)) appendRecordLayoutRows(v, current, rows);
      const widths = Array.from({ length: layoutPaddedColumns }, (_, column) =>
        rows.reduce((width, row) => Math.max(width, row[column]?.length ?? 0), 0),
      );
      const pad = (cell: string, column: number) => {
        const width = widths[column];
        return width === undefined ? cell : cell.padEnd(width + layoutColumnGap);
      };
      return rows
        .values()
        .map((row) => `${row.values().map(pad).join("")}\n`)
        .join("");
    });
    yield* v.stdout(output);
  });
}

function appendRecordLayoutRows(v: Vault, current: RecordRef, rows: string[][]) {
  const item = current.record;
  const flags =
    [
      item.private && "private",
      item.executable && "executable",
      item.render && "render",
    ]
      .filter(Boolean)
      .join(",") || "-";
  for (const target of item.paths)
    rows.push([
      `${current.collection}/${indexName(current.index)}`,
      item.systems.join(",") || "all",
      flags,
      target,
      relative(v.repository, sourcePathFor(v, target)),
    ]);
  for (const [index, variant] of (item.variants ?? []).entries())
    for (const target of item.paths)
      rows.push([
        `${current.collection}/${indexName(current.index)}.${indexName(index)}`,
        variant.system,
        `variant${variant.hostname ? ",host-specific" : ""}`,
        target,
        relative(v.repository, variantSourcePath(v, current, target, index)),
      ]);
}

export function editSource(v: Vault, target = "") {
  return Effect.gen(function* () {
    yield* unpackSource(v);
    const editor = yield* editorCommand;
    const value = target ? yield* v.decryptCollections() : undefined;
    const home = process.env.HOME || homedir();
    const path = value
      ? yield* validate(() => resolveEditorTarget(v, target, value, home))
      : v.source;
    yield* run([...editor, path], editorOptions);
    yield* packSource(v);
  });
}

export function editWorkspace(v: Vault, collection = "", index = "") {
  return Effect.gen(function* () {
    yield* validate(() => validateEditTarget(collection, index));
    const fs = yield* FileSystem.FileSystem;
    const edit = Effect.fn(function* (root: string) {
      yield* fs.chmod(root, privateDirectoryMode);
      yield* writeWorkspace(root, yield* v.decryptCollections());
      const target = join(root, collection, index ? indexName(Number(index)) : "");
      if (!(yield* isDirectory(target)))
        return yield* Effect.fail(new Error("record does not exist"));
      const editor = yield* editorCommand;
      yield* v.stdout(`editing protected workspace ${root}\n`);
      yield* run([...editor, target], editorOptions);
      yield* packWorkspace(v, root);
    });
    yield* Effect.acquireUseRelease(
      fs.makeTempDirectory({ prefix: "dotfiles-records-" }),
      edit,
      (root, exit) =>
        (Exit.isSuccess(exit)
          ? fs.remove(root, { recursive: true })
          : v.stderr(`records: protected workspace retained at ${root}\n`)
        ).pipe(Effect.orDie),
    );
  });
}

const editorCommand = validate(() => {
  const words = split(process.env.VISUAL ?? process.env.EDITOR ?? "");
  if (!words.length)
    throw new RecordValidationError("VISUAL or EDITOR must name an editor");
  return words;
});

const matchesSource = Effect.fn(function* ({ path, entry }: SourceFile) {
  const fs = yield* FileSystem.FileSystem;
  return Buffer.from(entry.body).equals(yield* fs.readFile(path));
});

// Each base or variant owns all its copies. Only edits that agree can be merged
const sourceEdits = Effect.fn(function* (v: Vault, sources: SourceFile[]) {
  const edits = new Map<SourceFile["entry"], string>();
  for (const { path, entry, current } of sources) {
    yield* validateSourceParents(path);
    const label = relative(v.repository, path);
    const body = yield* readUTF8(
      path,
      `plaintext record ${label}`,
      `missing plaintext record: ${label}`,
    );
    if (body === entry.body) continue;
    if (edits.getOrInsert(entry, body) !== body)
      return yield* Effect.fail(
        new RecordValidationError(
          `plaintext copies for ${current.collection} record ${indexName(current.index)} contain conflicting edits`,
        ),
      );
  }
  return edits;
});

function checkMaterialized(v: Vault, value: Record<string, RecordItem[]>) {
  return Effect.gen(function* () {
    yield* requireUnpackedMarker(v);
    const sources = yield* validate(() => sourceFiles(v, value));
    const paths = localExcludePaths(v, sources);
    yield* validateLocalExcludes(v, paths);
    yield* validateSearchIgnore(v, sources);
    if ((yield* sourceEdits(v, sources)).size)
      return yield* Effect.fail(
        new Error(
          "plaintext records differ from the encrypted vault, run `just records pack`",
        ),
      );
  });
}

function concealSourceFiles(v: Vault, sources: SourceFile[]) {
  return Effect.gen(function* () {
    const fs = yield* FileSystem.FileSystem;
    for (const source of sources) {
      yield* validateSourceParents(source.path);
      if (!(yield* isRegular(source.path)) || !(yield* matchesSource(source)))
        return yield* Effect.fail(
          new Error(
            `refusing to remove unverified plaintext record: ${relative(v.repository, source.path)}`,
          ),
        );
    }
    yield* validateSearchIgnore(v, sources);
    yield* requireUnpackedMarker(v);
    yield* clearSearchIgnore(v);
    const removable = sources.map((source) => source.path);
    removable.push(v.marker);
    for (const path of removable) yield* fs.remove(path);
    yield* pruneSourceDirectories(v, removable);
    const exclude = yield* localExcludePath(v);
    if (yield* isRegular(exclude)) {
      const [content, mode] = yield* readOptionalTextFile(exclude);
      const retained = localExcludeBlock.remove(content).trimEnd();
      yield* replaceTextFile(exclude, retained ? `${retained}\n` : "", mode);
    }
    yield* v.stdout(
      `concealed ${sources.length} plaintext files in the encrypted vault\n`,
    );
  });
}

function pruneSourceDirectories(v: Vault, paths: string[]) {
  return Effect.gen(function* () {
    for (const directory of new Set(paths.values().map(dirname))) {
      for (const current of walkUp(directory)) {
        if (current === v.source || !isWithin(v.source, current)) break;
        if (!(yield* isDirectory(current)) || !(yield* directoryEmpty(current))) break;
        yield* removeEmptyDirectory(current);
      }
    }
  });
}

function runGit(v: Vault, ...args: string[]) {
  return output(["git", "-C", v.repository, ...args], { stdin: "ignore" }).pipe(
    Effect.mapError((cause) => new Error(`git command failed: ${cause.message}`)),
  );
}

function localExcludePath(v: Vault) {
  return runGit(v, "rev-parse", "--git-path", "info/exclude").pipe(
    Effect.map((path) => resolve(v.repository, path.trim())),
  );
}

function localExcludePaths(v: Vault, sources: SourceFile[]): string[] {
  const paths = sources.map(({ path }) => relative(v.repository, path));
  paths.push(relative(v.repository, v.searchIgnore), relative(v.repository, v.marker));
  return paths;
}

function localExcludeEntries(paths: string[]): string[] {
  return paths.map((path) => `/${path}`).sort();
}

function verifyGitExcludes(v: Vault, paths: string[]) {
  return Effect.forEach(
    paths,
    (path) => runGit(v, "check-ignore", "--quiet", "--no-index", "--", path),
    { discard: true },
  );
}

function planLocalExcludes(v: Vault, paths: string[]) {
  return Effect.gen(function* () {
    const path = yield* localExcludePath(v);
    if (!(yield* isDirectory(dirname(path))))
      return yield* Effect.fail(
        new Error(`git exclude directory does not exist: ${dirname(path)}`),
      );
    const [content, mode] = yield* readOptionalTextFile(path);
    return {
      path,
      body: localExcludeBlock.replace(content, localExcludeEntries(paths)),
      mode,
    };
  });
}

function validateLocalExcludes(v: Vault, paths: string[]) {
  return Effect.gen(function* () {
    const fs = yield* FileSystem.FileSystem;
    const exclude = yield* localExcludePath(v);
    if (!(yield* isRegular(exclude)))
      return yield* Effect.fail(
        new Error("missing local Git exclude file, run `just records unpack`"),
      );
    const content = yield* fs.readFileString(exclude);
    if (content !== localExcludeBlock.replace(content, localExcludeEntries(paths)))
      return yield* Effect.fail(
        new Error("local Git exclude block is stale, run `just records unpack`"),
      );
    yield* verifyGitExcludes(v, paths).pipe(
      Effect.mapError(
        () =>
          new Error(
            "plaintext records are not excluded from Git, run `just records unpack`",
          ),
      ),
    );
  });
}

function searchIgnoreContent(v: Vault, current: string, sources: SourceFile[]): string {
  const entries = sources
    .map(
      (source) =>
        `!/${relative(v.repository, source.path).replace(/[\\*?[\]]/g, "\\$&")}`,
    )
    .sort();
  return `${searchIgnoreBlock.replace(current, entries)}\n`;
}

function planSearchIgnore(v: Vault, sources: SourceFile[]) {
  return Effect.gen(function* () {
    const label = relative(v.repository, v.searchIgnore);
    const tracked = yield* run(
      ["git", "-C", v.repository, "ls-files", "--error-unmatch", "--", label],
      {
        check: false,
        stdin: "ignore",
        outputMode: "discard",
        stderr: "ignore",
      },
    );
    if (tracked.code === 0)
      return yield* Effect.fail(
        new Error(`refusing to modify tracked ripgrep ignore file: ${label}`),
      );
    yield* validateSourceParents(v.searchIgnore);
    if ((yield* pathExists(v.searchIgnore)) && !(yield* isRegular(v.searchIgnore)))
      return yield* Effect.fail(
        new Error(`ripgrep ignore overlay must be a regular file: ${label}`),
      );
    const [content, mode] = yield* readOptionalTextFile(v.searchIgnore);
    return { body: searchIgnoreContent(v, content, sources), mode };
  });
}

function validateSearchIgnore(v: Vault, sources: SourceFile[]) {
  return Effect.gen(function* () {
    const fs = yield* FileSystem.FileSystem;
    if (!(yield* isRegular(v.searchIgnore)))
      return yield* Effect.fail(new Error("missing local ripgrep ignore overlay"));
    const content = yield* fs.readFileString(v.searchIgnore);
    if (content !== searchIgnoreContent(v, content, sources))
      return yield* Effect.fail(
        new Error("local ripgrep ignore overlay is stale, run `just records unpack`"),
      );
  });
}

function clearSearchIgnore(v: Vault) {
  return Effect.gen(function* () {
    const fs = yield* FileSystem.FileSystem;
    if (!(yield* isRegular(v.searchIgnore))) return;
    const [content, mode] = yield* readOptionalTextFile(v.searchIgnore);
    const retained = searchIgnoreBlock.remove(content).trimEnd();
    if (!retained) yield* fs.remove(v.searchIgnore);
    else yield* replaceTextFile(v.searchIgnore, `${retained}\n`, mode);
  });
}

function writeMarker(v: Vault) {
  return Effect.gen(function* () {
    const fs = yield* FileSystem.FileSystem;
    const content = `${marshalJSON({ version: layoutVersion })}\n`;
    if (!(yield* pathExists(v.marker))) return yield* writePrivate(v.marker, content);
    if (!(yield* isRegular(v.marker)))
      return yield* Effect.fail(
        new Error(`records marker must be a regular file: ${v.marker}`),
      );
    yield* replaceTextFile(v.marker, content, privateFileMode);
    yield* fs.chmod(v.marker, privateFileMode);
  });
}

const markerSchema = schema.strictObject({ version: schema.literal(layoutVersion) });

function requireUnpackedMarker(v: Vault) {
  return Effect.gen(function* () {
    if (!(yield* isRegular(v.marker)))
      return yield* Effect.fail(
        new Error("records are not unpacked, run `just records unpack` first"),
      );
    const content = yield* readUTF8(v.marker, "records marker");
    const marker = yield* validate(() => parseJSON(content, "records marker"));
    if (!schema.is(markerSchema, marker))
      return yield* Effect.fail(new Error("unsupported records marker"));
  });
}

function resolveEditorTarget(
  v: Vault,
  target: string,
  value: Record<string, RecordItem[]>,
  home: string,
): string {
  const candidate = resolve(target);
  if (
    isWithin(v.repository, candidate) &&
    sourceFiles(v, value).some((source) => candidate === source.path)
  )
    return candidate;
  const normalized = target.startsWith("~/")
    ? target.slice(2)
    : isAbsolute(target) && isWithin(home, target)
      ? relative(home, target)
      : target;
  for (const current of records(value))
    if (current.record.paths.includes(normalized)) return sourcePathFor(v, normalized);
  throw new RecordValidationError(`unknown record path: ${target}`);
}

function readOptionalTextFile(path: string) {
  return Effect.gen(function* () {
    const fs = yield* FileSystem.FileSystem;
    if (!(yield* isRegular(path))) return ["", privateFileMode] as const;
    return [yield* fs.readFileString(path), (yield* fs.stat(path)).mode] as const;
  });
}
