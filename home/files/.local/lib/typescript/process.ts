import { constants } from "node:os";
import { Effect } from "effect";
import type { ChildProcessSpawner } from "effect/process";

const SIGNAL_EXIT_STATUS_BASE = 128;
const signals: Record<string, number> = constants.signals;

export function exitCode(child: ChildProcessSpawner.ChildProcessHandle) {
  return Effect.flatMap(child.exitStatus, (status) => {
    if (status._tag === "Exited") return Effect.succeed<number>(status.code);
    const number = signals[status.signal];
    // Preserve the platform error for signals unknown to this runtime
    return number === undefined
      ? child.exitCode
      : Effect.succeed(SIGNAL_EXIT_STATUS_BASE + number);
  });
}
