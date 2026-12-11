import { runParser } from "@optique/core/facade";
import { formatMessage, type Message } from "@optique/core/message";
import type { InferValue, Parser } from "@optique/core/parser";
import { Effect } from "effect";

// Help completes without running the command, while parse errors reach its handler
export function parseDarwinOptions<P extends Parser<"sync", unknown, unknown>>(
  parser: P,
  programName: string,
  args: readonly string[],
  brief: Message,
  description?: Message,
): InferValue<P> | undefined {
  return runParser(parser, programName, args, {
    brief,
    ...(description === undefined ? {} : { description }),
    help: {
      option: { names: ["-h", "--help"] },
      onShow: () => undefined,
    },
    stderr: () => {},
    onError: (_code, error) => {
      throw new Error(formatMessage(error));
    },
  });
}

export function parseDarwinOptionsEffect<P extends Parser<"sync", unknown, unknown>>(
  parser: P,
  programName: string,
  args: readonly string[],
  brief: Message,
  description?: Message,
) {
  return Effect.try({
    try: () => parseDarwinOptions(parser, programName, args, brief, description),
    catch: (cause) => new Error(String(cause)),
  });
}
