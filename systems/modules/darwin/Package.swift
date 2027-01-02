// swift-tools-version: 6.4
import PackageDescription

let argumentParser = Target.Dependency.product(
  name: "ArgumentParser", package: "swift-argument-parser")
let jsonPath = Target.Dependency.product(name: "JSONPath", package: "swift-jsonpath")

let package = Package(
  name: "DotfilesDarwin",
  platforms: [.macOS(.v15)],
  products: [
    .executable(name: "arctis-volume-keys", targets: ["Arctis"]),
    .executable(name: "dotfiles-keyboard", targets: ["Keyboard"]),
    .executable(name: "dotfiles-logitech", targets: ["Logitech"]),
    .executable(name: "dotfiles-notifications", targets: ["Notifications"]),
    .executable(name: "dotfiles-permissions", targets: ["Permissions"]),
    .executable(name: "dotfiles-tcc-worker", targets: ["TCCWorker"]),
  ],
  dependencies: [
    .package(url: "https://github.com/apple/swift-algorithms.git", from: "1.2.1"),
    .package(url: "https://github.com/apple/swift-argument-parser.git", from: "1.8.2"),
    .package(url: "https://github.com/apple/swift-collections.git", from: "1.7.8"),
    .package(url: "https://github.com/apple/swift-system", from: "1.9.1"),
    .package(url: "https://github.com/dduan/TOMLDecoder.git", .upToNextMinor(from: "0.4.5")),
    .package(url: "https://github.com/mackoj/swift-jsonpath.git", from: "1.2.1"),
    .package(url: "https://github.com/sbooth/CAAudioHardware.git", .upToNextMinor(from: "0.9.1")),
    .package(
      url: "https://github.com/stephencelis/SQLite.swift.git", from: "0.18.0",
      traits: ["SQLiteSwiftCSQLite"]
    ),
    .package(url: "https://github.com/swiftlang/swift-subprocess.git", from: "1.0.3"),
    .package(url: "https://github.com/thaw-app/AXSwift6.git", .upToNextMinor(from: "0.5.3")),
  ],
  targets: [
    .target(name: "HID"),
    .target(name: "SessionTap"),
    .executableTarget(
      name: "Arctis",
      dependencies: ["HID", .product(name: "CAAudioHardware", package: "CAAudioHardware")]
    ),
    .executableTarget(
      name: "Keyboard",
      dependencies: ["SessionTap", .product(name: "AXSwift6", package: "AXSwift6")]
    ),
    .executableTarget(name: "Logitech", dependencies: [argumentParser, "HID"]),
    .target(name: "NotificationProtocol"),
    .target(name: "PrivateFiles"),
    .target(name: "TCCProtocol"),
    .executableTarget(
      name: "Notifications",
      dependencies: [argumentParser, "NotificationProtocol"]
    ),
    .executableTarget(
      name: "Permissions",
      dependencies: [
        argumentParser, jsonPath, "NotificationProtocol", "PrivateFiles", "TCCProtocol",
        .product(name: "Algorithms", package: "swift-algorithms"),
        .product(name: "OrderedCollections", package: "swift-collections"),
        .product(name: "SQLite", package: "SQLite.swift"),
        .product(name: "Subprocess", package: "swift-subprocess"),
        .product(name: "SystemPackage", package: "swift-system"),
        .product(name: "TOMLDecoder", package: "TOMLDecoder"),
      ]
    ),
    .executableTarget(
      name: "TCCWorker", dependencies: [jsonPath, "PrivateFiles", "TCCProtocol"],
      swiftSettings: [
        .enableExperimentalFeature("Extern"),
        .unsafeFlags(["-Xfrontend", "-disable-objc-attr-requires-foundation-module"]),
      ],
      // Enter the sandbox before loading Foundation, even with ObjC interop
      linkerSettings: [.unsafeFlags(["-Xlinker", "-dead_strip_dylibs"])]
    ),
  ]
)
