# Offline Linux gateway build

The independent SwiftPM consumer in `scripts/verify.py` checks the ordinary package manifest. A separate test executable can compile the same library sources inside an isolated builder without contacting any package service. The offline build uses a reviewed local manifest and the pinned Apple [Swift Crypto](https://github.com/apple/swift-crypto) and [Swift ASN.1](https://github.com/apple/swift-asn1) sources.

## Prepare a dependency cache

On a trusted, network-enabled machine, fetch the two archives listed in [linux-dependencies.json](../scripts/linux-dependencies.json). Each entry records a release, revision, URL and SHA-256 digest. The fetch step checks digests and refuses unexpected archive bytes.

```sh
python3 -B scripts/offline.py fetch --cache .build/vendor
```

Transfer those two archives and the reviewed verification sources into the offline build environment. Preserve the licenses in the dependency trees. Use a full Swift 6.4.4 SDK and Python 3.10 or newer.

## Build with networking disabled

Run the following from the trusted verification checkout. Set `CANDIDATE` to the extracted SDK source directory. Use a fresh output directory. The script checks the archive digests again and copies regular Swift files from `Sources/Avatcado`. The runner and dependency manifest come from the trusted checkout. It never evaluates a candidate package manifest in the offline build.

```sh
python3 -B scripts/offline.py stage --cache .build/vendor --candidate "$CANDIDATE" --out .build/offline
SWIFTCI_USE_LOCAL_DEPS=1 swift build --package-path .build/offline/app --product GatewayCheck -j 2 --disable-index-store -c release
```

`SWIFTCI_USE_LOCAL_DEPS` directs Swift Crypto to the sibling Swift ASN.1 directory. The executable is `.build/offline/app/.build/release/GatewayCheck`. A Linux runtime needs the Swift runtime and FoundationNetworking dependencies. See [Swift's container guide](https://docs.swift.org/latest/documentation/swiftlinux/packaging/).

## Run the isolated check

Provide `contract.json` in the working directory and set `AVATCADO_BASE_URL` to an explicit `http://127.0.0.1:PORT` broker. The runner uses a fixed synthetic key and accepts no private credentials. It submits the 53 expected operations concurrently and checks the five callbacks. Missing configuration, unexpected responses and invalid signatures return a nonzero exit status. Keep the builder and runtime disposable with no external network, credentials or shared write access.
