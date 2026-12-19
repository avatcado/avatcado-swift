// swift-tools-version: 6.2

import PackageDescription

// The standalone offline check compiles the candidate library sources with local dependencies.
let package = Package(
  name: "Gateway",
  platforms: [.macOS(.v14)],
  dependencies: [.package(path: "../swift-crypto")],
  targets: [
    .target(name: "Avatcado", dependencies: [.product(name: "Crypto", package: "swift-crypto")]),
    .executableTarget(name: "GatewayCheck", dependencies: ["Avatcado"]),
  ]
)
