import { join } from "node:path";
import { UsageError } from "@dotfiles/core/errors";
import { writeIfChanged } from "@dotfiles/core/files";
import { configHome } from "@dotfiles/core/paths";
import { exitCode } from "@dotfiles/runtime/process";
import gtk3 from "@dotfiles/workstation/assets/gtk3" with { type: "text" };
import gtk4 from "@dotfiles/workstation/assets/gtk4" with { type: "text" };
import { desktopArguments, desktopOutput } from "@dotfiles/workstation/desktop";
import { color, palettes } from "@dotfiles/workstation/theme";
import { object } from "@optique/core/constructs";
import { formatMessage } from "@optique/core/message";
import { map, multiple } from "@optique/core/modifiers";
import { parseSync } from "@optique/core/parser";
import { flag } from "@optique/core/primitives";
import { Effect, Stream } from "effect";
import { ChildProcess } from "effect/process";

const apply = Effect.fn("gnomeAccent.apply")(function* (scheme: string) {
  const palette = scheme.includes("prefer-dark") ? palettes.dark : palettes.light;
  const render = (template: string, legacy?: string) =>
    template.replaceAll(/\$\{(\w+)\}/g, (_, role: string) =>
      role === "legacy" && legacy !== undefined ? legacy : color(palette, role),
    );
  const legacy = render(gtk3);
  const config = yield* configHome();
  yield* writeIfChanged(join(config, "gtk-3.0/catppuccin-custom-accent.css"), legacy);
  yield* writeIfChanged(
    join(config, "gtk-4.0/catppuccin-custom-accent.css"),
    render(gtk4, legacy),
  );
});

export const gnomeAccent = Effect.fn("gnomeAccent")(function* (args: string[]) {
  const parsed = parseSync(
    object({
      once: map(multiple(flag("--once")), (values) => values.length > 0),
      watch: map(multiple(flag("--watch")), (values) => values.length > 0),
    }),
    args,
  );
  if (!parsed.success)
    return yield* Effect.fail(new UsageError(formatMessage(parsed.error)));
  const values = parsed.value;
  if (values.once && values.watch)
    return yield* Effect.fail(new UsageError("Use either --once or --watch"));
  if (!(yield* Effect.sync(() => Bun.which("gjs")))) {
    yield* apply("default");
    return 0;
  }
  if (!values.watch) {
    yield* apply(yield* desktopOutput("theme"));
    return 0;
  }
  return yield* Effect.scoped(
    Effect.gen(function* () {
      const [command, ...arguments_] = desktopArguments("watch-theme");
      const child = yield* ChildProcess.make(command, arguments_, {
        stdin: "inherit",
        detached: false,
        stdout: "pipe",
        stderr: "inherit",
      });
      yield* child.stdout.pipe(
        Stream.decodeText(),
        Stream.splitLines,
        Stream.runForEach(apply),
      );
      return yield* exitCode(child);
    }),
  );
});
