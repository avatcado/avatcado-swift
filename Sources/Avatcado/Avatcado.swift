import Foundation

/// A reusable, concurrency-safe client for server-side Swift.
public struct Avatcado: SensitiveValue {
  private let client: Client
  public var vat: VAT { VAT(client: client) }
  public var eori: EORI { EORI(client: client) }
  public var rates: Rates { Rates(client: client) }
  public var webhooks: Webhooks { Webhooks(client: client) }

  /// The optional base URL accepts the Avatcado API or an explicit local test gateway.
  public init(
    apiKey: String,
    baseURL: String = "https://api.avatcado.com",
    timeout: Duration = .seconds(10),
    totalTimeout: Duration = .seconds(30),
    maxRetries: Int = 0,
    maxRetryDelay: Duration = .seconds(5),
    transport: any HTTPTransport = URLSessionTransport(),
    onAttempt: @escaping @Sendable (Attempt) -> Void = { _ in }
  ) throws {
    guard !apiKey.isEmpty, apiKey.utf8.count <= 4096,
      apiKey.utf8.allSatisfy({ (33...126).contains($0) }),
      Client.validOrigin(baseURL), timeout > .zero, totalTimeout > .zero, maxRetryDelay >= .zero,
      timeout <= .seconds(86400), totalTimeout <= .seconds(86400), (0...10).contains(maxRetries)
    else { throw AvatcadoError.invalidArgument }
    client = Client(
      apiKey: apiKey, origin: baseURL, timeout: timeout, totalTimeout: totalTimeout,
      maxRetries: maxRetries, maxRetryDelay: maxRetryDelay, transport: transport,
      onAttempt: onAttempt)
  }
}

/// VAT numbers and Australian GST registrations.
public struct VAT: SensitiveValue {
  let client: Client

  /// A valid response can have `valid == false`. Omit options to preserve server defaults.
  public func validate(
    _ vatNumber: String, requesterVatNumber: String? = nil, cache: Bool? = nil,
    fallback: Bool? = nil, requestID: String? = nil
  ) async throws -> Response<VATValidation, VATMeta> {
    try await client.call(
      "validateVatNumber", path: "/v1/validate",
      query: [
        ("vat_number", vatNumber), ("requester_vat_number", requesterVatNumber),
        ("cache", cache.map(String.init)), ("fallback", fallback.map(String.init)),
      ], requestID: requestID)
  }
}
