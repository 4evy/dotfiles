import { join, resolve } from "node:path";

const root = import.meta.dir;

const result = await Bun.build({
  entrypoints: [join(root, "src/cli.ts")],
  target: "bun",
  compile: {
    outfile: resolve(root, "dist/workstation"),
    autoloadDotenv: false,
    autoloadBunfig: false,
  },
});
if (!result.success) throw new Error(result.logs.map(String).join("\n"));
