// TCC's on-disk identity encoding and sentinel for unscoped grants
enum TCCClientTypes {
  static let bundleIdentifier = 0
  static let absolutePath = 1
}

enum TCCIndirectObjectTypes {
  static let dataContainerOwnerIdentifier = 0
}

let tccNoTargetType = 0
let tccNoTarget = "UNUSED"
let tccAnyTarget = "any"
let tccServicePrefix = "kTCCService"
