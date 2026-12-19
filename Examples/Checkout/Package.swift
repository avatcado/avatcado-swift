// swift-tools-version: 6.2

import PackageDescription

let package = Package(
  name: "Checkout",
  platforms: [.macOS(.v14)],
  dependencies: [.package(name: "avatcado-swift", path: "../..")],
  targets: [
    .executableTarget(
      name: "Checkout",
      dependencies: [.product(name: "Avatcado", package: "avatcado-swift")])
  ]
)
