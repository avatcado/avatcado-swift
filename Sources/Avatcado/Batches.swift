import Foundation

public struct BatchMeta: ResponseMetadata {
  public let requestID: String
  public let requestDurationMS: Int
  public let mode: String?
  public var requestDuration: Duration { .milliseconds(requestDurationMS) }
  enum CodingKeys: String, CodingKey {
    case requestID = "request_id"
    case requestDurationMS = "request_duration_ms"
    case mode
  }
}

/// Some historical batch callbacks lack registry metadata.
public struct ItemMeta: Codable, SensitiveValue {
  public let source: String?
  public let sourceStatus: SourceStatus?
  public let cached: Bool?
  public let stale: Bool?
  public let cachedAt: Date?
  enum CodingKeys: String, CodingKey {
    case source
    case sourceStatus = "source_status"
    case cached
    case stale
    case cachedAt = "cached_at"
  }
}

public struct ItemError: Codable, SensitiveValue {
  public let code: String
  public let message: String
  public let vatNumber: String?
  enum CodingKeys: String, CodingKey {
    case code
    case message
    case vatNumber = "vat_number"
  }
}

public enum BatchItem: Codable, SensitiveValue {
  case checked(VATValidation, meta: ItemMeta)
  case failed(ItemError, vatNumber: String)

  private enum Keys: String, CodingKey { case data, error, meta }
  private struct FailureMeta: Codable {
    let vatNumber: String
    enum CodingKeys: String, CodingKey { case vatNumber = "vat_number" }
  }

  public init(from decoder: Decoder) throws {
    let fields = try decoder.container(keyedBy: Keys.self)
    guard fields.contains(.data) != fields.contains(.error) else { throw InvalidWireValue.shape }
    if fields.contains(.data) {
      self = .checked(
        try fields.decode(VATValidation.self, forKey: .data),
        meta: try fields.decode(ItemMeta.self, forKey: .meta))
    } else {
      self = .failed(
        try fields.decode(ItemError.self, forKey: .error),
        vatNumber: try fields.decode(FailureMeta.self, forKey: .meta).vatNumber)
    }
  }

  public func encode(to encoder: Encoder) throws {
    var result = encoder.container(keyedBy: Keys.self)
    switch self {
    case .checked(let data, let meta):
      try result.encode(data, forKey: .data)
      try result.encode(meta, forKey: .meta)
    case .failed(let error, let number):
      try result.encode(error, forKey: .error)
      try result.encode(FailureMeta(vatNumber: number), forKey: .meta)
    }
  }
}

public struct BatchSummary: Codable, SensitiveValue {
  public let total: Int
  public let succeeded: Int
  public let failed: Int
  func validate(_ items: [BatchItem]) throws {
    let checked = items.filter { if case .checked = $0 { return true } else { return false } }.count
    guard total == items.count, succeeded == checked, failed == items.count - checked
    else { throw InvalidWireValue.shape }
  }
}

public struct VATBatch: Codable, SensitiveValue {
  public let results: [BatchItem]
  public let summary: BatchSummary
  private enum Keys: String, CodingKey { case results, summary }
  public init(from decoder: Decoder) throws {
    let fields = try decoder.container(keyedBy: Keys.self)
    results = try fields.decode([BatchItem].self, forKey: .results)
    summary = try fields.decode(BatchSummary.self, forKey: .summary)
    try summary.validate(results)
    for case .checked(_, let meta) in results {
      guard meta.source != nil, meta.sourceStatus != nil, meta.cached != nil, meta.stale != nil
      else { throw InvalidWireValue.shape }
    }
  }
}

/// The job identifier differs from the HTTP request trace.
public struct Submission: Codable, SensitiveValue {
  public let requestID: String
  public let status: String
  public let vatNumber: String
  enum CodingKeys: String, CodingKey {
    case requestID = "request_id"
    case status
    case vatNumber = "vat_number"
  }
}

public struct RejectedItem: Codable, SensitiveValue {
  public let vatNumber: String
  public let error: ItemError
  enum CodingKeys: String, CodingKey {
    case vatNumber = "vat_number"
    case error
  }
}

/// An all-rejected batch has no batch ID and no callback.
public struct BatchSubmission: Codable, SensitiveValue {
  private let batchIDValue: Nullable<String>
  public var batchID: String? { batchIDValue.value }
  public let status: String
  public let total: Int
  public let accepted: Int
  public let rejected: [RejectedItem]
  enum CodingKeys: String, CodingKey {
    case batchIDValue = "batch_id"
    case status
    case total
    case accepted
    case rejected
  }
  public init(from decoder: Decoder) throws {
    let fields = try decoder.container(keyedBy: CodingKeys.self)
    batchIDValue = try fields.decode(Nullable<String>.self, forKey: .batchIDValue)
    status = try fields.decode(String.self, forKey: .status)
    total = try fields.decode(Int.self, forKey: .total)
    accepted = try fields.decode(Int.self, forKey: .accepted)
    rejected = try fields.decode([RejectedItem].self, forKey: .rejected)
    guard accepted >= 0, total >= accepted, total - accepted == rejected.count,
      (batchID == nil) == (accepted == 0)
    else { throw InvalidWireValue.shape }
  }
}

extension VAT {
  private struct Payload: Encodable {
    enum CodingKeys: String, CodingKey {
      case vatNumber = "vat_number"
      case vatNumbers = "vat_numbers"
      case requesterVatNumber = "requester_vat_number"
      case cache, fallback
    }
    let vatNumber: String?
    let vatNumbers: [String]?
    let requesterVatNumber: String?
    let cache: Bool?
    let fallback: Bool?
  }

  /// Check up to 50 numbers in order, preserving duplicates and per-item errors.
  public func validateBatch(
    _ vatNumbers: [String], requesterVatNumber: String? = nil, cache: Bool? = nil,
    fallback: Bool? = nil, requestID: String? = nil
  ) async throws -> Response<VATBatch, BatchMeta> {
    guard (1...50).contains(vatNumbers.count) else { throw AvatcadoError.invalidArgument }
    let payload = Payload(
      vatNumber: nil, vatNumbers: vatNumbers, requesterVatNumber: requesterVatNumber,
      cache: cache, fallback: fallback)
    return try await client.call(
      "batchValidateVatNumbers", method: "POST", path: "/v1/validate/batch",
      body: AvatcadoJSON.encoder().encode(payload), submitted: vatNumbers.count,
      requestID: requestID)
  }

  public func submit(
    _ vatNumber: String, requesterVatNumber: String? = nil, cache: Bool? = nil,
    fallback: Bool? = nil, requestID: String? = nil
  ) async throws -> Response<Submission, RequestMeta> {
    let payload = Payload(
      vatNumber: vatNumber, vatNumbers: nil, requesterVatNumber: requesterVatNumber,
      cache: cache, fallback: fallback)
    return try await client.call(
      "asyncValidateVatNumber", method: "POST", path: "/v1/validate/async",
      body: AvatcadoJSON.encoder().encode(payload), expected: 202, requestID: requestID)
  }

  public func submitBatch(
    _ vatNumbers: [String], requesterVatNumber: String? = nil, cache: Bool? = nil,
    fallback: Bool? = nil, requestID: String? = nil
  ) async throws -> Response<BatchSubmission, RequestMeta> {
    guard (1...1000).contains(vatNumbers.count) else { throw AvatcadoError.invalidArgument }
    let payload = Payload(
      vatNumber: nil, vatNumbers: vatNumbers, requesterVatNumber: requesterVatNumber,
      cache: cache, fallback: fallback)
    return try await client.call(
      "asyncBatchValidateVatNumbers", method: "POST", path: "/v1/validate/async/batch",
      body: AvatcadoJSON.encoder().encode(payload), expected: 202, submitted: vatNumbers.count,
      requestID: requestID)
  }
}
