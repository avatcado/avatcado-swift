import Avatcado
import Foundation

// Compiled against the installed package in the separate gateway consumer, too.
struct Fixture: Decodable, Sendable {
  let version: Int
  let webhookSecret: String
  enum CodingKeys: String, CodingKey {
    case version, cases
    case webhookSecret = "webhook_secret"
  }
  let cases: [Scenario]
}

struct Scenario: Decodable, Sendable {
  struct Request: Decodable, Sendable {
    let path: String
    let method: String
    let headers: [String: String]
    let body: [String: JSONValue]?
  }
  struct Expected: Decodable, Sendable {
    let status: Int
    let headers: [String: String]
    let body: [String: JSONValue]
  }
  let id: String
  let operation: String
  let request: Request
  let response: Expected
  let callbacks: [Callback]?
}

struct Callback: Decodable, Sendable, Equatable {
  let headers: [String: String]
  let body: String
  func verify(secret: String) throws {
    let bytes = Data(body.utf8)
    let date = Date(
      timeIntervalSince1970: Double(try required(headers["x-avatcado-timestamp"])) ?? 0)
    let event = try WebhookVerifier.verify(body: bytes, headers: headers, secret: secret, now: date)
    let expected = try JSONDecoder().decode(JSONValue.self, from: bytes)
    try ensure(try normalized(event) == expected)
    for (invalid, clock) in [(bytes + Data([32]), date), (bytes, date.addingTimeInterval(301))] {
      do {
        _ = try WebhookVerifier.verify(body: invalid, headers: headers, secret: secret, now: clock)
        throw ContractError.mismatch
      } catch let error as AvatcadoError { try ensure(error.kind == .invalidWebhook) }
    }
  }
}

enum ContractError: Error {
  case mismatch
  case assertion(Int)
}
func ensure(_ condition: Bool, line: Int = #line) throws {
  guard condition else { throw ContractError.assertion(line) }
}
func required<T>(_ input: T?) throws -> T {
  guard let input else { throw ContractError.mismatch }
  return input
}
func normalized<T: Encodable>(_ value: T) throws -> JSONValue {
  try JSONDecoder().decode(JSONValue.self, from: AvatcadoJSON.encoder().encode(value))
}

extension Scenario {
  func verify(using client: Avatcado) async throws {
    let trace = try required(request.headers["x-request-id"])
    let path = request.path
    let url = try required(URLComponents(string: path))
    var args = request.body ?? [:]
    for pair in url.queryItems ?? [] {
      let item = try required(pair.value)
      if let boolean = Bool(item) {
        args[pair.name] = .bool(boolean)
      } else {
        args[pair.name] = .string(item)
      }
    }
    let parts = url.path.split(separator: "/").map(String.init)
    let cache = args["cache"]?.boolValue
    let fallback = args["fallback"]?.boolValue
    let requester = args["requester_vat_number"]?.stringValue
    func text(_ key: String) throws -> String { try required(args[key]?.stringValue) }
    func numbers() throws -> [String] {
      guard case .array(let array) = args["vat_numbers"] else { throw ContractError.mismatch }
      return try array.map { try required($0.stringValue) }
    }
    func compareLimit(_ rate: RateLimit) throws {
      let headers = response.headers
      try ensure(rate.remaining == headers["x-ratelimit-remaining"].flatMap(Int.init))
      try ensure(rate.limit == headers["x-ratelimit-limit"].flatMap(Int.init))
      try ensure(
        rate.retryAfter == headers["retry-after"].flatMap(Int.init).map { Duration.seconds($0) })
      if let reset = headers["x-ratelimit-reset"] {
        try ensure(try normalized(rate.reset) == .string(reset))
      }
    }
    func compare<T: Encodable, M>(_ result: Response<T, M>) throws {
      try ensure(result.status == response.status)
      try ensure(try normalized(result.data) == response.body["data"])
      try ensure(try normalized(result.meta) == response.body["meta"])
      try compareLimit(result.rateLimit)
    }
    do {
      switch operation {
      case "validateVatNumber":
        try compare(
          await client.vat.validate(
            text("vat_number"), requesterVatNumber: requester,
            cache: cache, fallback: fallback, requestID: trace))
      case "batchValidateVatNumbers":
        try compare(
          await client.vat.validateBatch(
            numbers(), requesterVatNumber: requester,
            cache: cache, fallback: fallback, requestID: trace))
      case "asyncValidateVatNumber":
        try compare(
          await client.vat.submit(
            text("vat_number"), requesterVatNumber: requester,
            cache: cache, fallback: fallback, requestID: trace))
      case "asyncBatchValidateVatNumbers":
        try compare(
          await client.vat.submitBatch(
            numbers(), requesterVatNumber: requester,
            cache: cache, fallback: fallback, requestID: trace))
      case "validateEoriNumber":
        try compare(await client.eori.validate(text("eori_number"), cache: cache, requestID: trace))
      case "listVatRates": try compare(await client.rates.list(requestID: trace))
      case "getVatRateByCountry": try compare(await client.rates.get(parts[2], requestID: trace))
      case "getWebhookConfig": try compare(await client.webhooks.getConfig(requestID: trace))
      case "putWebhookConfig":
        try compare(
          await client.webhooks.putConfig(
            url: text("url"), enabled: args["enabled"]?.boolValue,
            requestID: trace))
      case "deleteWebhookConfig": try compare(await client.webhooks.deleteConfig(requestID: trace))
      case "testWebhook": try compare(await client.webhooks.test(requestID: trace))
      case "listWebhookDeliveries":
        try compare(
          await client.webhooks.listDeliveries(
            limit: args["limit"]?.stringValue.flatMap(Int.init),
            cursor: args["cursor"]?.stringValue, status: DeliveryStatus(rawValue: text("status")),
            requestID: trace))
      case "getWebhookDelivery":
        try compare(await client.webhooks.getDelivery(parts[3], requestID: trace))
      case "replayWebhookDelivery":
        try compare(await client.webhooks.replay(parts[3], requestID: trace))
      default: throw ContractError.mismatch
      }
    } catch let failure as AvatcadoError {
      try ensure(failure.status == response.status && failure.requestID == trace)
      try ensure(try normalized(failure.info) == response.body["error"])
      try compareLimit(failure.rateLimit)
    }
  }
}
