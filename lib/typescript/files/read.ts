import { Effect, FileSystem, Schema } from "effect";

export function readJsonFile<S extends Schema.Constraint>(path: string, schema: S) {
  return Effect.gen(function* () {
    const fs = yield* FileSystem.FileSystem;
    const text = yield* fs.readFileString(path);
    return yield* Schema.decodeUnknownEffect(Schema.fromJsonString(schema))(text).pipe(
      Effect.mapError(
        (cause) => new Error(`Invalid JSON in ${path}: ${cause}`, { cause }),
      ),
    );
  });
}
