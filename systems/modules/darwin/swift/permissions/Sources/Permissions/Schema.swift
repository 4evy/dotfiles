enum TCCService {
  static let keyboard = ["ListenEvent", "PostEvent", "Accessibility"]
  static let fullDiskAccess = "SystemPolicyAllFiles"
  static let screenCapture = "ScreenCapture"
}

enum TCCIndirectObjectTypes {
  static let dataContainerOwnerIdentifier = 0
}

let textIdFineGrainedSchema = 1
let accessTableName = "access"
let tccNoTargetType = 0
let tccNoTarget = "UNUSED"
let tccAnyTarget = "any"
let tccServicePrefix = "kTCCService"
