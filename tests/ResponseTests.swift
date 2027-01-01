import Avatcado
import Foundation
import Testing

private let number = "DE000000000"
private let job = "00000000-0000-4000-8000-000000000001"
private let meta = #"{"request_id":"trace","request_duration_ms":2}"#
private let negative = String(decoding: negativeBody, as: UTF8.self)

private func response(_ body: String, status: Int = 200) throws -> Avatcado {
  try Avatcado(
    apiKey: syntheticKey,
    transport: MockTransport(HTTPResponse(status: status, body: Data(body.utf8))))
}

private func reply(_ data: String) throws -> Avatcado {
  try response(#"{"data":\#(data),"meta":\#(meta)}"#)
}

private func malformed<T: Sendable>(_ status: Int = 200, action: () async throws -> T) async throws
{
  do {
    _ = try await action()
    Issue.record("Expected an unresolved result")
  } catch let failure as AvatcadoError {
    #expect(failure.kind == .invalidResponse)
    #expect(failure.status == status)
    #expect(!failure.retryable)
  }
}

private func terminalWrite(_ body: String, headers: [String: String] = [:]) async throws {
  let mock = MockTransport(HTTPResponse(status: 429, headers: headers, body: Data(body.utf8)))
  let client = try Avatcado(apiKey: syntheticKey, maxRetries: 1, transport: mock)
  do {
    _ = try await client.vat.submit(number)
    Issue.record("Expected a rate limit")
  } catch let failure as AvatcadoError {
    #expect(failure.kind == .rateLimited)
    #expect(!failure.retryable)
  }
  try await mock.assertSatisfied()
}

@Test func ambiguousRateLimitsCannotRepeatWrites() async throws {
  let refusal = String(decoding: burst.body, as: UTF8.self)
  let cases = [
    refusal.replacingOccurrences(of: "wait", with: " "),
    refusal.replacingOccurrences(of: "trace", with: ""),
    refusal.replacingOccurrences(of: "\"meta\":", with: "\"data\":null,\"meta\":"),
    refusal.replacingOccurrences(of: "\"meta\":", with: "\"DATA\":null,\"meta\":"),
    refusal.replacingOccurrences(of: "\"message\":", with: "\"code\":\"other\",\"message\":"),
    refusal.replacingOccurrences(of: "\"message\":", with: #""c\u006fde":"other","message":"#),
  ]
  for value in cases { try await terminalWrite(value) }
}

@Test func retryAfterRequiresAnUnambiguousDelay() async throws {
  let refusal = String(decoding: burst.body, as: UTF8.self)
  for header in ["ignored", "0, 3600", "+0", "-0", ""] {
    try await terminalWrite(refusal, headers: ["Retry-After": header])
  }
  try await terminalWrite(refusal, headers: ["retry-after": "0", "Retry-After": "3600"])
}

@Test func transportCancellationCannotBecomeANetworkRetry() async throws {
  let client = try Avatcado(
    apiKey: syntheticKey, maxRetries: 1,
    transport: Stub { _ in
      throw URLError(.cancelled)
    })
  await #expect(throws: CancellationError.self) { _ = try await client.rates.list() }
}

@Test func safeErrorLinksAndCodes() async throws {
  let docs = "https://docs.avatcado.com/errors/tier_insufficient"
  for (code, link, billing, safe) in [
    ("tier_insufficient", docs, "https://www.avatcado.com/dashboard/billing", true),
    ("tier_insufficient", docs, "https://avatcado.com/dashboard/billing", true),
    (
      "tier_insufficient", docs + "/other",
      "https://avatcado.com@invalid.example/dashboard/billing", false
    ),
    ("avat_private_material", docs, "https://other.invalid", false),
  ] {
    let body =
      #"{"error":{"code":"\#(code)","message":"private","docs_url":"\#(link)","upgrade_url":"\#(billing)"},"meta":\#(meta)}"#
    do {
      _ = try await response(body, status: 403).webhooks.getConfig()
      Issue.record("Expected a forbidden error")
    } catch let failure as AvatcadoError {
      #expect(failure.kind == .forbidden)
      #expect(!failure.code.contains("private"))
      #expect(failure.info?.docsURL == (safe ? link : nil))
      #expect(failure.info?.upgradeURL == (safe ? billing : nil))
    }
  }
}

@Test func contradictorySourceEvidenceIsUnresolved() async throws {
  for (expected, replacement) in [
    ("\"source\":\"test\"", "\"source\":\" \""),
    ("\"cached\":false", "\"cached\":true"), ("\"stale\":false", "\"stale\":true"),
    ("\"live\"", "\"cached\""), ("\"trace\"", "\" \""), ("\"mode\":\"test\"", "\"mode\":\"other\""),
    ("\"request_duration_ms\":2", "\"request_duration_ms\":-1"),
  ] {
    let body = negative.replacingOccurrences(of: expected, with: replacement)
    #expect(body != negative)
    try await malformed { try await response(body).vat.validate(number) }
  }
  let eori = negative.replacingOccurrences(of: "vat_number", with: "eori_number")
    .replacingOccurrences(of: "live", with: "fallback")
  try await malformed { try await response(eori).eori.validate(number) }
}

@Test func invalidEnvelopesAndRateTotalsAreUnresolved() async throws {
  for name in ["error", "Data", "ERROR", "data", "meta"] {
    let mixed = String(negative.dropLast()) + ",\"\(name)\":null}"
    try await malformed { try await response(mixed).vat.validate(number) }
  }
  let rates = #"{"data":[],"meta":{"request_id":"trace","count":1}}"#
  try await malformed { try await response(rates).rates.list() }
}

@Test func preserveDuplicateBatchAccounting() async throws {
  let batch = #"{"results":[\#(negative)],"summary":{"total":1,"succeeded":1,"failed":0}}"#
  try await malformed { try await reply(batch).vat.validateBatch([number, number]) }
  let queued =
    #"{"data":{"batch_id":"\#(job)","total":1,"accepted":1,"status":"pending","rejected":[]},"meta":\#(meta)}"#
  try await malformed(202) {
    try await response(queued, status: 202).vat.submitBatch([number, number])
  }
  for (identifier, status) in [("short", "pending"), (job, "completed")] {
    let single =
      #"{"data":{"request_id":"\#(identifier)","status":"\#(status)","vat_number":"\#(number)"},"meta":\#(meta)}"#
    try await malformed(202) { try await response(single, status: 202).vat.submit(number) }
    let many = queued.replacingOccurrences(of: job, with: identifier).replacingOccurrences(
      of: "pending", with: status)
    try await malformed(202) { try await response(many, status: 202).vat.submitBatch([number]) }
  }
}

@Test func webhookManagementNeedsCompleteEvidence() async throws {
  try await malformed { try await reply(#"{"deleted":false}"#).webhooks.deleteConfig() }
  try await malformed {
    try await reply(#"{"has_more":true,"deliveries":[]}"#).webhooks.listDeliveries()
  }
  try await malformed {
    try await reply(#"{"success":false,"status_code":777,"duration_ms":0}"#).webhooks.test()
  }
  for (url, secret) in [
    ("http://example.test/receive", "private"), ("https://example.test/receive", " "),
  ] {
    let config =
      #"{"enabled":true,"url":"\#(url)","signing_secret":"\#(secret)","created_at":"2026-01-15T12:00:00Z"}"#
    try await malformed { try await reply(config).webhooks.getConfig() }
  }
  for (identifier, number, status) in [("short", 1, 200), (job, 0, 200), (job, 1, 777)] {
    let page =
      #"{"has_more":true,"deliveries":[{"id":"\#(identifier)","event_type":"test","url":"https://example.test/receive","success":true,"response_status":\#(status),"duration_ms":0,"attempt_number":\#(number),"created_at":"2026-01-15T12:00:00Z"}]}"#
    try await malformed { try await reply(page).webhooks.listDeliveries() }
  }
}

@Test func asyncBatchBoundsAreEnforcedBeforeDispatch() async throws {
  let mock = MockTransport(responses: [])
  let client = try Avatcado(apiKey: syntheticKey, transport: mock)
  for values in [[], Array(repeating: number, count: 1001)] {
    do {
      _ = try await client.vat.submitBatch(values)
      Issue.record("Expected an invalid argument")
    } catch let failure as AvatcadoError {
      #expect(failure.kind == .invalidArgument)
    }
  }
  try await mock.assertSatisfied()
}

@Test func unknownOptionalFieldsRemainForwardCompatible() async throws {
  let body = negative.replacingOccurrences(of: "\"live\"", with: "\"future_status\"")
    .replacingOccurrences(
      of: "\"data\":", with: #""future":{"quoted":"a\"b{ : }", "valid":false},"data":"#)
  let result = try await response(body).vat.validate(number)
  #expect(result.meta.sourceStatus.rawValue == "future_status")
  #expect(!result.data.valid)
}

@Test func trailingCommasNeverAuthorizeARetryOrSettleAVATCheck() async throws {
  let refusal = String(decoding: burst.body, as: UTF8.self)
  try await terminalWrite(String(refusal.dropLast()) + ", \n}", headers: ["Retry-After": "0"])
  try await terminalWrite(
    String(refusal.dropLast()) + #","future":[true, ]}"#, headers: ["Retry-After": "0"])
  let invalid = String(negative.dropLast()) + ",}"
  try await malformed { try await response(invalid).vat.validate(number) }
  let valid = String(negative.dropLast()) + #","future":"comma,} and ,]"}"#
  let result = try await response(valid).vat.validate(number)
  #expect(!result.data.valid)
}
