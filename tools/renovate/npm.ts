import { readJsonFile } from "@dotfiles/core/files/read";
import { download } from "@dotfiles/core/http";
import { Effect, Schema } from "effect";

const archiveIntegrityAlgorithm = "sha512";
const packageManifest = Schema.Record(Schema.String, Schema.Unknown);

export const readManifest = (path: string) => readJsonFile(path, packageManifest);

export const downloadArchive = Effect.fn(function* (
  dist: { readonly tarball: string; readonly integrity: string },
  name: string,
) {
  yield* Schema.decodeUnknownEffect(Schema.URLFromString)(dist.tarball);
  const archive = new Uint8Array(
    yield* download(dist.tarball, (response) => response.arrayBuffer),
  );
  const digest = Bun.CryptoHasher.hash(archiveIntegrityAlgorithm, archive, "base64");
  if (`${archiveIntegrityAlgorithm}-${digest}` !== dist.integrity)
    return yield* Effect.fail(new Error(`${name} archive integrity check failed`));
  return archive;
});
