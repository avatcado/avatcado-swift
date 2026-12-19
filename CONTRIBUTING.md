# Contributing

Use Swift 6.2.1 on macOS or Swift 6.4.4 on Ubuntu 24.04, plus Python 3.10 or newer. Both builds check the same public API snapshot. Start with a failing test, implement the change and run the complete verification. The tests use synthetic responses and a loopback server without credentials.

## Check the source installation

```sh
swift format format --in-place --recursive Package.swift Sources tests Examples scripts/gateway
bash scripts/test-swift.sh
python3 -B scripts/test_gates.py
python3 -B scripts/verify.py --out .build/dist
```

Use a fresh output directory for each candidate. The verification script runs strict formatting, Swift Testing and symbol checks. It builds an archive, extracts it into a temporary directory, installs that copy through SwiftPM and runs the checkout and all README examples. A separate local service checks every operation, verified callback, redirect policy and in-flight cancellation. A missing test or invalid archive blocks candidate generation. The [offline portable build](docs/offline.md) verifies pinned dependency sources independently.

Run `swift run --package-path Examples/Checkout Checkout` from the repository root. The example uses the local SDK even when no tag exists. Verification copies the app to a temporary directory and points it at the independently extracted package. Both manifests stay in the weekly Swift dependency checks.

If SwiftPM itself stops with a segmentation fault during Linux symbol extraction, the checker discards the incomplete graph and tries once with a single job. A missing graph, another crash or any API difference still fails verification.

## Review a change

* Keep public value models Codable and Sendable. Preserve argument labels, optional flags, cancellation and safe descriptions.
* The versioned contract contains synthetic values only. Update it from the reviewed export and keep all scenario and callback assertions active.
* Check changes in `api/Avatcado.api`. The compilers spell some protocol and nested types differently. The checker uses Swift symbol identities to recognize those cases and preserve the `@Sendable` callback requirement. Run `python3 scripts/api.py --update` only after reviewing the compatibility implications. Verify breaking changes separately against the most recent released tag.
* Keep the portable dependency pins, source digests and test coverage current. Update the changelog and executable examples.
* Keep credentials, private customer data and request identifiers out of diagnostics and issues.

## Release review

The read-only workflow assembles a candidate source archive. A trusted release process must check the exact candidate digest and repository revision against protected staging and verify the prior public API before creating an immutable semantic version tag. Missing or failed checks block release. After release, install the exact tag through SwiftPM in a fresh consumer and repeat staging verification. Use a new version for corrections. Never move a released tag.
