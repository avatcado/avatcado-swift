# Swift API guide

A server process should create one `Avatcado` client and share it across tasks. Pass the key explicitly from a secret store. The default origin is `https://api.avatcado.com`. The only other accepted origin is an explicit `http://127.0.0.1:PORT` for isolated tests. No redirect is followed.

## Validation and rates

Every operation accepts a final optional `requestID: String?`. Omit it for an automatically generated HTTP trace. Supply an opaque correlation value without private identifiers to join traces in your service. Return values have `data`, typed `meta`, HTTP `status` and `rateLimit`. Use `AvatcadoJSON.decoder()` and `AvatcadoJSON.encoder()` for ISO 8601 dates in Codable models.

| Method | Data | Metadata |
| --- | --- | --- |
| `vat.validate(_:)` | `VATValidation` | `VATMeta` |
| `vat.validateBatch(_:)` | `VATBatch` | `BatchMeta` |
| `vat.submit(_:)` | `Submission` | `RequestMeta` |
| `vat.submitBatch(_:)` | `BatchSubmission` | `RequestMeta` |
| `eori.validate(_:cache:)` | `EORIValidation` | `EORIMeta` |
| `rates.list()` | `[VATRates]` | `RatesMeta` with a count |
| `rates.get(_:)` | `VATRates` | `RequestMeta` |

VAT validation also covers Australian GST. Supply `requesterVatNumber` when needed. Both `cache` and `fallback` default to off on the server when a requester is present. `nil` omits each field. Explicit `true` and `false` values are independent. Set both flags to `false` for a fresh VIES consultation. Keep `consultationNumber` only when returned. EORI supports the cache flag alone. Rates are `Decimal` percentages, so `21` represents 21 percent.

`valid == false` is a completed negative answer. A valid number can lack company information or an address. Inspect `source`, `sourceStatus`, `cached`, `stale` and `cachedAt` together. A cached answer may be stale during an outage. A fallback from a national register does not establish a fresh VIES consultation. Unknown source names remain available as `sourceStatus.rawValue`.

Synchronous batches accept 1 through 50 numbers. Inputs preserve order and duplicates. Match `.checked(let value, let meta)` and `.failed(let error, let vatNumber)` individually. The success count includes negative determinations.

Async requests require an eligible live account and an enabled webhook. The 202 response acknowledges the submission. Match `Submission.requestID` with the signed callback's `meta.requestID`. For a batch, match `BatchSubmission.batchID`. Handle `rejected` entries immediately. A null batch ID means no work was accepted and no callback follows. See [async validation](https://docs.avatcado.com/async-validation).

## Webhooks

All methods below live under `webhooks` and return `RequestMeta` alongside data. Account settings apply to both test and live keys. Confirm the destination before sending any test delivery or replay.

| Method | Result | Behavior |
| --- | --- | --- |
| `getConfig()` | `WebhookConfig` | Contains the signing secret. Keep it private. |
| `putConfig(url:enabled:)` | `WebhookConfig` | Omit enabled to enable the URL, even on update. |
| `deleteConfig()` | `DeletedWebhook` | Removes the configuration and secret. History remains. |
| `test()` | `WebhookAttempt` | Check `success` and the receiver's optional `statusCode` even on HTTP 200. |
| `listDeliveries(limit:cursor:status:)` | `DeliveryPage` | Newest first. Limit 1 through 50, default 20. Filter by `.success` or `.failed`. Keep the same filter while using `nextCursor`. |
| `getDelivery(_:)` | `WebhookDelivery` | Sensitive historical payload, headers and response body. |
| `replay(_:)` | `WebhookAttempt` | Sends a saved event to the current endpoint. |

Verify each callback with the [README handler](../README.md#verify-signed-callbacks). Reject duplicate security headers and supply the original bytes. Verification uses HMAC-SHA256 with a complete current `X-Avatcado-` or legacy `X-Vatly-` header pair. The timestamp tolerance defaults to five minutes in either direction and cannot be increased.

Use the signed event body to select the action. The separate event header is unsigned. A failed validation carries a typed `ItemError`. Batch callbacks can have partial historical metadata. Deduplicate validation events using the signed request ID and batch events using the signed batch ID, scoped to the account. Persist the unique job and event atomically before responding. Acknowledge duplicates and process stored jobs separately. A test event has no job. Ignore unrecognized event types until supported. See [webhook delivery](https://docs.avatcado.com/webhooks).

## Errors and time budgets

Treat missing batch entries, mismatched summaries and contradictory cache flags as unresolved. A cached result needs its original timestamp. Unknown source statuses remain available for your application to review. A queued job needs a UUID to match its signed callback. Earlier batch callbacks can omit registry fields.

Match `AvatcadoError.kind` before inspecting `code`, `status`, `requestID`, `validationID`, `rateLimit` and `info`. Local failures have status zero. A malformed reply keeps its HTTP status when available. The SDK discards incomplete rejection bodies and suppresses unsafe error codes and links. Documentation links must point to the matching error at `docs.avatcado.com`. Upgrade links must point to the Avatcado billing dashboard. Server messages, submitted numbers, URLs and field issues can be sensitive and untrusted.

| Kind | Response |
| --- | --- |
| `invalidArgument` | Fix the local arguments or client configuration. |
| `invalidInput` | Correct submitted input or account configuration. Check the API code. |
| `unauthorized`, `forbidden` | Check credentials, account plan and test mode. |
| `notFound` | Check the requested resource or saved configuration. |
| `rateLimited` | Distinguish a burst rejection from exhausted monthly quota. |
| `network`, `timeout`, `unavailable` | Defer the decision and check whether an attempted write succeeded. |
| `invalidWebhook` | Reject the event. |
| `invalidResponse`, `other` | Investigate with an opaque trace. Keep the decision pending. |

`timeout` defaults to ten seconds per attempt. `totalTimeout` defaults to thirty seconds across attempts and delays. Both must be positive and cannot exceed one day. `maxRetries` accepts zero through ten and defaults to zero. `maxRetryDelay` defaults to five seconds. The client honors `Retry-After` in seconds or HTTP-date form. A required wait above either the cap or remaining budget stops retries. Otherwise it uses randomized exponential backoff.

Reads can retry network failures, timeouts, 502, 503 or 504. A write can retry only an explicit `429 burst_limit_exceeded` refusal before dispatch. A lost response can mean a job or delivery already ran. Check the result before attempting it again. A caller cancellation propagates as `CancellationError`. Do not convert it to an API failure.

Quota headers expose optional `limit`, `remaining`, `reset`, `burstLimit`, `burstRemaining` and `retryAfter`. `onAttempt` receives an operation name, attempt number, elapsed time, HTTP status, code, request ID and retry decision. Use only bounded labels for metrics. Do not log request IDs, URLs, keys, signatures or customer details.

## Custom transports

A malformed or repeated `Retry-After` value prevents another attempt. Preserve conflicting delay headers as an invalid value when adapting another HTTP client. A truncated 401 retains its authentication failure. Discard its incomplete body before returning the status to the client.

The built-in transport uses an ephemeral URLSession without persistent cookies, credentials or response cache. The built-in transport stops reading after two MiB or rejects a larger declared size immediately. The same size limit applies to webhook verification. Implement `HTTPTransport.send` for one cancellation-aware request. Return every HTTP status, honor `request.timeout` and avoid redirects and extra retries. A transport must cooperate with cancellation so the parent task can complete on time.

The `MockTransport` actor accepts a sequence of `HTTPResponse` values and exposes `callCount`. It records no request history. Await `assertSatisfied()` after all jobs finish. The [reliability tests](../tests/ReliabilityTests.swift) cover cancellation, custom failures and concurrent app tests.
