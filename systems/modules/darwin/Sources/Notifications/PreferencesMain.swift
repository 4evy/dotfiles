import ArgumentParser
import Foundation

enum NotificationAction: String, CaseIterable, ExpressibleByArgument {
  case inspect
  case synchronize
  case apply
  case verify
}

@main
struct NotificationsPreferencesMain: ParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "dotfiles-notifications",
    abstract: "Inspect or reconcile macOS notification preferences.",
    discussion: """
      Read JSON from standard input:
      {suite,container,identifiers,grants:[{requiresAuth,setFlags,clearFlags}],baseline?}
      Masks are decimal uint64 strings. verify reads physical plists and requires
      baseline. Run inspect/synchronize/apply as the target user. Stop usernoted
      and await its exit before synchronize or apply.
      """
  )

  @Argument(help: "The operation to perform.")
  var action: NotificationAction

  func run() throws {
    let data = try FileHandle.standardInput.readToEnd() ?? Data()
    let input = try NotificationInput(data: data)
    if action == .verify {
      try runVerify(input)
    } else {
      try runReconcile(action: action, input: input)
    }
  }
}
