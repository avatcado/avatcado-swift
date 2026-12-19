import Foundation

#if canImport(CryptoKit)
  import CryptoKit
#else
  import Crypto
#endif

public struct ValidationEventMeta: ResponseMetadata {
  public let requestID: String
  public let source: String
  public let sourceStatus: SourceStatus
  public let cached: Bool
  public let stale: Bool
  public let cachedAt: Date?
  enum CodingKeys: String, CodingKey {
    case requestID = "request_id"
    case source
    case sourceStatus = "source_status"
    case cached
    case stale
    case cachedAt = "cached_at"
  }
}

public struct ValidationFailure: Codable, SensitiveValue {
  public let vatNumber: String
  public let requesterVatNumber: String?
  enum CodingKeys: String, CodingKey {
    case vatNumber = "vat_number"
    case requesterVatNumber = "requester_vat_number"
  }
}

public struct BatchEvent: Codable, SensitiveValue {
  public let batchID: String
  public let results: [BatchItem]
  public let summary: BatchSummary
  enum CodingKeys: String, CodingKey {
    case batchID = "batch_id"
    case results
    case summary
  }
  public init(from decoder: Decoder) throws {
    let fields = try decoder.container(keyedBy: CodingKeys.self)
    batchID = try fields.decode(String.self, forKey: .batchID)
    results = try fields.decode([BatchItem].self, forKey: .results)
    summary = try fields.decode(BatchSummary.self, forKey: .summary)
    try summary.validate(results)
  }
}

/// Only a successful signature check decodes an event. Use signed job IDs for deduplication.
public enum WebhookEvent: SensitiveValue, Encodable {
  case validationCompleted(VATValidation, meta: ValidationEventMeta, createdAt: Date)
  case validationFailed(ValidationFailure, error: ItemError, meta: RequestMeta, createdAt: Date)
  case batchCompleted(BatchEvent, createdAt: Date)
  case test(message: String, createdAt: Date)
  case unknown(type: String, payload: JSONValue)

  private enum Keys: String, CodingKey {
    case event, data, meta, error
    case createdAt = "created_at"
  }

  fileprivate static func decode(_ body: Data) throws -> Self {
    struct Header: Decodable {
      let event: String
      let error: JSONValue?
      let createdAt: Date
      enum CodingKeys: String, CodingKey {
        case event, error
        case createdAt = "created_at"
      }
    }
    struct Completed: Decodable {
      let data: VATValidation
      let meta: ValidationEventMeta
    }
    struct Failed: Decodable {
      let data: ValidationFailure
      let error: ItemError
      let meta: RequestMeta
    }
    struct Batch: Decodable { let data: BatchEvent }
    struct Probe: Decodable {
      struct Body: Decodable { let message: String }
      let data: Body
    }
    guard WireKeys.valid(body, as: .callback) else { throw InvalidWireValue.shape }
    let decoder = AvatcadoJSON.decoder()
    let header = try decoder.decode(Header.self, from: body)
    guard present(header.event) else { throw InvalidWireValue.shape }
    if ["validation.completed", "batch.completed", "test"].contains(header.event),
      header.error != nil
    {
      throw InvalidWireValue.shape
    }
    let created = header.createdAt
    switch header.event {
    case "validation.completed":
      let event = try decoder.decode(Completed.self, from: body)
      let meta = event.meta
      guard validJob(meta.requestID), event.data.complete,
        provenance(
          meta.source, meta.sourceStatus, cached: meta.cached, stale: meta.stale,
          cachedAt: meta.cachedAt)
      else { throw InvalidWireValue.shape }
      return .validationCompleted(event.data, meta: event.meta, createdAt: created)
    case "validation.failed":
      let event = try decoder.decode(Failed.self, from: body)
      guard validJob(event.meta.requestID), present(event.data.vatNumber),
        event.error.matches(event.data.vatNumber)
      else { throw InvalidWireValue.shape }
      return .validationFailed(event.data, error: event.error, meta: event.meta, createdAt: created)
    case "batch.completed":
      let batch = try decoder.decode(Batch.self, from: body).data
      guard validJob(batch.batchID), !batch.results.isEmpty,
        batch.results.allSatisfy({ $0.complete(historical: true) })
      else { throw InvalidWireValue.shape }
      return .batchCompleted(batch, createdAt: created)
    case "test":
      let message = try decoder.decode(Probe.self, from: body).data.message
      guard present(message) else { throw InvalidWireValue.shape }
      return .test(message: message, createdAt: created)
    default:
      return .unknown(type: header.event, payload: try decoder.decode(JSONValue.self, from: body))
    }
  }

  public func encode(to encoder: Encoder) throws {
    if case .unknown(_, let raw) = self { return try raw.encode(to: encoder) }
    var values = encoder.container(keyedBy: Keys.self)
    switch self {
    case .validationCompleted(let data, let meta, let created):
      try values.encode("validation.completed", forKey: .event)
      try values.encode(data, forKey: .data)
      try values.encode(meta, forKey: .meta)
      try values.encode(created, forKey: .createdAt)
    case .validationFailed(let data, let error, let meta, let created):
      try values.encode("validation.failed", forKey: .event)
      try values.encode(data, forKey: .data)
      try values.encode(error, forKey: .error)
      try values.encode(meta, forKey: .meta)
      try values.encode(created, forKey: .createdAt)
    case .batchCompleted(let data, let created):
      try values.encode("batch.completed", forKey: .event)
      try values.encode(data, forKey: .data)
      try values.encode(created, forKey: .createdAt)
    case .test(let message, let created):
      try values.encode("test", forKey: .event)
      try values.encode(["message": message], forKey: .data)
      try values.encode(created, forKey: .createdAt)
    case .unknown: break
    }
  }
}

public enum WebhookVerifier {
  /// Authenticate the exact bytes before decoding any fields. The clock tolerance is at most five minutes.
  public static func verify(
    body: Data, headers: [String: String], secret: String, now: Date = Date(),
    tolerance: Duration = .seconds(300)
  ) throws -> WebhookEvent {
    guard tolerance >= .zero, tolerance <= .seconds(300) else {
      throw AvatcadoError.invalidArgument
    }
    var normalized = [String: String]()
    for (name, value) in headers {
      let key = name.lowercased()
      guard normalized.updateValue(value, forKey: key) == nil else {
        throw AvatcadoError.invalidWebhook
      }
    }
    let current =
      normalized["x-avatcado-signature"] != nil || normalized["x-avatcado-timestamp"] != nil
    let prefix = current ? "x-avatcado-" : "x-vatly-"
    guard !secret.isEmpty, let time = normalized[prefix + "timestamp"], let seconds = Int64(time),
      String(seconds) == time, seconds >= 0,
      abs(now.timeIntervalSince1970.rounded(.down) - Double(seconds)) <= tolerance.timeInterval,
      let signature = normalized[prefix + "signature"], signature.hasPrefix("sha256="),
      signature.utf8.count == 71, body.count <= 2 * 1024 * 1024
    else { throw AvatcadoError.invalidWebhook }
    let hex = Array(signature.utf8.dropFirst(7))
    guard
      hex.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) || (65...70).contains($0) }
      )
    else {
      throw AvatcadoError.invalidWebhook
    }
    var bytes = Data()
    for index in stride(from: 0, to: 64, by: 2) {
      guard let byte = UInt8(String(decoding: hex[index...index + 1], as: UTF8.self), radix: 16)
      else { throw AvatcadoError.invalidWebhook }
      bytes.append(byte)
    }
    var signed = Data((time + ".").utf8)
    signed.append(body)
    let key = SymmetricKey(data: Data(secret.utf8))
    guard HMAC<SHA256>.isValidAuthenticationCode(bytes, authenticating: signed, using: key),
      let event = try? WebhookEvent.decode(body)
    else { throw AvatcadoError.invalidWebhook }
    return event
  }
}
