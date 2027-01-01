import { join } from "node:path";
import { writeIfChanged, writeJson } from "@dotfiles/core/files";
import { download } from "@dotfiles/core/http";
import { output } from "@dotfiles/runtime/process";
import { Effect, FileSystem, Schema } from "effect";
import { root } from "./paths.ts";
import { browserPin, misePins } from "./pins.ts";

const twpExtensionId = "bolggfoncklhniejomgplkjcllmnonbh";
const twpRepository = "FilipePS/Traduzir-paginas-web";

const transform = <A>(f: () => A) =>
  Effect.try({ try: f, catch: (cause) => new Error(String(cause)) });
const githubEnvironment =
  !process.env.GH_TOKEN && process.env.RENOVATE_TOKEN
    ? { GH_TOKEN: process.env.RENOVATE_TOKEN }
    : {};

const decodeAssets = Schema.decodeEffect(
  Schema.fromJsonString(
    Schema.Array(
      Schema.Struct({
        name: Schema.String,
        url: Schema.String,
        digest: Schema.NullOr(Schema.String),
      }),
    ),
  ),
);

const release = Effect.fn(function* (repository: string, tag: string) {
  const json = yield* output(
    [
      "gh",
      "release",
      "view",
      "-R",
      repository,
      "--json",
      "assets",
      "-q",
      ".assets",
      "--",
      tag,
    ],
    { cwd: root, env: githubEnvironment },
  );
  const assets = yield* decodeAssets(json);
  return (name: string) => {
    const [asset, duplicate] = assets.values().filter((asset) => asset.name === name);
    if (!asset || duplicate)
      throw new Error(`Expected one ${name} in ${repository} ${tag}`);
    return asset;
  };
});

function sha256(asset: { name: string; digest: string | null }) {
  const hash = asset.digest?.match(/^sha256:([a-f\d]{64})$/)?.[1];
  if (!hash) throw new Error(`Missing SHA-256 digest for ${asset.name}`);
  return hash;
}

export const updateHomebrewBootstrap = Effect.fn(function* () {
  const fs = yield* FileSystem.FileSystem;
  const path = join(root, "data/homebrew/installer.json");
  const { revision } = yield* Schema.decodeEffect(
    Schema.fromJsonString(
      Schema.Struct({
        revision: Schema.String.check(Schema.isPattern(/^[a-f\d]{40}$/)),
      }),
    ),
  )(yield* fs.readFileString(path));
  const bytes = yield* download(
    `https://raw.githubusercontent.com/Homebrew/install/${revision}/install.sh`,
    (response) => response.arrayBuffer,
  );
  yield* writeJson(path, {
    revision,
    sha256: Bun.CryptoHasher.hash("sha256", bytes, "hex"),
  });
});

export const updateRustDesk = Effect.fn(function* (recipe: string) {
  const fs = yield* FileSystem.FileSystem;
  const path = join(root, recipe);
  const content = yield* fs.readFileString(path);
  const [match, duplicate] = content.matchAll(
    /https:\/\/github\.com\/rustdesk\/rustdesk\/releases\/download\/([^/\s"]+)\/rustdesk-[^/\s"]+\.rpm/g,
  );
  if (!match?.[1] || duplicate)
    return yield* Effect.fail(new Error("Expected one RustDesk release URL"));

  const tag = match[1];
  const name = `rustdesk-${tag}-0.x86_64.rpm`;
  const asset = yield* release("rustdesk/rustdesk", tag);
  const url = `https://github.com/rustdesk/rustdesk/releases/download/${tag}/${name}`;
  if ((yield* transform(() => asset(name))).url !== url)
    return yield* Effect.fail(new Error(`Expected release asset ${url}`));
  yield* writeIfChanged(
    path,
    content.replace(match[0], () => url),
  );
});

export const updateMise = Effect.fn(function* () {
  const fs = yield* FileSystem.FileSystem;
  const path = join(root, ".github/actions/setup/check/tools/action.yaml");
  const content = yield* fs.readFileString(path);
  const pins = yield* transform(() => misePins(content));
  const asset = yield* release("jdx/mise", pins.version);
  yield* writeIfChanged(
    path,
    yield* transform(() => pins.update((name) => sha256(asset(name)))),
  );
});

export const updateBrowser = Effect.fn(function* () {
  const fs = yield* FileSystem.FileSystem;
  const path = join(root, "home/applications/helium/config.toml");
  const content = yield* fs.readFileString(path);
  const pin = yield* transform(() => browserPin(content, twpExtensionId));
  const { version } = pin;
  // Retain the pinned Chromium variant rather than switching MV2/MV3 assets
  const variant = pin.url.pathname.match(/\/TWP_[^/]+?_(Chromium[^/]*)\.crx$/)?.[1];
  if (!variant)
    return yield* Effect.fail(new Error("Unsupported browser TWP CRX asset name"));
  const asset = yield* release(twpRepository, `v${version}`);
  const updated = yield* transform(() => {
    const crx = asset(`TWP_${version}_${variant}.crx`);
    const hash = Buffer.from(sha256(crx), "hex").toString("base64");
    return pin.update(crx.url, `sha256-${hash}`);
  });
  yield* writeIfChanged(path, updated);
});
