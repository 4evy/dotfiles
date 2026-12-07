#!/usr/bin/env bun
import { DiagnosticFilter, proxyLspServer } from "@dotfiles/runtime/lsp";
import { Effect, runMain } from "@dotfiles/runtime/runtime";

// Imported Justfiles produce unreliable diagnostics in just-lsp
const diagnostics = new DiagnosticFilter(() => Effect.succeed(true), true);
runMain(
  Effect.gen(function* () {
    process.exitCode = yield* proxyLspServer(
      ["just-lsp"],
      diagnostics.observe,
      diagnostics.filter,
    );
  }),
);
