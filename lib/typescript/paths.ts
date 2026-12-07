import { homedir } from "node:os";
import { join } from "node:path";
import { Config, Effect, Option } from "effect";

export function configHome() {
  return Effect.gen(function* () {
    const configured = yield* Config.option(Config.String("XDG_CONFIG_HOME"));
    return Option.getOrElse(configured, () =>
      join(
        homedir(),
        process.platform === "darwin" ? "Library/Application Support" : ".config",
      ),
    );
  });
}
