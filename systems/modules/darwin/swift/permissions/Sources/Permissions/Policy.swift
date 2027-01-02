import Darwin
import Foundation
import NotificationProtocol
import TOMLDecoder

import enum JSONPath.JSONValue

struct PermissionsError: Error, LocalizedError, CustomStringConvertible {
  let message: String

  init(_ message: String) {
    self.message = message
  }

  var description: String { message }
  var errorDescription: String? { message }
}

struct PermissionsPolicy: Decodable {
  struct Services: Decodable {
    let system: [String: [String]]
    let systemExecutables: [String: [String]]
    let user: [String: [String]]
    let applicationTargets: [String: [String: [String]]]
  }

  struct AuthorizationOverride: Decodable {
    let value: Int
    let version: Int
  }

  struct Authorization: Decodable {
    let value: Int
    let reason: Int
    let version: Int
    let flags: Int
    let serviceOverrides: [String: AuthorizationOverride]
  }

  struct Homebrew: Decodable {
    let executable: String
    let brewfiles: [String]
    let appDirectory: String
  }

  struct Applications: Decodable {
    let homebrew: Homebrew
    let bundles: [String]
    let targets: [String]
  }

  struct Farstep: Decodable {
    let packages: [String]
    let launchAgents: [String]
    let app: String
    let sky: String
    let receipt: String
  }

  struct ScreenCapturePolicy: Decodable {
    let reminderKey: String?
  }

  struct ReplayKit: Decodable {
    let domain: String
    let suppressUntil: String
  }

  struct Sky: Decodable {
    let resources: [String]
    let apps: [String]
  }

  struct Databases: Decodable {
    let system: String
    let user: String
    let suffix: String
  }

  struct Notifications: Decodable {
    let majorVersion: Int
    let suite: String
    let container: String
    let service: String
    let processName: String
    let agent: String
    let backups: String
    let grants: [String: NotificationGrant]
  }

  let services: Services
  let authorization: Authorization
  let applications: Applications
  let fullDiskAccessExecutables: [String]
  let farstep: Farstep
  let screenCapture: [String: ScreenCapturePolicy]
  let replayKit: ReplayKit
  let sky: Sky
  let databases: Databases
  let backups: String
  let notifications: Notifications
}

let executableDirectory = (Bundle.main.executableURL ?? URL(filePath: CommandLine.arguments[0]))
  .resolvingSymlinksInPath().deletingLastPathComponent()

func defaultRepoDirectory() -> String {
  if let envRepo = ProcessInfo.processInfo.environment["DOTFILES_REPO"], !envRepo.isEmpty {
    return envRepo
  }
  let packaged = executableDirectory.appending(path: "../share/dotfiles").standardizedFileURL
  if FileManager.default.fileExists(atPath: packaged.path) { return packaged.path }
  // SwiftPM's build directory layout depends on the selected build system
  return URL(filePath: #filePath).deletingLastPathComponent()
    .appending(path: "../../../../../../..").standardizedFileURL.path
}

func loadPolicy() throws -> PermissionsPolicy {
  let file: URL
  if let path = ProcessInfo.processInfo.environment["DOTFILES_POLICY"], !path.isEmpty {
    file = URL(filePath: path)
  } else {
    file = URL(filePath: defaultRepoDirectory()).appending(path: "data/macos/permissions.toml")
  }
  do {
    return try TOMLDecoder().decode(PermissionsPolicy.self, from: Data(contentsOf: file))
  } catch {
    throw PermissionsError("\(file.path): \(error)")
  }
}

func realPath(_ path: String) throws -> String {
  guard let resolved = realpath(path, nil) else {
    throw PermissionsError(
      "Could not resolve real path for \(path): \(String(cString: strerror(errno)))"
    )
  }
  defer { free(resolved) }
  return String(cString: resolved)
}

func jsonString(_ value: String) -> String {
  JSONValue.string(value).jsonString
}

func isoBackupTimestamp() -> String {
  Date().ISO8601Format(.init(includingFractionalSeconds: true))
    .replacingOccurrences(of: ":", with: "-")
}

func writeStderr(_ message: String) {
  FileHandle.standardError.write(Data((message + "\n").utf8))
}

func writeStdout(_ message: String) {
  print(message)
}
