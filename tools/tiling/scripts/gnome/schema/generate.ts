import { fileURLToPath } from "node:url";
import bindings from "@dotfiles/tiling/bindings" with { type: "json" };
import metadata from "@dotfiles/tiling/gnome/metadata" with { type: "json" };
import { LAYOUT_PRESET_NAMES } from "@dotfiles/tiling/shared";
import * as BunFileSystem from "@effect/platform-bun/BunFileSystem";
import * as BunRuntime from "@effect/platform-bun/BunRuntime";
import { object } from "@optique/core/constructs";
import { runParser } from "@optique/core/facade";
import { withDefault } from "@optique/core/modifiers";
import { flag } from "@optique/core/primitives";
import * as Effect from "effect/Effect";
import * as FileSystem from "effect/FileSystem";
import * as Schema from "effect/Schema";
import presets from "../../../presets.json" with { type: "json" };

const text = Schema.String.check(Schema.isMinLength(1));
const nonnegative = Schema.Number.check(
  Schema.isInt(),
  Schema.isGreaterThanOrEqualTo(0),
);
const positive = Schema.Number.check(Schema.isInt(), Schema.isGreaterThan(0));
const anchor = Schema.Literals(["start", "center", "end"]);
const anchors = Schema.Tuple([anchor, anchor]);
const singleCell = [1, 1] as const;
const grid = Schema.Struct({
  kind: Schema.Literal("grid"),
  anchor: anchors,
  grid: Schema.Tuple([positive, positive]),
  cell: Schema.Tuple([nonnegative, nonnegative]),
  span: Schema.optionalKey(Schema.Tuple([positive, positive])),
}).check(
  Schema.makeFilter(
    ({ grid: [columns, rows], cell: [column, row], span: [w, h] = singleCell }) =>
      column + w <= columns && row + h <= rows,
    { expected: "a span within the layout grid" },
  ),
);
const geometry = Schema.Record(
  text,
  Schema.Union([
    Schema.Struct({ kind: Schema.Literal("center"), anchor: anchors }),
    Schema.Struct({
      kind: Schema.Literal("inset"),
      anchor: anchors,
      basisPoints: nonnegative.check(Schema.isLessThan(5000)),
    }),
    grid,
  ]),
);

const descriptions = {
  kde: Schema.Struct({ title: text, accelerator: text }),
  gnome: Schema.Struct({ summary: text, accelerator: text }),
};
const binding = Schema.Union([
  Schema.Struct({
    ...descriptions,
    action: Schema.Literal("cycle"),
    presets: Schema.NonEmptyArray(Schema.Literals(LAYOUT_PRESET_NAMES)),
  }),
  Schema.Struct({
    ...descriptions,
    action: Schema.Literal("maximize"),
    presets: Schema.Tuple([]),
  }),
]);
const policy = Schema.Struct({
  "move-up": binding,
  "move-left": binding,
  "move-down": binding,
  "move-right": binding,
  "move-max-almost": binding,
  "move-max": binding,
});

const options = runParser(
  object({ check: withDefault(flag("--check"), false) }),
  "generate-tiling-schema",
  Bun.argv.slice(2),
  {
    help: { option: { names: ["-h", "--help"] }, onShow: process.exit },
    onError: process.exit,
  },
);

const program = Effect.gen(function* () {
  yield* Schema.decodeUnknownEffect(geometry, { onExcessProperty: "error" })(presets);
  const validated = yield* Schema.decodeUnknownEffect(policy, {
    onExcessProperty: "error",
  })(bindings);
  const { "settings-schema": schemaId } = yield* Schema.decodeUnknownEffect(
    Schema.Struct({ "settings-schema": text }),
  )(metadata);
  // KDE validates the same policy without importing platform code at runtime
  if (options.check) return;

  const xml = renderSchema(schemaId, validated);
  const fs = yield* FileSystem.FileSystem;
  const schemas = fileURLToPath(
    new URL("../../../dist/gnome/schemas/", import.meta.url),
  );
  yield* fs.makeDirectory(schemas, { recursive: true });
  yield* fs.writeFileString(`${schemas}${schemaId}.gschema.xml`, xml);
});

BunRuntime.runMain(program.pipe(Effect.provide(BunFileSystem.layer)));

function renderSchema(schemaId: string, bindings: typeof policy.Type): string {
  const schemaPath = `/${schemaId.replaceAll(".", "/")}/`;
  const keys = Object.entries(bindings).map(([name, { gnome }]) => {
    const accelerator = gnome.accelerator
      .replaceAll("\\", "\\\\")
      .replaceAll("'", "\\'");
    return `    <key name="${Bun.escapeHTML(name)}" type="as">
      <default>${Bun.escapeHTML(`['${accelerator}']`)}</default>
      <summary>${Bun.escapeHTML(gnome.summary)}</summary>
    </key>`;
  });
  return `<?xml version="1.0" encoding="UTF-8"?>
<schemalist>
  <schema id="${Bun.escapeHTML(schemaId)}" path="${Bun.escapeHTML(schemaPath)}">
${keys.join("\n")}
  </schema>
</schemalist>
`;
}
