// swift-tools-version: 6.4
import PackageDescription

let package = Package(
  name: "ArctisVolumeKeys",
  platforms: [.macOS(.v15)],
  products: [.executable(name: "arctis-volume-keys", targets: ["Arctis"])],
  dependencies: [
    .package(path: "../hid"),
    .package(url: "https://github.com/sbooth/CAAudioHardware.git", .upToNextMinor(from: "0.9.1")),
  ],
  targets: [
    .executableTarget(
      name: "Arctis",
      dependencies: [
        .product(name: "CAAudioHardware", package: "CAAudioHardware"),
        .product(name: "HID", package: "hid"),
      ]
    ),
  ]
)
