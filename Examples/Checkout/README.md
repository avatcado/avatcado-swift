# Checkout review

The server-side example prints `verified`, `negative`, `editNumber` and `tryLater` for four synthetic checks. Unknown or stale registry information is routed to review. Your service owns the tax decision.

Run `swift run Checkout` in this folder once the SDK is tagged. To exercise one synthetic request with the test service, supply `AVATCADO_TEST_KEY` on the server and pass `--test`. The example rejects other key prefixes. The [local source check](../../CONTRIBUTING.md) runs the offline path against an extracted candidate.
