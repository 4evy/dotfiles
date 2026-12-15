import type { Bindings, Pointer } from "./bindings.ts";
import type { Values } from "./values.ts";

const fileUrlIsDirectory = 0;
const readStreamToEnd = 0n;
const propertyListImmutable = 0n;

export function propertyListReader(
  { cf }: Bindings,
  { own, requireType, types }: Values,
) {
  return function readPropertyList(path: string, source: string): Pointer {
    const bytes = Buffer.from(path);
    const url = own(
      cf.CFURLCreateFromFileSystemRepresentation(
        null,
        bytes,
        BigInt(bytes.length),
        fileUrlIsDirectory,
      ),
      `${source} file URL`,
    );
    const stream = own(
      cf.CFReadStreamCreateWithFile(null, url),
      `${source} read stream`,
    );
    if (!cf.CFReadStreamOpen(stream))
      throw new Error(`Cannot open ${source} preferences`);
    try {
      const error = new BigUint64Array(1);
      const root = cf.CFPropertyListCreateWithStream(
        null,
        stream,
        readStreamToEnd,
        propertyListImmutable,
        null,
        error,
      );
      const errorReference = error[0] as bigint;
      if (errorReference !== 0n) own(errorReference, "CFError");
      if (root === null) {
        const code =
          errorReference === 0n ? "unknown" : cf.CFErrorGetCode(errorReference);
        throw new Error(`Cannot decode ${source} preferences (CF error ${code})`);
      }
      own(root, `${source} preferences`);
      return requireType(root, types.dictionary, `${source} preferences`);
    } finally {
      cf.CFReadStreamClose(stream);
    }
  };
}
