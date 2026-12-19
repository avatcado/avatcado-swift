// swift-tools-version: 6.2

import PackageDescription

#if os(Linux)
  let packages: [Package.Dependency] = [
    .package(url: "https://github.com/apple/swift-crypto.git", from: "5.4.0")
  ]
  let signing: [Target.Dependency] = [.product(name: "Crypto", package: "swift-crypto")]
#else
  let packages: [Package.Dependency] = []
  let signing: [Target.Dependency] = []
#endif

let package = Package(
  name: "avatcado-swift",
  platforms: [.macOS(.v14)],
  products: [.library(name: "Avatcado", targets: ["Avatcado"])],
  dependencies: packages,
  targets: [
    .target(name: "Avatcado", dependencies: signing),
    .testTarget(
      name: "AvatcadoTests", dependencies: [.target(name: "Avatcado")] + signing,
      path: "tests", resources: [.copy("fixtures")]),
  ]
)
