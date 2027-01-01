import Foundation

struct Client: SensitiveValue {
  let apiKey: String
  let origin: String
  let timeout: Duration
  let totalTimeout: Duration
  let maxRetries: Int
  let maxRetryDelay: Duration
  let transport: any HTTPTransport
  let onAttempt: @Sendable (Attempt) -> Void

  static func validOrigin(_ input: String) -> Bool {
    if input == "https://api.avatcado.com" { return true }
    let prefix = "http://127.0.0.1:"
    guard input.hasPrefix(prefix), let port = UInt16(input.dropFirst(prefix.count)), port > 0 else {
      return false
    }
    return input == prefix + String(port)
  }

  private static let unreserved = CharacterSet(
    charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")

  private func endpoint(path: String, query: [(String, String?)]) throws -> URL {
    let pairs = try query.compactMap { key, value -> String? in
      guard let value else { return nil }
      guard let escaped = value.addingPercentEncoding(withAllowedCharacters: Self.unreserved)
      else { throw AvatcadoError.invalidArgument }
      return key + "=" + escaped
    }
    let address = origin + path + (pairs.isEmpty ? "" : "?" + pairs.joined(separator: "&"))
    guard let url = URL(string: address) else { throw AvatcadoError.invalidArgument }
    return url
  }

  func call<T: ResponseEvidence>(
    _ operation: String, method: String = "GET", path: String, query: [(String, String?)] = [],
    body: Data? = nil, expected: Int = 200, submitted: Int? = nil, requestID: String?
  ) async throws -> Response<T, T.Meta> {
    try Task.checkCancellation()
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: totalTimeout)
    let id = requestID ?? UUID().uuidString.lowercased()
    guard (1...128).contains(id.utf8.count), id.utf8.allSatisfy({ (33...126).contains($0) })
    else { throw AvatcadoError.invalidArgument }
    let url = try endpoint(path: path, query: query)
    var headers = [
      "x-request-id": id, "authorization": "Bearer " + apiKey,
      "user-agent": "avatcado-swift/0.1.0", "accept": "application/json",
    ]
    if body != nil { headers["content-type"] = "application/json" }

    for attempt in 1...(maxRetries + 1) {
      try Task.checkCancellation()
      let start = clock.now
      let budget = min(timeout, start.duration(to: deadline))
      let read = method == "GET"
      let timedOut = AvatcadoError(.timeout, code: "timeout", requestID: id, retryable: read)
      guard budget > .zero else { throw timedOut }
      let request = HTTPRequest(
        method: method, url: url, headers: headers, body: body, timeout: budget)
      let failure: AvatcadoError
      do {
        let wire = try await exchange(request, until: start.advanced(by: budget))
        try Task.checkCancellation()
        let result: Response<T, T.Meta> = try decode(
          wire, expected: expected, id: id, read: read, submitted: submitted)
        try Task.checkCancellation()
        guard clock.now < start.advanced(by: budget) else { throw timedOut }
        onAttempt(
          Attempt(
            operation: operation, number: attempt, status: result.status, code: nil, requestID: id,
            elapsed: start.duration(to: clock.now), willRetry: false))
        return result
      } catch {
        try Task.checkCancellation()
        if error is CancellationError || (error as? URLError)?.code == .cancelled {
          throw CancellationError()
        }
        if let sdkError = error as? AvatcadoError {
          failure = sdkError
        } else if (error as? URLError)?.code == .timedOut || clock.now >= start.advanced(by: budget)
        {
          failure = timedOut
        } else if error is InvalidWireValue {
          failure = AvatcadoError(.invalidResponse, code: "invalid_response", requestID: id)
        } else {
          failure = AvatcadoError(.network, code: "network_error", requestID: id, retryable: read)
        }
      }
      let backoff =
        failure.rateLimit.retryAfter
        ?? .milliseconds(Int.random(in: 1...min(8000, 500 << (attempt - 1))))
      let retry =
        attempt <= maxRetries && failure.retryable && backoff <= maxRetryDelay
        && backoff < clock.now.duration(to: deadline)
      onAttempt(
        Attempt(
          operation: operation, number: attempt, status: failure.status, code: failure.code,
          requestID: id, elapsed: start.duration(to: clock.now), willRetry: retry))
      guard retry else { throw failure }
      try await Task.sleep(for: backoff)
    }
    throw InvalidWireValue.shape
  }

  private func exchange(_ request: HTTPRequest, until deadline: ContinuousClock.Instant)
    async throws -> HTTPResponse
  {
    try await withThrowingTaskGroup(of: HTTPResponse.self) { group in
      defer { group.cancelAll() }
      group.addTask { try await transport.send(request) }
      group.addTask {
        try await Task.sleep(until: deadline, clock: .continuous)
        if let status = request.refusal.snapshot { return status }
        throw URLError(.timedOut)
      }
      guard let response = try await group.next() else { throw CancellationError() }
      return response
    }
  }

  private func decode<T: ResponseEvidence>(
    _ response: HTTPResponse, expected: Int, id: String, read: Bool, submitted: Int?
  ) throws -> Response<T, T.Meta> {
    let limits = RateLimit(response.headers)
    let requestID = response.headers["x-request-id"].flatMap { present($0) ? $0 : nil } ?? id
    let decoder = AvatcadoJSON.decoder()
    let invalid = AvatcadoError(
      .invalidResponse, code: "invalid_response", status: response.status, requestID: requestID,
      rateLimit: limits)
    guard response.body.count <= 2 * 1024 * 1024 else { throw invalid }
    if response.status == expected {
      guard WireKeys.valid(response.body, as: .success),
        let value = try? decoder.decode(Envelope<T, T.Meta>.self, from: response.body),
        present(value.meta.requestID), value.data.valid(meta: value.meta, submitted: submitted)
      else { throw invalid }
      return Response(data: value.data, meta: value.meta, status: expected, rateLimit: limits)
    }
    guard (400...599).contains(response.status) else { throw invalid }
    let failure = Rejection.decode(response.body, using: decoder)
    let code = failure?.error.code ?? "unknown_error"
    let retry =
      (response.headers["retry-after"] == nil || limits.retryAfter != nil)
      && ((read && [502, 503, 504].contains(response.status))
        || (response.status == 429 && code == "burst_limit_exceeded"))
    let kind: AvatcadoError.Kind =
      switch response.status {
      case 400, 422: .invalidInput
      case 401: .unauthorized
      case 403: .forbidden
      case 404: .notFound
      case 429: .rateLimited
      case 500...599: .unavailable
      default: .other
      }
    throw AvatcadoError(
      kind, code: code, status: response.status, requestID: failure?.meta.requestID ?? requestID,
      validationID: failure?.meta.validationID, rateLimit: limits, info: failure?.error,
      retryable: retry)
  }
}
