import { resolve } from "node:path";
import {
  type CatppuccinColors,
  type CatppuccinFlavor,
  type CatppuccinFlavors,
  flavors,
  version,
} from "@catppuccin/palette";
import { writeJson } from "@dotfiles/core/files";
import { runMain } from "@dotfiles/runtime/runtime";
import {
  clampChroma,
  converter,
  formatHex,
  type Lrgb,
  type Oklch,
  wcagContrast,
} from "culori";
import { Effect, Record as EffectRecord, Schema, Struct } from "effect";
import parameters from "./parameters.json";
import roles from "./roles.json";

// Run with: bun home/theme/palette/generate.ts
// Official palette data and types come from the version locked in bun.lock
// Nix resolves native tokens through catppuccin/nix in default.nix
// Keep both upstream versions aligned when regenerating this runtime snapshot
// Hue describes identity; Catppuccin supplies lightness, chroma, and neutrals
// This is a design rule, not a claim of a uniquely correct aesthetic solution

export interface PaletteUpstream {
  flavors: CatppuccinFlavors;
  version: string;
}

const identifierSchema = Schema.String.check(
  Schema.isPattern(/^[A-Za-z][A-Za-z0-9]*$/),
);
const flavorSchema = Schema.Literals(["latte", "frappe", "macchiato", "mocha"]);
const roleReferencesSchema = Schema.Record(
  identifierSchema,
  Schema.TemplateLiteralParser([
    Schema.Literals(["token", "derived"]),
    ":",
    identifierSchema,
  ]),
);
const modeSchema = Schema.Struct({
  flavor: flavorSchema,
  roles: roleReferencesSchema,
});
const rolesSchema = Schema.Struct({
  common: roleReferencesSchema.check(Schema.isMinProperties(1)),
  modes: Schema.Struct({ light: modeSchema, dark: modeSchema }),
});
// WCAG contrast spans identical colors through black against white
const MIN_WCAG_CONTRAST = 1;
const MAX_WCAG_CONTRAST = 21;
const parametersSchema = Schema.Struct({
  hueConcentration: Schema.Finite.check(Schema.isGreaterThan(0)),
  minimumTextContrast: Schema.Finite.check(
    Schema.isBetween({ minimum: MIN_WCAG_CONTRAST, maximum: MAX_WCAG_CONTRAST }),
  ),
  contrastSurfaces: Schema.NonEmptyArray(identifierSchema),
  fillFlavor: flavorSchema,
  fillForeground: identifierSchema,
  reference: Schema.Struct({
    url: Schema.String.check(
      Schema.makeFilter((value) => URL.canParse(value), { expected: "a URL" }),
    ),
    pink: Schema.String,
    blue: Schema.String,
    white: Schema.String,
  }),
});
const parseRoles = Schema.decodeUnknownSync(rolesSchema, {
  onExcessProperty: "error",
});
const parseParameters = Schema.decodeUnknownSync(parametersSchema, {
  onExcessProperty: "error",
});

export type PaletteParameters = typeof parametersSchema.Type;
type RoleDefinitions = typeof rolesSchema.Type;
type RoleReferences = typeof roleReferencesSchema.Type;
const MODES = Struct.keys(rolesSchema.fields.modes.fields);

export interface PaletteDocument {
  catppuccin_custom: Record<(typeof MODES)[number] | "_source", Record<string, string>>;
}

const DEGREES_TO_RADIANS = Math.PI / 180;
const LIGHTNESS_RESOLUTION = 10_000;
const toOklch = converter("oklch");

function roleDefinitions(value: unknown): RoleDefinitions {
  const parsed = parseRoles(value);
  const { common, modes } = parsed;
  const lightRoles = Object.keys(modes.light.roles);
  const darkRoles = Object.keys(modes.dark.roles);
  for (const role of Iterator.concat(lightRoles, darkRoles))
    if (Object.hasOwn(common, role))
      throw new Error(`Role ${role} must be common or mode-specific, not both`);
  if (
    lightRoles.length !== darkRoles.length ||
    !lightRoles.every((role) => Object.hasOwn(modes.dark.roles, role))
  )
    throw new Error("Light and dark modes must define the same public roles");
  return parsed;
}

function flavor(
  upstream: PaletteUpstream,
  name: typeof flavorSchema.Type,
): CatppuccinFlavor {
  if (!Object.hasOwn(upstream.flavors, name))
    throw new Error(`Unresolved upstream flavor: ${name}`);
  return upstream.flavors[name];
}

function token(
  colors: Readonly<Record<string, { hex: string }>>,
  name: string,
): string {
  const color = Object.hasOwn(colors, name) ? colors[name] : undefined;
  if (!color) throw new Error(`Unresolved upstream token: ${name}`);
  return color.hex;
}

function referenceHue(value: string): number {
  const hue = toOklch(value)?.h;
  if (hue === undefined) throw new Error(`Expected a chromatic color: ${value}`);
  return hue;
}

function hex(color: Oklch): string {
  // Culori owns conversion, hue-preserving gamut mapping, and byte rounding
  return formatHex(clampChroma(color, "oklch", "rgb"));
}

function derive(
  colors: CatppuccinColors,
  reference: string,
  concentration: number,
): Oklch {
  const hue = referenceHue(reference);
  let total = 0;
  let lightness = 0;
  let chroma = 0;
  // Circular kernel regression uses every accent without a 0/360-degree seam
  // Half weight occurs at acos(1 - ln(2) / concentration), about 34 degrees at 4
  for (const color of Object.values(colors)) {
    if (!color.accent) continue;
    const { l, c, h } = color.oklch;
    const angle = (hue - h) * DEGREES_TO_RADIANS;
    const weight = Math.exp(concentration * (Math.cos(angle) - 1));
    total += weight;
    lightness += weight * l;
    chroma += weight * c;
  }
  if (total === 0) throw new Error("Upstream palette has no accents");
  return { mode: "oklch", l: lightness / total, c: chroma / total, h: hue };
}

const toLinearRgb = converter("lrgb");

function foreground(
  color: Oklch,
  backgrounds: (Lrgb | string)[],
  dark: boolean,
  minimumContrast: number,
): string {
  // Find the smallest lightness change on a 0.0001 grid that passes after
  // gamut mapping and 8-bit rounding; keep hue and requested chroma fixed
  // WCAG: https://www.w3.org/WAI/WCAG22/Understanding/contrast-minimum.html
  for (let step = 0; step <= LIGHTNESS_RESOLUTION; step++) {
    const lightness = color.l + ((dark ? 1 : -1) * step) / LIGHTNESS_RESOLUTION;
    if (lightness < 0 || lightness > 1) break;
    const result = hex({ ...color, l: lightness });
    // Keep contrast on the same rounded color we return
    const candidate = toLinearRgb(result) ?? result;
    if (backgrounds.every((bg) => wcagContrast(candidate, bg) >= minimumContrast))
      return result;
  }
  throw new Error("No readable foreground at this hue");
}

function resolveRoles(
  references: RoleReferences,
  colors: CatppuccinColors,
  derived: Record<string, string>,
): Record<string, string> {
  return EffectRecord.map(references, ([kind, , name]) => {
    if (kind === "token") return token(colors, name);
    const value = Object.hasOwn(derived, name) ? derived[name] : undefined;
    if (value === undefined) throw new Error(`Unresolved derived color: ${name}`);
    return value;
  });
}

// No previous output, filesystem state, or mutation of the supplied inputs
export function buildPalette(
  upstream: PaletteUpstream,
  roleInput: unknown,
  parameterInput: unknown,
): PaletteDocument {
  const definitions = roleDefinitions(roleInput);
  const parameters = parseParameters(parameterInput);
  const fillFlavor = flavor(upstream, parameters.fillFlavor);
  const fillForeground = token(fillFlavor.colors, parameters.fillForeground);
  const { reference, hueConcentration, minimumTextContrast } = parameters;
  const fill = (color: string) => {
    const result = hex(derive(fillFlavor.colors, color, hueConcentration));
    if (wcagContrast(result, fillForeground) < minimumTextContrast)
      throw new Error("Unreadable fill");
    return result;
  };
  const pinkFill = fill(reference.pink);
  const blueFill = fill(reference.blue);
  const modes = EffectRecord.map(definitions.modes, (definition) => {
    const { colors, dark } = flavor(upstream, definition.flavor);
    const backgrounds = parameters.contrastSurfaces.map((name) => {
      const value = token(colors, name);
      // Reuse linear RGB across the search instead of decoding every step
      return toLinearRgb(value) ?? value;
    });
    const text = (color: string) =>
      foreground(
        derive(colors, color, hueConcentration),
        backgrounds,
        dark,
        minimumTextContrast,
      );
    return resolveRoles({ ...definitions.common, ...definition.roles }, colors, {
      pinkFill,
      blueFill,
      fillForeground,
      pinkForeground: text(reference.pink),
      blueForeground: text(reference.blue),
    });
  });
  return {
    catppuccin_custom: {
      _source: {
        name: "Catppuccin Custom",
        repository: "https://github.com/catppuccin/palette",
        version: upstream.version,
        light: flavor(upstream, definitions.modes.light.flavor).name,
        dark: flavor(upstream, definitions.modes.dark.flavor).name,
        customization: `Hue-guided OKLCH regression over all upstream accents per flavor; native Catppuccin neutrals; ${fillFlavor.name}-derived pastel fills in both modes; flavor-specific text adjusted only in lightness for contrast, with chroma reduction for sRGB gamut`,
        derivation: "home/theme/palette/generate.ts",
        roles: "home/theme/palette/roles.json",
        parameters: "home/theme/palette/parameters.json",
        pinnedUpstream: `@catppuccin/palette@${upstream.version}`,
        colorSpace: "OKLCH",
        weights: "exp(kappa * (cos(targetHue - accentHue) - 1))",
        kappa: String(parameters.hueConcentration),
        targetHueReferences: `pink ${parameters.reference.pink}; blue ${parameters.reference.blue}`,
        minimumTextContrast: String(parameters.minimumTextContrast),
        contrastSurfaces: parameters.contrastSurfaces.join(", "),
        // Unicode L2/19-080 lists pastel blue, pastel pink, and white on page 1
        // Monica Helms is a coauthor; these are de facto digital references
        // Unicode does not specify a normative flag color standard
        accentReference: parameters.reference.url,
        referenceWhite: parameters.reference.white,
        white: MODES.map((mode) => {
          const definition = definitions.modes[mode];
          return `${mode}: ${flavor(upstream, definition.flavor).name} ${(
            definition.roles.accentWhite ?? definitions.common.accentWhite
          )?.join("")}`;
        }).join("; "),
      },
      ...modes,
    },
  };
}

if (import.meta.main) {
  runMain(
    Effect.gen(function* () {
      const document = yield* Effect.try({
        try: () => buildPalette({ flavors, version }, roles, parameters),
        catch: (cause) => new Error("Could not build palette", { cause }),
      });
      yield* writeJson(resolve(import.meta.dir, "palette.json"), document);
    }),
  );
}
