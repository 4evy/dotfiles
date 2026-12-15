#!/usr/bin/env bun
import { userInfo } from "node:os";
import { delimiter, dirname, join, resolve } from "node:path";
import { run } from "@dotfiles/core/commands";
import { runMain } from "@dotfiles/core/runtime";
import installer from "@dotfiles/repo/data/homebrew/installer";
import tools from "@dotfiles/repo/data/homebrew/tools";
import { object, or, seq } from "@optique/core/constructs";
import { runParser } from "@optique/core/facade";
import { map, multiple, withDefault } from "@optique/core/modifiers";
import { argument, command, flag, option } from "@optique/core/primitives";
import { choice } from "@optique/core/valueparser";
import { Effect } from "effect";
import { bootcFarstepProfile } from "./farstep.ts";
import { darwinBundleCommand } from "./homebrew.ts";

const root = resolve(import.meta.dir, "../..");
const macOS = process.platform === "darwin";
const bootstrap = macOS ? ["homebrew", "uv"] : ["homebrew"];
const setup = [
  "homebrew",
  "nix",
  ...(macOS ? ["host", "userland"] : ["userland", "host"]),
  "dotfiles",
];

function stepOptions(all: string[]) {
  const step = choice(all);
  return object({
    plan: withDefault(flag("--plan"), false),
    steps: withDefault(
      or(
        map(option("--from", step), (from) => all.slice(all.indexOf(from))),
        map(
          multiple(
            seq(multiple(option("--only", step), { min: 1 }), multiple(argument(step))),
            { min: 1 },
          ),
          (groups) => {
            // Preserve setup order even when --only lists steps in a different order
            const only = groups.flatMap(([first, rest]) => [...first, ...rest]);
            return all.filter((name) => only.includes(name));
          },
        ),
      ),
      all,
    ),
  });
}

const selected = runParser(
  or(
    command("bootstrap", stepOptions(bootstrap)),
    command("setup", stepOptions(setup)),
  ),
  "setup.sh",
  Bun.argv.slice(2),
  {
    help: { option: { names: ["-h", "--help"] }, onShow: process.exit },
    onError: process.exit,
  },
);

function bundleCommand() {
  const bundle = [process.execPath, join(root, "tools/setup/homebrew.ts"), "bundle"];
  if (process.env.DOTFILES_HOMEBREW_UPGRADE === "1") bundle.push("--upgrade");
  if (!macOS) return bundle;
  const { uid, username } = userInfo();
  return [
    "sudo",
    "--preserve-env=DOTFILES_SUDO_PASSWORD,SUDO_ASKPASS",
    ...darwinBundleCommand(String(uid), username, bundle),
  ];
}

const prefix = macOS ? "/opt/homebrew" : "/home/linuxbrew/.linuxbrew";
runMain(
  run(
    [
      "bash",
      "tools/setup/workstation.sh",
      selected.plan ? "plan" : "run",
      selected.steps.join(" "),
      ...bundleCommand(),
    ],
    {
      cwd: root,
      check: false,
      env: {
        DOTFILES_BUN_DIR: dirname(process.execPath),
        DOTFILES_BREW_PREFIX: prefix,
        DOTFILES_BREW_TOOLS: macOS
          ? tools
              .filter((tool) => tool.bootstrap)
              .map((tool) => join(prefix, "opt", tool.formula, tool.path))
              .join(delimiter)
          : "",
        DOTFILES_FARSTEP_PROFILE: bootcFarstepProfile,
        HOMEBREW_INSTALLER_URL:
          process.env.HOMEBREW_INSTALLER_URL ??
          `https://raw.githubusercontent.com/Homebrew/install/${installer.revision}/install.sh`,
        HOMEBREW_INSTALLER_CHECKSUM:
          process.env.HOMEBREW_INSTALLER_CHECKSUM ?? installer.sha256,
      },
    },
  ).pipe(
    Effect.tap(({ code }) =>
      Effect.sync(() => {
        process.exitCode = code;
      }),
    ),
  ),
);
