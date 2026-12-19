# Checkout review

The server-side example prints `verified`, `negative`, `editNumber` and `tryLater` for four synthetic checks. Unknown or stale registry information is routed to review. Your service owns the tax decision.

Run `swift run Checkout` in this folder. SwiftPM uses the SDK two directories above, so you can try the example before the first release. The default run uses offline fixtures and requires no API key.

To exercise one synthetic request with the test service, supply `AVATCADO_TEST_KEY` on the server and pass `--test`. The example rejects other key prefixes. The [local source check](../../CONTRIBUTING.md) runs the offline path against a separately extracted candidate. For a standalone application, follow the [installation guide](../../README.md#install-with-swift-package-manager).
