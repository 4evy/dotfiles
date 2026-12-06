import { resolve } from "node:path";
import { DotfilesError } from "@dotfiles/core/errors";
import manifest from "../../../../package.json" with { type: "json" };

const root = resolve(import.meta.dir, "../../../..");
const outdir = resolve(Bun.argv[2] ?? "dist");
for (const [name, source] of Object.entries(manifest.bin)) {
  const result = await Bun.build({
    entrypoints: [resolve(root, source)],
    target: "bun",
    format: "esm",
    minify: true,
    outdir,
    naming: `${name}.js`,
  });
  if (!result.success) throw new DotfilesError(result.logs.map(String).join("\n"));
}
