import Avatcado
import Foundation
import Testing

#if canImport(CryptoKit)
  import CryptoKit
#else
  import Crypto
#endif

private let secret = "local-signature-fixture"

@Test func futureAndHistoricalEvents() throws {
  let future = Data(
    #"{"event":"future","created_at":"2026-01-15T12:00:00Z","data":{"reference":"sensitive"}}"#.utf8
  )
  let event = try WebhookVerifier.verify(
    body: future, headers: sign(future), secret: secret, now: now)
  guard case .unknown(let type, _) = event else { throw ContractError.mismatch }
  #expect(type == "future")
  #expect(!String(reflecting: event).contains("sensitive"))
  let saved = Data(
    """
    {"event":"batch.completed","created_at":"2026-01-15T12:00:00Z","data":{"batch_id":"00000000-0000-4000-8000-000000000001",
    "results":[{"data":{"valid":true,"vat_number":"DE111111111","country_code":"DE",
    "company":null,"requested_at":"2026-01-15T12:00:00Z"},"meta":{}}],
    "summary":{"total":1,"succeeded":1,"failed":0}}}
    """.utf8)
  let batch = try WebhookVerifier.verify(
    body: saved, headers: sign(saved), secret: secret, now: now)
  guard case .batchCompleted(let data, _) = batch,
    case .checked(_, let meta) = data.results.first
  else { throw ContractError.mismatch }
  #expect(meta.cached == nil && meta.sourceStatus == nil)
}
private let now = Date(timeIntervalSince1970: 1_768_478_400)
private let probe = Data(
  """
  { "event":"test", "data":{"message":"café","future":1}, "created_at":"2026-01-15T12:00:00Z" }\n
  """.utf8)

private func sign(_ body: Data, _ offset: Int = 0) -> [String: String] {
  let timestamp = String(Int(now.timeIntervalSince1970) + offset)
  let code = HMAC<SHA256>.authenticationCode(
    for: Data((timestamp + ".").utf8) + body,
    using: SymmetricKey(data: Data(secret.utf8)))
  return [
    "X-Avatcado-Timestamp": timestamp,
    "X-Avatcado-Signature": "sha256=" + code.map { String(format: "%02x", $0) }.joined(),
  ]
}

@Test func exactWebhookBytesAndTolerance() throws {
  for offset in [-300, 0, 300] {
    let headers = sign(probe, offset)
    let legacy = Dictionary(
      uniqueKeysWithValues: headers.map {
        ($0.key.replacingOccurrences(of: "Avatcado", with: "Vatly"), $0.value)
      })
    for values in [headers, legacy] {
      let event = try WebhookVerifier.verify(body: probe, headers: values, secret: secret, now: now)
      guard case .test(let message, _) = event else { throw ContractError.mismatch }
      #expect(message == "café")
      #expect(!String(reflecting: event).contains("café"))
    }
  }
}

@Test func invalidEventsNeverLeakInputs() throws {
  let headers = sign(probe)
  for invalid in [
    [:], sign(probe, -301), sign(probe, 301), headers.filter { !$0.key.hasSuffix("Timestamp") },
    headers.merging(["x-avatcado-signature": "duplicate"]) { $1 },
    headers.merging(["X-Avatcado-Timestamp": "bad"]) { $1 },
  ] {
    do {
      _ = try WebhookVerifier.verify(body: probe, headers: invalid, secret: secret, now: now)
      Issue.record("Expected invalid signature")
    } catch let error as AvatcadoError {
      #expect(error.kind == .invalidWebhook)
      #expect(!error.localizedDescription.contains(secret))
    }
  }
  #expect(throws: AvatcadoError.self) {
    _ = try WebhookVerifier.verify(
      body: probe.dropLast(), headers: headers, secret: secret, now: now)
  }
  #expect(throws: AvatcadoError.self) {
    _ = try WebhookVerifier.verify(body: probe, headers: headers, secret: "wrong", now: now)
  }
  #expect(throws: AvatcadoError.self) {
    _ = try WebhookVerifier.verify(
      body: probe, headers: headers, secret: secret, now: now, tolerance: .seconds(301))
  }
  let malformed = Data("{".utf8)
  #expect(throws: AvatcadoError.self) {
    _ = try WebhookVerifier.verify(
      body: malformed, headers: sign(malformed), secret: secret, now: now)
  }
}

@Test func signedCallbacksRequireUsableEvidence() throws {
  for body in [
    #"{"event":"test","data":{"message":" "},"created_at":"2026-01-15T12:00:00Z"}"#,
    #"{"event":"validation.failed","data":{"vat_number":"DE000000000"},"error":{"code":"invalid_input","message":"rejected"},"meta":{"request_id":"bad"},"created_at":"2026-01-15T12:00:00Z"}"#,
    #"{"event":"validation.failed","data":{"vat_number":"DE000000000"},"error":{"code":"invalid_input","message":"rejected","vat_number":"AT000000000"},"meta":{"request_id":"00000000-0000-4000-8000-000000000001"},"created_at":"2026-01-15T12:00:00Z"}"#,
    #"{"event":"batch.completed","data":{"batch_id":"","results":[],"summary":{"total":0,"succeeded":0,"failed":0}},"created_at":"2026-01-15T12:00:00Z"}"#,
    #"{"event":"test","created_at":"2026-01-15T12:00:00Z","data":{"message":"first","message":"last"}}"#,
    #"{"event":"test","created_at":"2026-01-15T12:00:00Z","data":{"message":"ok"},"error":{"code":"upstream_unavailable","message":"retry"}}"#,
  ] {
    let wire = Data(body.utf8)
    #expect(throws: AvatcadoError.self) {
      _ = try WebhookVerifier.verify(body: wire, headers: sign(wire), secret: secret, now: now)
    }
  }
}
