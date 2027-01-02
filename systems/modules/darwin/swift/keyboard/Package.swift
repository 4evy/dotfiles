// swift-tools-version: 6.4
import PackageDescription

let package = Package(
  name: "DotfilesKeyboard",
  platforms: [.macOS(.v15)],
  products: [.executable(name: "dotfiles-keyboard", targets: ["Keyboard"])],
  dependencies: [
    .package(url: "https://github.com/thaw-app/AXSwift6.git", .upToNextMinor(from: "0.5.3")),
  ],
  targets: [
    .target(name: "SessionTap"),
    .executableTarget(
      name: "Keyboard",
      dependencies: ["SessionTap", .product(name: "AXSwift6", package: "AXSwift6")]
    ),
  ]
)
