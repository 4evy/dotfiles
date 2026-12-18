#!/usr/bin/env bun
import { existsSync } from "node:fs";
import { userInfo } from "node:os";
import { delimiter, dirname, join, resolve } from "node:path";
import { run } from "@dotfiles/core/commands";
import { runMain } from "@dotfiles/core/runtime";
import installer from "@dotfiles/repo/data/homebrew/installer";
import tools from "@dotfiles/repo/data/homebrew/tools";
import { object, or, seq } from "@optique/core/constructs";
import { runParser } from "@optique/core/facade";
import { map, multiple, withDefault } from "@optique/core/modifiers";
import { argument, flag, option } from "@optique/core/primitives";
import { choice } from "@optique/core/valueparser";
import { Effect } from "effect";
import { bootcFarstepProfile } from "./farstep.ts";
import { darwinBundleCommand } from "./homebrew.ts";

const root = resolve(import.meta.dir, "../..");
const macOS = process.platform === "darwin";
const steps = macOS
  ? ["homebrew", "uv", "nix", "host", "userland", "dotfiles"]
  : existsSync("/etc/NIXOS")
    ? ["host", "dotfiles"]
    : ["homebrew", "nix", "userland", "host", "dotfiles"];

function stepOptions(all: string[]) {
  const step = choice(all);
  return object({
    plan: withDefault(flag("--plan"), false),
    upgrade: withDefault(flag("--upgrade"), false),
    steps: withDefault(
      or(
        map(option("--from", step), (from) => all.slice(all.indexOf(from))),
        map(
          multiple(
            seq(multiple(option("--only", step), { min: 1 }), multiple(argument(step))),
            { min: 1 },
          ),
          (groups) => {
            // Preserve activation order even when --only lists steps out of order
            const only = groups.flatMap(([first, rest]) => [...first, ...rest]);
            return all.filter((name) => only.includes(name));
          },
        ),
      ),
      all,
    ),
  });
}

const selected = runParser(stepOptions(steps), "just apply", Bun.argv.slice(2), {
  help: { option: { names: ["-h", "--help"] }, onShow: process.exit },
  onError: process.exit,
});

function bundleCommand() {
  const bundle = [process.execPath, join(root, "tools/setup/homebrew.ts"), "bundle"];
  if (selected.upgrade) bundle.push("--upgrade");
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
        DOTFILES_HOMEBREW_UPGRADE: selected.upgrade ? "1" : "0",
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
