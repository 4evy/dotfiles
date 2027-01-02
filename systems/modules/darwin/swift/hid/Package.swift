// swift-tools-version: 6.4
import PackageDescription

let package = Package(
  name: "HID",
  platforms: [.macOS(.v15)],
  products: [.library(name: "HID", targets: ["HID"])],
  targets: [.target(name: "HID")]
)
