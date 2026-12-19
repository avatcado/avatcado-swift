import Foundation

public struct EORIValidation: Codable, SensitiveValue {
  public let valid: Bool
  public let eoriNumber: String
  public let countryCode: String
  private let companyValue: Nullable<Company>
  public var company: Company? { companyValue.value }
  public let requestedAt: Date
  enum CodingKeys: String, CodingKey {
    case valid
    case eoriNumber = "eori_number"
    case countryCode = "country_code"
    case companyValue = "company"
    case requestedAt = "requested_at"
  }
}

public struct EORIMeta: ResponseMetadata {
  public let requestID: String
  public let source: String
  public let sourceStatus: SourceStatus
  public let cached: Bool
  public let stale: Bool
  public let cachedAt: Date?
  public let mode: String?
  public let requestDurationMS: Int
  public var requestDuration: Duration { .milliseconds(requestDurationMS) }
  enum CodingKeys: String, CodingKey {
    case requestID = "request_id"
    case source
    case sourceStatus = "source_status"
    case cached
    case stale
    case cachedAt = "cached_at"
    case mode
    case requestDurationMS = "request_duration_ms"
  }
}

public struct EORI: SensitiveValue {
  let client: Client

  public func validate(_ eoriNumber: String, cache: Bool? = nil, requestID: String? = nil)
    async throws -> Response<EORIValidation, EORIMeta>
  {
    try await client.call(
      "validateEoriNumber", path: "/v1/eori/validate",
      query: [("eori_number", eoriNumber), ("cache", cache.map(String.init))], requestID: requestID)
  }
}

public struct OtherRate: Codable, SensitiveValue {
  public let rate: Decimal
  public let type: String
}

/// Rates are decimal percentage points. For example, 21 means 21 percent.
public struct VATRates: Codable, SensitiveValue {
  public let countryCode: String
  public let countryName: String
  public let currency: String
  public let standardRate: Decimal
  public let otherRates: [OtherRate]
  public let updatedAt: Date
  enum CodingKeys: String, CodingKey {
    case countryCode = "country_code"
    case countryName = "country_name"
    case currency
    case standardRate = "standard_rate"
    case otherRates = "other_rates"
    case updatedAt = "updated_at"
  }
}

public struct RatesMeta: ResponseMetadata {
  public let requestID: String
  public let count: Int
  enum CodingKeys: String, CodingKey {
    case requestID = "request_id"
    case count
  }
}

public struct Rates: SensitiveValue {
  let client: Client
  public func list(requestID: String? = nil) async throws -> Response<[VATRates], RatesMeta> {
    try await client.call("listVatRates", path: "/v1/rates", requestID: requestID)
  }
  public func get(_ countryCode: String, requestID: String? = nil) async throws -> Response<
    VATRates, RequestMeta
  > {
    guard countryCode.utf8.count == 2,
      countryCode.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0) })
    else { throw AvatcadoError.invalidArgument }
    return try await client.call(
      "getVatRateByCountry", path: "/v1/rates/" + countryCode.uppercased(), requestID: requestID)
  }
}
