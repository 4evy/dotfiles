import * as Schema from "effect/Schema";
import presets from "../../presets.json" with { type: "json" };

const nonnegative = Schema.Int.check(Schema.isGreaterThanOrEqualTo(0));
const positive = Schema.Int.check(Schema.isGreaterThan(0));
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
export const geometry = Schema.Record(
  Schema.NonEmptyString,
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
  kde: Schema.Struct({
    title: Schema.NonEmptyString,
    accelerator: Schema.NonEmptyString,
  }),
  gnome: Schema.Struct({
    summary: Schema.NonEmptyString,
    accelerator: Schema.NonEmptyString,
  }),
};
const preset = Schema.Literals(Object.keys(presets) as (keyof typeof presets)[]);
const binding = Schema.Union([
  Schema.Struct({
    ...descriptions,
    action: Schema.Literal("cycle"),
    presets: Schema.NonEmptyArray(preset),
  }),
  Schema.Struct({
    ...descriptions,
    action: Schema.Literal("maximize"),
    presets: Schema.Tuple([]),
  }),
]);
export const policy = Schema.Struct({
  "move-up": binding,
  "move-left": binding,
  "move-down": binding,
  "move-right": binding,
  "move-max-almost": binding,
  "move-max": binding,
});
