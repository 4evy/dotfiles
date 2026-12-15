import { join } from "node:path";
import { output, run } from "@dotfiles/core/commands";
import { writeIfChanged, writeJson } from "@dotfiles/core/files";
import { download } from "@dotfiles/core/http";
import { Effect, FileSystem, Schema, Struct } from "effect";
import { root } from "./paths.ts";
import { browserPin, misePins } from "./pins.ts";

const twpExtensionId = "bolggfoncklhniejomgplkjcllmnonbh";
const twpRepository = "FilipePS/Traduzir-paginas-web";

function parseChecksums(content: string): Map<string, string> {
  const checksums = new Map<string, string>();
  for (const line of content.split(/\r?\n/)) {
    const match = line.match(/^[ \t]*([a-f\d]{64})[ \t]+\*?(?:\.\/)?(.+?)\s*$/i);
    if (!match?.[1] || !match[2]) continue;
    const hash = match[1].toLowerCase();
    if (checksums.getOrInsert(match[2], hash) !== hash)
      throw new Error(`Conflicting checksums for ${match[2]}`);
  }
  return checksums;
}

const transform = <A>(f: () => A) =>
  Effect.try({ try: f, catch: (cause) => new Error(String(cause)) });
const githubEnvironment =
  !process.env.GH_TOKEN && process.env.RENOVATE_TOKEN
    ? { GH_TOKEN: process.env.RENOVATE_TOKEN }
    : {};

const releaseAsset = Effect.fn(function* (
  repository: string,
  tag: string,
  name: string,
) {
  const fs = yield* FileSystem.FileSystem;
  const directory = yield* fs.makeTempDirectoryScoped({ prefix: "release-asset-" });
  const path = join(directory, name);
  // Use the release API, not GitHub's unreliable browser download route
  yield* run(
    [
      "gh",
      "release",
      "download",
      tag,
      "--repo",
      repository,
      "--pattern",
      name,
      "--output",
      path,
    ],
    { cwd: root, capture: true, env: githubEnvironment },
  );
  return yield* fs.readFile(path);
}, Effect.scoped);

const checksumsAt = Effect.fn(function* (repository: string, tag: string) {
  const bytes = yield* releaseAsset(repository, tag, "SHASUMS256.txt");
  return yield* transform(() => parseChecksums(new TextDecoder().decode(bytes)));
});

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

const releaseAssets = Schema.Struct({
  assets: Schema.Array(
    Schema.Struct({
      name: Schema.String,
      browser_download_url: Schema.String,
    }),
  ),
});

const decodeRelease = Schema.decodeEffect(Schema.fromJsonString(releaseAssets));
const findAsset = Effect.fn(function* (repository: string, tag: string, name: string) {
  const json = yield* output(
    ["gh", "api", `repos/${repository}/releases/tags/${encodeURIComponent(tag)}`],
    { cwd: root, env: githubEnvironment },
  );
  const { assets } = yield* decodeRelease(json);
  const [asset, duplicate] = assets.values().filter((asset) => asset.name === name);
  return duplicate ? undefined : asset;
});

const releasePins = {
  rustdesk: {
    path: "systems/spectrum/recipes/spectrum/modules/software.yml",
    repository: "rustdesk/rustdesk",
    pattern:
      /https:\/\/github\.com\/rustdesk\/rustdesk\/releases\/download\/([^/\s"]+)\/rustdesk-[^/\s"]+\.rpm/g,
    assetName: (tag: string) => `rustdesk-${tag}-0.x86_64.rpm`,
    sourceUrl: (tag: string, name: string) =>
      `https://github.com/rustdesk/rustdesk/releases/download/${tag}/${name}`,
  },
  karabiner: {
    path: "flake.nix",
    repository: "pqrs-org/Karabiner-DriverKit-VirtualHIDDevice",
    pattern:
      /file\+https:\/\/raw\.githubusercontent\.com\/pqrs-org\/Karabiner-DriverKit-VirtualHIDDevice\/([^/\s"]+)\/dist\/Karabiner-DriverKit-VirtualHIDDevice-[^/\s"]+\.pkg/g,
    assetName: (tag: string) =>
      `Karabiner-DriverKit-VirtualHIDDevice-${tag.replace(/^v/, "")}.pkg`,
    sourceUrl: (tag: string, name: string) =>
      `file+https://raw.githubusercontent.com/pqrs-org/Karabiner-DriverKit-VirtualHIDDevice/${tag}/dist/${name}`,
  },
} as const;

export const updateReleaseAssets = Effect.fn(function* (
  options: Record<keyof typeof releasePins, boolean>,
) {
  const fs = yield* FileSystem.FileSystem;
  for (const key of Struct.keys(releasePins)) {
    if (!options[key]) continue;
    const pin = releasePins[key];
    const path = join(root, pin.path);
    const content = yield* fs.readFileString(path);
    const [match, duplicate] = content.matchAll(pin.pattern);
    if (!match?.[1] || duplicate)
      return yield* Effect.fail(
        new Error(`Expected one ${pin.repository} release URL`),
      );
    const tag = match[1];
    const name = pin.assetName(tag);
    const asset = yield* findAsset(pin.repository, tag, name);
    const url = yield* transform(() => {
      if (!asset) throw new Error(`Expected one ${name} release asset`);
      const url = new URL(asset.browser_download_url);
      if (
        url.origin !== "https://github.com" ||
        url.pathname !== `/${pin.repository}/releases/download/${tag}/${name}`
      )
        throw new Error(`Unexpected release download URL for ${name}`);
      return pin.sourceUrl(tag, name);
    });
    yield* writeIfChanged(
      path,
      content.replace(match[0], () => url),
    );
  }
});

export const updateMise = Effect.fn(function* () {
  const fs = yield* FileSystem.FileSystem;
  const path = join(root, ".github/actions/setup/check/tools/action.yaml");
  const content = yield* fs.readFileString(path);
  const pins = yield* transform(() => misePins(content));
  const checksums = yield* checksumsAt("jdx/mise", pins.version);
  yield* writeIfChanged(path, yield* transform(() => pins.update(checksums)));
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
  const tag = `v${version}`;
  const asset = yield* findAsset(twpRepository, tag, `TWP_${version}_${variant}.crx`);
  if (!asset)
    return yield* Effect.fail(
      new Error(`Expected one ${variant} CRX asset for TWP ${version}`),
    );
  const url = asset.browser_download_url;
  const bytes = yield* releaseAsset(twpRepository, tag, asset.name);
  const hash = `sha256-${Bun.CryptoHasher.hash("sha256", bytes, "base64")}`;
  yield* writeIfChanged(path, yield* transform(() => pin.update(url, hash)));
});
