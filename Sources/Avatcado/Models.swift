import Foundation

/// Values containing customer information and credentials redact their default descriptions.
public protocol SensitiveValue: Sendable, CustomStringConvertible, CustomDebugStringConvertible {}
extension SensitiveValue {
  public var description: String { "\(Self.self)(redacted)" }
  public var debugDescription: String { description }
}

/// Metadata differs across registry calls, async jobs and webhook operations.
public protocol ResponseMetadata: Codable, SensitiveValue {
  var requestID: String { get }
}

public struct Response<Value: Sendable, Metadata: ResponseMetadata>: SensitiveValue {
  public let data: Value
  public let meta: Metadata
  public let status: Int
  public let rateLimit: RateLimit
}

struct Envelope<Value: Decodable, Metadata: ResponseMetadata>: Decodable {
  let data: Value
  let meta: Metadata
}

/// A required wire field that permits JSON null but cannot be omitted.
struct Nullable<Value: Codable & Sendable>: Codable, Sendable {
  let value: Value?
  init(from decoder: Decoder) throws {
    let single = try decoder.singleValueContainer()
    value = single.decodeNil() ? nil : try single.decode(Value.self)
  }

  func encode(to encoder: Encoder) throws {
    var single = encoder.singleValueContainer()
    try single.encode(value)
  }
}

public struct RequestMeta: ResponseMetadata {
  public let requestID: String
  enum CodingKeys: String, CodingKey { case requestID = "request_id" }
}

public struct Company: Codable, SensitiveValue {
  public let name: String
  public let address: String?
}

/// Unknown future values are preserved in `rawValue`.
public struct SourceStatus: Codable, SensitiveValue, RawRepresentable, Equatable {
  public let rawValue: String
  public init(rawValue: String) { self.rawValue = rawValue }
  public static let live = Self(rawValue: "live")
  public static let cached = Self(rawValue: "cached")
  public static let unavailable = Self(rawValue: "unavailable")
  public static let degraded = Self(rawValue: "degraded")
  public static let fallback = Self(rawValue: "fallback")
}

public struct VATValidation: Codable, SensitiveValue {
  public let valid: Bool
  public let vatNumber: String
  public let countryCode: String
  private let companyValue: Nullable<Company>
  public var company: Company? { companyValue.value }
  public let requestedAt: Date
  public let consultationNumber: String?

  enum CodingKeys: String, CodingKey {
    case valid
    case vatNumber = "vat_number"
    case countryCode = "country_code"
    case companyValue = "company"
    case requestedAt = "requested_at"
    case consultationNumber = "consultation_number"
  }
}

public struct VATMeta: ResponseMetadata {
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
    case source, cached, stale, mode
    case sourceStatus = "source_status"
    case cachedAt = "cached_at"
    case requestDurationMS = "request_duration_ms"
  }
}

enum InvalidWireValue: Error { case shape, date, tooLarge }

/// Creates fresh coders for the API's UTC timestamps, with and without fractional seconds.
public enum AvatcadoJSON {
  public static func decoder() -> JSONDecoder {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .custom { input in
      let value = try input.singleValueContainer().decode(String.self)
      guard let date = timestamp(value) else { throw InvalidWireValue.date }
      return date
    }
    return decoder
  }

  public static func encoder() -> JSONEncoder {
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .custom { date, output in
      var value = output.singleValueContainer()
      try value.encode(Date.ISO8601FormatStyle(includingFractionalSeconds: true).format(date))
    }
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    return encoder
  }

  static func timestamp(_ value: String) -> Date? {
    let style = Date.ISO8601FormatStyle(includingFractionalSeconds: value.contains("."))
    return try? style.parse(value)
  }
}
