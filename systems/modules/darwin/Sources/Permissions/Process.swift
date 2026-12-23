import Foundation
import Subprocess
import System

struct CommandResult: Sendable {
  let status: TerminationStatus
  let output: Data
  let stderr: String

  var stdout: String { String(decoding: output, as: UTF8.self) }
}

@discardableResult
func runCommand(
  _ argv: [String], check: Bool = true, input: Data? = nil, timeout: Duration? = nil,
  workerDirectory: String? = nil
) async throws -> CommandResult {
  let executable = argv[0]
  @Sendable func launch() async throws -> CommandResult {
    var options = PlatformOptions()
    options.teardownSequence = [.gracefulShutDown(allowedDurationToNextStep: .seconds(1))]
    let config = Configuration(
      executable: .path(FilePath(executable)), arguments: Arguments(Array(argv.dropFirst())),
      environment: workerDirectory.map { .custom(["PATH": "/usr/bin:/bin", "HOME": $0]) }
        ?? .inherit,
      workingDirectory: workerDirectory.map { FilePath($0) }, platformOptions: options
    )
    if workerDirectory != nil {
      let result = try await Subprocess.run(
        config, input: .none, output: .discarded, error: .string(limit: .max))
      return CommandResult(
        status: result.terminationStatus, output: Data(), stderr: result.standardError)
    }
    let result =
      if let input {
        try await Subprocess.run(
          config, input: .data(input), output: .data(limit: .max), error: .string(limit: .max))
      } else {
        try await Subprocess.run(
          config, input: .currentStandardInput, output: .data(limit: .max),
          error: .string(limit: .max))
      }
    return CommandResult(
      status: result.terminationStatus, output: result.standardOutput,
      stderr: result.standardError)
  }

  let result: CommandResult
  if let timeout {
    result = try await withThrowingTaskGroup(of: CommandResult.self) { tasks in
      tasks.addTask { try await launch() }
      tasks.addTask {
        try await Task.sleep(for: timeout)
        throw PermissionsError("Command timed out after \(timeout): \(executable)")
      }
      defer { tasks.cancelAll() }
      return try await tasks.next()!
    }
  } else {
    result = try await launch()
  }
  if check && !result.status.isSuccess {
    let message = result.stderr.isEmpty ? result.stdout : result.stderr
    throw PermissionsError(
      "\(executable) failed (\(result.status)): \(message.trimmingCharacters(in: .whitespacesAndNewlines))"
    )
  }
  return result
}
