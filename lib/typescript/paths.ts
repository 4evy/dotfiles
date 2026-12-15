import { homedir } from "node:os";
import { isAbsolute, join } from "node:path";
import { Config, Effect, Option } from "effect";

export function safeRelativePath(value: string): boolean {
  return (
    !isAbsolute(value) &&
    value.split("/").every((part) => part !== "" && part !== "." && part !== "..")
  );
}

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
