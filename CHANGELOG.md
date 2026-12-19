# Changelog

## Unreleased

* Preserve HTTP refusals when a response body stalls at the attempt deadline. Incomplete responses cannot authorize a write retry.
* Reject trailing commas in JSON before accepting an answer, verifying an event or deciding to retry a submission.

## 0.1.0

* Added a server-side Swift client for VAT, Australian GST, EORI, rates, batches and all webhook management operations.
* Added async/await, structured cancellation, Codable models, signed callback verification, rate limits and bounded retries.
* Added an actor-based mock, checkout application, shared contract checks and isolated SwiftPM installation tests.
* Reject incomplete batches, contradictory registry metadata, ambiguous retry instructions and malformed signed job confirmations.
* Preserve HTTP refusals after interrupted reads and restrict recovery links to approved Avatcado routes.
* Stop oversized responses while streaming and propagate transport cancellation without another attempt.
