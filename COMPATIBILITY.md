# Compatibility

| SDK | Swift tools | Target platforms | Signing library |
| --- | --- | --- | --- |
| 0.1.0 candidate | Swift 6.2.1 on macOS, 6.4.4 on Linux | macOS 14 or newer and Linux | CryptoKit on macOS, Swift Crypto 5.4 or newer in 5.x on Linux |

CI targets macOS and Ubuntu. The package is designed for server-side Swift. Keep secrets behind a backend in distributed applications. SwiftPM builds from source. Every candidate must be checked with a fresh consumer on supported platforms.

We follow semantic versioning. Before 1.0, incompatible changes require a new minor release and migration notes. Patch releases preserve source compatibility. After 1.0, breaking changes require a new major release. Deprecations include replacement guidance and remain available for at least one full minor release before removal in an eligible breaking release.

The [reviewed symbol graph](api/Avatcado.api) checks public declarations and conformances. Before release, also compare with the most recent published tag using SwiftPM's API compatibility tools and compile the reference app. This first candidate has no prior published baseline.
