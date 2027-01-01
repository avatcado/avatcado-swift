# Avatcado for Swift

<img src="https://www.avatcado.com/logo-512.png" width="64" height="64" alt="" />

[![CI](https://github.com/avatcado/avatcado-swift/actions/workflows/ci.yml/badge.svg)](https://github.com/avatcado/avatcado-swift/actions/workflows/ci.yml)
![Swift 6](https://img.shields.io/badge/Swift-6-F05138)
[![MIT](https://img.shields.io/badge/license-MIT-126544)](LICENSE)

Validate VAT, Australian GST and EORI numbers, retrieve VAT rates, submit checks and verify signed webhooks with [Avatcado](https://www.avatcado.com). Designed for **server-side Swift** with async/await, `Sendable` values, `Codable` response models and structured cancellation.

[API guide](docs/api.md) · [Checkout app](Examples/Checkout) · [Compatibility](COMPATIBILITY.md) · [Changelog](CHANGELOG.md)

## Install with Swift Package Manager

This guide covers 0.1.0. Use Swift 6.2.1 on macOS 14 or later or Swift 6.4.4 on Linux. For your server application, add the following dependency to `Package.swift`.

```swift-package
.package(url: "https://github.com/avatcado/avatcado-swift.git", exact: "0.1.0")
```

Add `.product(name: "Avatcado", package: "avatcado-swift")` to your target's dependencies. Run `swift package resolve` from the directory containing `Package.swift` and commit `Package.resolved` with your application. macOS uses CryptoKit. Linux uses Apple's Swift Crypto.

To try the [checkout example](Examples/Checkout) from a clone, run `swift run --package-path Examples/Checkout Checkout` at the repository root. Its [manifest](Examples/Checkout/Package.swift) uses the local SDK. The default run uses only simulated responses.

### Upgrade safely

Before 1.0, a new minor release can introduce incompatible changes. Review the [release notes](https://github.com/avatcado/avatcado-swift/releases) and [compatibility policy](COMPATIBILITY.md) before changing the exact version. Run `swift package resolve` again, inspect the changes to `Package.resolved` and test your server on its deployment platform before committing both files.

### First check, entirely offline

```swift
import Avatcado

func offlineDemo() async throws {
    let fake = MockTransport(MockTransport.vat("DE111111111", valid: true))
    let api = try Avatcado(apiKey: "avat_test_sdk_fixture", transport: fake)
    let result = try await api.vat.validate("DE111111111")
    precondition(result.data.valid)
    try await fake.assertSatisfied()
}
```

`MockTransport` serves responses in order, never sends requests and fails on unexpected calls. Create one per test. The [checkout app](Examples/Checkout/Sources/Checkout/Checkout.swift) also handles a completed negative answer, malformed input and a registry outage.

### First test request

[Create a free account](https://www.avatcado.com/sign-up), generate an `avat_test_` key and supply it through `AVATCADO_TEST_KEY` on the server. Run the checkout example with `swift run --package-path Examples/Checkout Checkout --test`. It validates one synthetic number. Omit `--test` to use only offline fixtures.

**Never embed Avatcado keys or webhook secrets in distributed apps.** Authenticate the app to your own backend, authorize each requested action, apply rate limits and return only the fields the app needs. The SDK never discovers credentials automatically.

## Handle the outcome

```swift
import Avatcado

func checkCustomer(_ number: String, using api: Avatcado) async throws -> String {
    do {
        let reply = try await api.vat.validate(number)
        if reply.meta.stale { return "Review stale answer" }
        if reply.meta.sourceStatus == .fallback { return "Review national source" }
        return reply.data.valid ? "Verified" : "Negative"
    } catch let error as AvatcadoError {
        switch error.kind {
        case .invalidInput: return "Correct the format"
        case .network, .timeout, .unavailable, .rateLimited: return "Try later"
        default: return "Check account and integration"
        }
    }
}
```

| [Test value](https://docs.avatcado.com/test-mode) | Outcome |
| --- | --- |
| `DE111111111` | Completed, valid |
| `DE000000000` | Completed, negative |
| `DE123` | Invalid format |
| `DE999999999` | Registry unavailable |
| `DE666666666` and `DE777777777` | Short burst or monthly quota exceeded |

The throwing API keeps cancellation distinct from service errors. Use `error.kind` for control flow and `error.code` for precise causes. Successful results carry typed `data`, `meta`, HTTP `status` and `rateLimit`. Error details can contain private information. Avoid logging input numbers, URLs, request IDs, response bodies, keys and signatures.

## Operations

| Area | Methods |
| --- | --- |
| VAT and Australian GST | `vat.validate`, `vat.validateBatch` |
| Async | `vat.submit`, `vat.submitBatch` |
| EORI | `eori.validate` |
| VAT rates | `rates.list`, `rates.get` |
| Webhook settings | `webhooks.getConfig`, `putConfig`, `deleteConfig`, `test` |
| Delivery history | `webhooks.listDeliveries`, `getDelivery`, `replay` |

Omit `cache` and `fallback` for server defaults. A `requesterVatNumber` changes both defaults to off. Explicit `true` and `false` values are independent. Distinguish stale answers and national fallback from a fresh VIES consultation. A `consultationNumber` appears only if returned.

Batch results are ordered. Match `BatchItem.checked` and `BatchItem.failed` individually. For queued jobs, store `data.requestID` or `data.batchID` separately from the HTTP `meta.requestID`. Check immediately rejected items before expecting a callback. Only accepted items can appear in the callback.

## Verify signed callbacks

Use the original bytes and signing secret. Reject duplicate security headers at your HTTP boundary before converting them to a dictionary. Let the verifier use the current clock in production.

```swift
import Avatcado
import Foundation

func receive(
    body: Data, headers: [String: String], secret: String, now: Date = Date()
) throws -> WebhookEvent {
    try WebhookVerifier.verify(body: body, headers: headers, secret: secret, now: now)
}
```

Reject invalid events. Use the verified event to choose between `validationCompleted`, `validationFailed`, `batchCompleted`, `test` and `unknown`. Deduplicate using the account and signed job identifier. Record accepted work durably before acknowledging it. A replay may have a new delivery ID or signature.

**Test and live keys share the account's webhook configuration.** A delivery test or replay may contact a real receiver. Queued validation requires a live key, an eligible account and an enabled webhook. Test keys cannot queue work.

## Configure reliability

Reuse a client across tasks. The defaults are ten seconds per attempt, thirty seconds total and zero retries. Configure `timeout`, `totalTimeout`, `maxRetries` and `maxRetryDelay` by name. Use `requestID` on any method and `onAttempt` to observe elapsed time, HTTP status and retry decisions. Task cancellation interrupts both active requests and retry delays.

Only reads can retry timeouts and transient network failures. A write can retry an explicit `429 burst_limit_exceeded` refusal before dispatch. A malformed or repeated `Retry-After` header stops retries. If a batch omits rows or the registry metadata conflicts, the SDK reports `AvatcadoError.Kind.invalidResponse`. Keep the decision pending.

See the [API guide](docs/api.md) for retry safety, quotas, metadata, transport customization and webhook processing. [Contributing](CONTRIBUTING.md) explains how to verify the source archive, checkout app and README examples in a clean SwiftPM project.

Maintained by Remco de Jongh. [MIT license](LICENSE).
