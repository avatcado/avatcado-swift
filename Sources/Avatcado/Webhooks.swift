import Foundation

/// Protect the signing secret in a server-side secret store.
public struct WebhookConfig: Codable, SensitiveValue {
  public let url: String
  public let signingSecret: String
  public let enabled: Bool
  public let createdAt: Date
  enum CodingKeys: String, CodingKey {
    case url
    case signingSecret = "signing_secret"
    case enabled
    case createdAt = "created_at"
  }
}

public struct DeletedWebhook: Codable, SensitiveValue {
  public let deleted: Bool
}

/// Check success even if the API returned HTTP 200.
public struct WebhookAttempt: Codable, SensitiveValue {
  public let success: Bool
  private let statusCodeValue: Nullable<Int>
  public var statusCode: Int? { statusCodeValue.value }
  public let durationMS: Int
  public var duration: Duration { .milliseconds(durationMS) }
  enum CodingKeys: String, CodingKey {
    case success
    case statusCodeValue = "status_code"
    case durationMS = "duration_ms"
  }
}

public enum DeliveryStatus: String, Sendable, Codable {
  case success, failed
}

public struct DeliverySummary: Codable, SensitiveValue {
  public let id: String
  public let eventType: String
  public let url: String
  public let success: Bool
  private let responseStatusValue: Nullable<Int>
  public var responseStatus: Int? { responseStatusValue.value }
  private let durationMSValue: Nullable<Int>
  public var durationMS: Int? { durationMSValue.value }
  public let attemptNumber: Int
  public let createdAt: Date
  public var duration: Duration? { durationMS.map { .milliseconds($0) } }
  enum CodingKeys: String, CodingKey {
    case id
    case eventType = "event_type"
    case url
    case success
    case responseStatusValue = "response_status"
    case durationMSValue = "duration_ms"
    case attemptNumber = "attempt_number"
    case createdAt = "created_at"
  }
}

public struct DeliveryPage: Codable, SensitiveValue {
  public let deliveries: [DeliverySummary]
  public let hasMore: Bool
  public var nextCursor: String? { hasMore ? deliveries.last?.id : nil }
  enum CodingKeys: String, CodingKey {
    case deliveries
    case hasMore = "has_more"
  }
}

/// Historical payloads can contain customer data. Verify incoming events using their original bytes.
public struct WebhookDelivery: Codable, SensitiveValue {
  public let id: String
  public let eventType: String
  public let url: String
  public let success: Bool
  private let responseStatusValue: Nullable<Int>
  public var responseStatus: Int? { responseStatusValue.value }
  private let durationMSValue: Nullable<Int>
  public var durationMS: Int? { durationMSValue.value }
  public let attemptNumber: Int
  public let createdAt: Date
  public let requestPayload: [String: JSONValue]
  public let requestHeaders: [String: String]
  private let responseBodyValue: Nullable<String>
  public var responseBody: String? { responseBodyValue.value }
  public var duration: Duration? { durationMS.map { .milliseconds($0) } }
  enum CodingKeys: String, CodingKey {
    case id
    case eventType = "event_type"
    case url
    case success
    case responseStatusValue = "response_status"
    case durationMSValue = "duration_ms"
    case attemptNumber = "attempt_number"
    case createdAt = "created_at"
    case requestPayload = "request_payload"
    case requestHeaders = "request_headers"
    case responseBodyValue = "response_body"
  }
}

/// Settings are account-wide. Test and replay requests can contact a real receiver.
public struct Webhooks: SensitiveValue {
  let client: Client
  public func getConfig(requestID: String? = nil) async throws -> Response<
    WebhookConfig, RequestMeta
  > {
    try await client.call("getWebhookConfig", path: "/v1/webhooks/config", requestID: requestID)
  }

  /// The API defaults to enabled when this option is omitted, including on updates.
  public func putConfig(url: String, enabled: Bool? = nil, requestID: String? = nil) async throws
    -> Response<WebhookConfig, RequestMeta>
  {
    struct Config: Encodable {
      let url: String
      let enabled: Bool?
    }
    let payload = try AvatcadoJSON.encoder().encode(Config(url: url, enabled: enabled))
    return try await client.call(
      "putWebhookConfig", method: "PUT", path: "/v1/webhooks/config", body: payload,
      requestID: requestID)
  }

  public func deleteConfig(requestID: String? = nil) async throws -> Response<
    DeletedWebhook, RequestMeta
  > {
    try await client.call(
      "deleteWebhookConfig", method: "DELETE", path: "/v1/webhooks/config", requestID: requestID)
  }

  public func test(requestID: String? = nil) async throws -> Response<WebhookAttempt, RequestMeta> {
    try await client.call(
      "testWebhook", method: "POST", path: "/v1/webhooks/test", requestID: requestID)
  }

  /// Omit the limit for the server default of 20. Keep the same status when paging.
  public func listDeliveries(
    limit: Int? = nil, cursor: String? = nil, status: DeliveryStatus? = nil,
    requestID: String? = nil
  ) async throws -> Response<DeliveryPage, RequestMeta> {
    if let limit, !(1...50).contains(limit) { throw AvatcadoError.invalidArgument }
    if let cursor { try checkID(cursor) }
    return try await client.call(
      "listWebhookDeliveries", path: "/v1/webhooks/deliveries",
      query: [("limit", limit.map(String.init)), ("cursor", cursor), ("status", status?.rawValue)],
      requestID: requestID)
  }

  public func getDelivery(_ id: String, requestID: String? = nil) async throws -> Response<
    WebhookDelivery, RequestMeta
  > {
    try checkID(id)
    return try await client.call(
      "getWebhookDelivery", path: "/v1/webhooks/deliveries/" + id, requestID: requestID)
  }

  public func replay(_ id: String, requestID: String? = nil) async throws -> Response<
    WebhookAttempt, RequestMeta
  > {
    try checkID(id)
    return try await client.call(
      "replayWebhookDelivery", method: "POST", path: "/v1/webhooks/deliveries/" + id + "/replay",
      requestID: requestID)
  }

  private func checkID(_ id: String) throws {
    guard UUID(uuidString: id)?.uuidString.lowercased() == id.lowercased() else {
      throw AvatcadoError.invalidArgument
    }
  }
}
