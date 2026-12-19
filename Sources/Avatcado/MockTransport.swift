import Foundation

/// A FIFO transport that retains no requests. Use one instance per test.
public actor MockTransport: HTTPTransport {
  public struct Mismatch: Error, Sendable {
    public let expected: Int
    public let observed: Int
  }
  private let replies: [HTTPResponse]
  public private(set) var callCount = 0

  public init(_ responses: HTTPResponse...) { replies = responses }
  public init(responses: [HTTPResponse]) { replies = responses }

  public func send(_ request: HTTPRequest) async throws -> HTTPResponse {
    try Task.checkCancellation()
    callCount += 1
    guard callCount <= replies.count else {
      throw Mismatch(expected: replies.count, observed: callCount)
    }
    return replies[callCount - 1]
  }

  /// Check for both unused responses and unexpected calls after awaiting every operation.
  public func assertSatisfied() throws {
    guard callCount == replies.count else {
      throw Mismatch(expected: replies.count, observed: callCount)
    }
  }

  public static func vat(_ number: String, valid: Bool, countryCode: String? = nil) -> HTTPResponse
  {
    reply(
      200,
      [
        "data": .object([
          "valid": .bool(valid), "vat_number": .string(number),
          "country_code": .string(countryCode ?? String(number.prefix(2))),
          "company": .null, "requested_at": .string("2026-01-15T12:00:00.000Z"),
        ]),
        "meta": .object([
          "request_id": .string("offline-check"), "request_duration_ms": .number(0),
          "source": .string("test"), "mode": .string("test"), "source_status": .string("live"),
          "cached": .bool(false), "stale": .bool(false),
        ]),
      ])
  }

  public static func failure(status: Int, code: String) -> HTTPResponse {
    reply(
      status,
      [
        "error": .object(["code": .string(code), "message": .string("Offline test")]),
        "meta": .object(["request_id": .string("offline-error")]),
      ])
  }

  private static func reply(_ status: Int, _ body: [String: JSONValue]) -> HTTPResponse {
    guard let data = try? AvatcadoJSON.encoder().encode(body) else {
      preconditionFailure("Invalid offline response")
    }
    return HTTPResponse(status: status, body: data)
  }
}
