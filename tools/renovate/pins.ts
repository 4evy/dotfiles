import { isDeepStrictEqual } from "node:util";
import { Schema } from "effect";
import { type ParseError, parseTree } from "jsonc-parser";
import MagicString from "magic-string";
import { getStaticTOMLValue, parseTOML } from "toml-eslint-parser";
import { isMap, isScalar, isSeq, parseDocument, Scalar, visit } from "yaml";

export function biomeSchema(content: string, version: string): string {
  const errors: ParseError[] = [];
  const root = parseTree(content, errors, { allowTrailingComma: true });
  const [binding, duplicate] =
    root?.children?.filter((property) => property.children?.[0]?.value === "$schema") ??
    [];
  const node = binding?.children?.[1];
  if (
    errors.length ||
    duplicate ||
    node?.type !== "string" ||
    !/^https:\/\/biomejs\.dev\/schemas\/[^/]+\/schema\.json$/.test(node.value)
  )
    throw new Error("Expected one Biome schema version binding");
  const url = `https://biomejs.dev/schemas/${version}/schema.json`;
  return new MagicString(content)
    .update(node.offset, node.offset + node.length, JSON.stringify(url))
    .toString();
}

function yamlDocument(content: string) {
  const document = parseDocument(content);
  if (document.errors.length) throw document.errors[0];
  return document;
}

// Edit only the scalar, preserving quotes, comments, and surrounding whitespace
function updateScalar(output: MagicString, node: unknown, value: string, key: string) {
  if (!isScalar(node) || !node.range || typeof node.value !== "string")
    throw new Error(`Expected a string for ${key}`);
  const [start, end] = node.range;
  const quoted = node.type === Scalar.QUOTE_DOUBLE || node.type === Scalar.QUOTE_SINGLE;
  const offset = quoted ? 1 : 0;
  output.update(start + offset, end - offset, value);
}

export function alignModuleVersions(content: string): string {
  const output = new MagicString(content);
  visit(yamlDocument(content), {
    Map(_, module) {
      const source = module.get("source");
      if (typeof source !== "string") return;
      const pin =
        /^ghcr\.io\/blue-build\/modules\/([a-z-]+):v(\d+)@sha256:[a-f0-9]{64}$/.exec(
          source,
        );
      const type = module.get("type", true);
      if (!pin || !isScalar(type) || typeof type.value !== "string") return;
      const [, name, major] = pin;
      const target = `${name}@v${major}`;
      if (type.value !== target && /^([a-z-]+)@v\d+$/.exec(type.value)?.[1] === name)
        updateScalar(output, type, target, "type");
    },
  });
  return output.toString();
}

export function misePins(content: string) {
  const steps = yamlDocument(content).getIn(["runs", "steps"]);
  if (!isSeq(steps)) throw new Error("Missing action steps");
  const [env, duplicate] = steps.items
    .values()
    .map((step) => isMap(step) && step.get("env"))
    .filter(isMap)
    .filter((env) => env.has("MISE_VERSION"));
  if (!env || duplicate) throw new Error("Expected one mise install step");
  const version = env.get("MISE_VERSION");
  if (typeof version !== "string" || !/^v\S+$/.test(version))
    throw new Error("Missing mise bootstrap version");
  return {
    version,
    update(checksums: ReadonlyMap<string, string>) {
      const output = new MagicString(content);
      for (const platform of ["linux-x64", "macos-arm64", "macos-x64"]) {
        const asset = `mise-${version}-${platform}`;
        const hash = checksums.get(asset);
        if (!hash) throw new Error(`Missing checksum for ${asset}`);
        const key = `${platform.toUpperCase().replace("-", "_")}_SHA256`;
        updateScalar(output, env.get(key, true), hash, key);
      }
      return output.toString();
    },
  };
}

const browserConfig = Schema.Struct({
  extensions: Schema.Struct({
    crx: Schema.Array(
      Schema.Struct({
        id: Schema.String,
        version: Schema.String,
        url: Schema.URLFromString,
        sha256: Schema.String,
      }),
    ),
  }),
});

export function browserPin(content: string, id: string) {
  const ast = parseTOML(content);
  const { extensions } = Schema.decodeUnknownSync(browserConfig)(
    getStaticTOMLValue(ast),
  );
  const [match, duplicate] = extensions.crx
    .entries()
    .filter(([, pin]) => pin.id === id);
  if (!match || duplicate) throw new Error("Expected one browser TWP CRX pin");
  const [index, pin] = match;
  const table = ast.body[0].body.find(
    (node) =>
      node.type === "TOMLTable" &&
      isDeepStrictEqual(node.resolvedKey, ["extensions", "crx", index]),
  );
  if (table?.type !== "TOMLTable") throw new Error("Missing browser TWP CRX table");
  return {
    version: pin.version,
    url: pin.url,
    update(url: string, sha256: string) {
      const output = new MagicString(content);
      for (const [key, value] of Object.entries({ url, sha256 })) {
        const field = table.body.find(({ key: name }) =>
          isDeepStrictEqual(getStaticTOMLValue(name), [key]),
        );
        if (!field) throw new Error(`Missing browser TWP ${key} binding`);
        output.update(...field.value.range, JSON.stringify(value));
      }
      return output.toString();
    },
  };
}
