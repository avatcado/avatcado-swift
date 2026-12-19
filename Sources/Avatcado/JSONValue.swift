import Foundation

/// JSON retained from historical deliveries and future event types.
public enum JSONValue: Codable, SensitiveValue, Equatable {
  case null
  case bool(Bool)
  case string(String)
  case number(Decimal)
  case array([JSONValue])
  case object([String: JSONValue])

  public var stringValue: String? {
    guard case .string(let value) = self else { return nil }
    return value
  }

  public var boolValue: Bool? {
    guard case .bool(let value) = self else { return nil }
    return value
  }

  public init(from decoder: Decoder) throws {
    let input = try decoder.singleValueContainer()
    if input.decodeNil() {
      self = .null
    } else if let value = try? input.decode(Bool.self) {
      self = .bool(value)
    } else if let value = try? input.decode(String.self) {
      self = .string(value)
    } else if let value = try? input.decode(Decimal.self) {
      self = .number(value)
    } else if let value = try? input.decode([JSONValue].self) {
      self = .array(value)
    } else {
      self = .object(try input.decode([String: JSONValue].self))
    }
  }

  public func encode(to encoder: Encoder) throws {
    var single = encoder.singleValueContainer()
    switch self {
    case .null: try single.encodeNil()
    case .bool(let value): try single.encode(value)
    case .string(let value): try single.encode(value)
    case .number(let value): try single.encode(value)
    case .array(let value): try single.encode(value)
    case .object(let value): try single.encode(value)
    }
  }
}
