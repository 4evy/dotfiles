#!/usr/bin/env bun

import { homedir } from "node:os";
import { basename, dirname, join } from "node:path";
import {
  ChildProcess,
  ChildProcessSpawner,
  Config,
  Console,
  Effect,
  FileSystem,
  HttpClient,
  runMain,
  Schedule,
  Schema,
  Stream,
} from "@dotfiles/runtime/runtime";
import { object } from "@optique/core/constructs";
import { runParser } from "@optique/core/facade";
import { withDefault } from "@optique/core/modifiers";
import { flag } from "@optique/core/primitives";
import { HttpClientResponse } from "effect/http";

const START_TIMEOUT_MS = 15_000;
const POLL_INTERVAL_MS = 25;
const FORCE_KILL_AFTER_MS = 3000;
const PRIVATE_FILE_MODE = 0o600;
const MAX_TCP_PORT = 65_535;
const MS_PER_SECOND = 1000;
const DEVTOOLS_PORT_FILE = "DevToolsActivePort";
const CACHE_FILE_NAME = "helium-user-agent.json";
const LAUNCHER_SUFFIX = ".tweezle-launcher.json";
const LauncherConfig = Schema.fromJsonString(
  Schema.Struct({
    command: Schema.Array(Schema.String),
    flags_file: Schema.optionalKey(Schema.String),
    chromium_profile: Schema.optionalKey(Schema.String),
  }),
);
const CacheEntry = Schema.fromJsonString(
  Schema.Struct({
    browserVersion: Schema.String,
    userAgent: Schema.String,
  }),
);
const decodeCacheEntry = Schema.decodeUnknownOption(CacheEntry);
const BrowserMetadata = Schema.Struct({ "User-Agent": Schema.String });
const decodeBrowserMetadata = HttpClientResponse.schemaBodyJson(BrowserMetadata);

const readBrowserVersion = Effect.fn(function* (launcher: string) {
  const spawner = yield* ChildProcessSpawner.ChildProcessSpawner;
  return yield* Effect.scoped(
    Effect.gen(function* () {
      const child = yield* spawner.spawn(
        ChildProcess.make(launcher, ["--version"], {
          stdin: "ignore",
          stderr: "pipe",
          stdout: "pipe",
          forceKillAfter: FORCE_KILL_AFTER_MS,
        }),
      );
      const [code, stderr, stdout] = yield* Effect.all(
        [
          child.exitCode,
          Stream.mkString(Stream.decodeText(child.stderr)),
          Stream.mkString(Stream.decodeText(child.stdout)),
        ],
        { concurrency: "unbounded" },
      );
      if (code !== 0)
        return yield* Effect.fail(
          new Error(
            `Helium version check failed${stderr.trim() ? `: ${stderr.trim()}` : ""}`,
          ),
        );
      const version = stdout.trim();
      if (!version)
        return yield* Effect.fail(new Error("Helium version check returned no output"));
      return version;
    }),
  );
});

const readCachedUserAgent = Effect.fn(function* (path: string, browserVersion: string) {
  const fs = yield* FileSystem.FileSystem;
  const text = yield* fs
    .readFileString(path)
    .pipe(
      Effect.catchReason("PlatformError", "NotFound", () => Effect.succeed(undefined)),
    );
  if (text === undefined) return undefined;
  const entry = decodeCacheEntry(text);
  return entry._tag === "Some" && entry.value.browserVersion === browserVersion
    ? entry.value.userAgent
    : undefined;
});

const writeCachedUserAgent = Effect.fn(function* (
  path: string,
  browserVersion: string,
  userAgent: string,
) {
  const fs = yield* FileSystem.FileSystem;
  const directory = dirname(path);
  yield* fs.makeDirectory(directory, { recursive: true });
  yield* Effect.scoped(
    Effect.gen(function* () {
      const temporary = yield* fs.makeTempDirectoryScoped({
        directory,
        prefix: ".helium-user-agent-",
      });
      const temporaryPath = join(temporary, CACHE_FILE_NAME);
      yield* fs.writeFileString(
        temporaryPath,
        `${JSON.stringify({ browserVersion, userAgent })}\n`,
        { mode: PRIVATE_FILE_MODE },
      );
      yield* fs.rename(temporaryPath, path);
    }),
  );
});

// Tweezle binds its launcher to one profile and rejects conflicting arguments
const probeLauncher = Effect.fn(function* (launcher: string, profile: string) {
  const fs = yield* FileSystem.FileSystem;
  const path = launcher + LAUNCHER_SUFFIX;
  if (!(yield* fs.exists(path))) return launcher;
  const config = yield* Schema.decodeEffect(LauncherConfig)(
    yield* fs.readFileString(path),
  );
  if (!config.chromium_profile) return launcher;

  const temporary = join(profile, basename(launcher));
  yield* fs.writeFileString(
    temporary + LAUNCHER_SUFFIX,
    JSON.stringify({
      ...config,
      command: config.command.filter((arg) => !arg.startsWith("--user-data-dir=")),
      chromium_profile: join(profile, basename(config.chromium_profile)),
    }),
  );
  yield* fs.symlink(launcher, temporary);
  return temporary;
});

const probeUserAgent = Effect.fn(function* (launcher: string) {
  const fs = yield* FileSystem.FileSystem;
  const spawner = yield* ChildProcessSpawner.ChildProcessSpawner;
  return yield* Effect.scoped(
    Effect.gen(function* () {
      const client = HttpClient.withScope(yield* HttpClient.HttpClient);
      const profile = yield* fs.makeTempDirectoryScoped({
        prefix: "helium-user-agent-",
      });
      const browser = yield* spawner.spawn(
        ChildProcess.make(
          yield* probeLauncher(launcher, profile),
          [
            `--user-data-dir=${profile}`,
            "--remote-debugging-port=0",
            "--no-first-run",
            "--no-startup-window",
          ],
          {
            stdin: "ignore",
            stderr: "ignore",
            stdout: "ignore",
            forceKillAfter: FORCE_KILL_AFTER_MS,
          },
        ),
      );
      const port = yield* fs.readFileString(join(profile, DEVTOOLS_PORT_FILE)).pipe(
        Effect.catchReason("PlatformError", "NotFound", () => Effect.succeed("")),
        Effect.map((text) => Number(text.split("\n", 1)[0])),
        Effect.repeat({
          schedule: Schedule.spaced(POLL_INTERVAL_MS),
          until: (port) => Number.isInteger(port) && port > 0 && port <= MAX_TCP_PORT,
        }),
        Effect.raceFirst(
          Effect.flatMap(browser.exitCode, (code) =>
            Effect.fail(new Error(`Helium exited with status ${code}`)),
          ),
        ),
        Effect.timeoutOrElse({
          duration: START_TIMEOUT_MS,
          orElse: () =>
            Effect.fail(
              new Error(
                `Helium did not expose a DevTools port within ${START_TIMEOUT_MS / MS_PER_SECOND} seconds`,
              ),
            ),
        }),
      );
      return yield* Effect.gen(function* () {
        const response = yield* client.get(`http://127.0.0.1:${port}/json/version`);
        yield* HttpClientResponse.filterStatusOk(response).pipe(
          Effect.mapError(
            () => new Error(`Helium DevTools returned HTTP ${response.status}`),
          ),
        );
        const metadata = yield* decodeBrowserMetadata(response).pipe(
          Effect.mapError(
            () => new Error("Helium DevTools did not return a user agent"),
          ),
        );
        return metadata["User-Agent"];
      }).pipe(Effect.timeout(START_TIMEOUT_MS));
    }),
  );
});

runMain(
  Effect.gen(function* () {
    const options = runParser(
      object({ refresh: withDefault(flag("--refresh"), false) }),
      "helium-user-agent",
      Bun.argv.slice(2),
      {
        help: { option: { names: ["-h", "--help"] }, onShow: process.exit },
        stdout: console.error,
        onError: process.exit,
      },
    );
    const launcher = Bun.which("helium-browser");
    if (!launcher)
      return yield* Effect.fail(
        new Error("helium-browser is not installed or is missing from PATH"),
      );
    const browserVersion = yield* readBrowserVersion(launcher);
    const cacheHome = yield* Config.String("XDG_CACHE_HOME").pipe(
      Config.withDefault(join(homedir(), ".cache")),
    );
    const cachePath = join(cacheHome || join(homedir(), ".cache"), CACHE_FILE_NAME);
    const cached = options.refresh
      ? undefined
      : yield* readCachedUserAgent(cachePath, browserVersion);
    if (cached) return yield* Console.log(cached);
    const userAgent = yield* probeUserAgent(launcher);
    yield* writeCachedUserAgent(cachePath, browserVersion, userAgent);
    yield* Console.log(userAgent);
  }).pipe(
    Effect.catch((error) =>
      Effect.gen(function* () {
        yield* Console.error(
          `helium-user-agent: ${error instanceof Error ? error.message : String(error)}`,
        );
        process.exitCode = 1;
      }),
    ),
  ),
);
