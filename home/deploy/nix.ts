import { output, type RunOptions } from "@dotfiles/core/commands";
import { Effect, FileSystem } from "effect";

// Evaluate the impure host inputs once, then build the resulting derivation
export const buildHomeOutput = Effect.fn("buildHomeOutput")(function* (
  name: "hjemHome" | "aiConfigs",
  inputs: Record<string, unknown>,
  options: RunOptions & { cwd: string },
  outLink?: string,
) {
  const { arch: cpu } = process;
  const arch = cpu === "arm64" ? "aarch64" : cpu === "x64" ? "x86_64" : cpu;
  const runtime = { system: `${arch}-${process.platform}`, ...inputs };
  const argument = JSON.stringify(JSON.stringify(runtime)).replaceAll("${", "\\${");
  const derivation = yield* output(
    [
      "nix",
      "eval",
      "--impure",
      "--raw",
      `${options.cwd}#lib.${name}`,
      "--apply",
      `build: (build ${argument}).drvPath`,
    ],
    options,
  );
  const link = outLink ? ["--out-link", outLink] : ["--no-link"];
  const built = yield* output(
    ["nix", "build", `${derivation.trim()}^*`, ...link, "--print-out-paths"],
    options,
  );
  return built.trim();
});

// Supply public host paths to Nix without the full process environment
export const buildHjemOutput = Effect.fn("buildHjemOutput")(function* (
  repository: string,
  environment: NodeJS.ProcessEnv,
  outLink?: string,
) {
  let platform = environment.HJEM_PLATFORM;
  if (!platform && process.platform === "linux") {
    const fs = yield* FileSystem.FileSystem;
    platform = (yield* fs.exists("/etc/NIXOS")) ? "nixos" : "linux";
  }
  const runtime = {
    environment: {
      ...Object.fromEntries(
        [
          "HOME",
          "PATH",
          "HOMEBREW_PREFIX",
          "HJEM_WORKING_TREE",
          "XDG_CONFIG_HOME",
          "XDG_DATA_HOME",
          "XDG_STATE_HOME",
          "PHOENIX_HOME",
          "LIBDISCORD_DATA_DIR",
        ].map((name) => [name, environment[name] || ""]),
      ),
      HJEM_PLATFORM: platform || "",
    },
  };
  return yield* buildHomeOutput(
    "hjemHome",
    runtime,
    {
      cwd: repository,
      env: environment,
      stdin: "inherit",
      stderr: "inherit",
    },
    outLink,
  );
});
