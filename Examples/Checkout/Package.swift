// swift-tools-version: 6.2

import PackageDescription

let package = Package(
  name: "Checkout",
  platforms: [.macOS(.v14)],
  dependencies: [.package(url: "https://github.com/avatcado/avatcado-swift.git", from: "0.1.0")],
  targets: [
    .executableTarget(
      name: "Checkout",
      dependencies: [.product(name: "Avatcado", package: "avatcado-swift")])
  ]
)
