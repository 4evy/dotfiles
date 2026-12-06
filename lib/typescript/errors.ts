import { Data } from "effect";

export class UsageError extends Data.TaggedError("UsageError")<
  ErrorOptions & { message: string }
> {
  constructor(message: string, options?: ErrorOptions) {
    super({ message, ...options });
  }
}
