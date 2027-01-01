import Foundation
import Testing

@testable import Avatcado

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

// The protocol supplies headers and an apparently complete rejection but
// never finishes the response. No request is sent to a listener.
private final class StalledProtocol: URLProtocol {
  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
  override func stopLoading() {}
  override func startLoading() {
    guard let url = request.url,
      let head = HTTPURLResponse(
        url: url, statusCode: request.httpMethod == "GET" ? 401 : 429, httpVersion: "HTTP/1.1",
        headerFields: [
          "Content-Type": "application/json", "Content-Length": "4096", "X-Request-ID": "refused",
          "Retry-After": "0",
        ])
    else { return }
    client?.urlProtocol(self, didReceive: head, cacheStoragePolicy: .notAllowed)
    client?.urlProtocol(self, didLoad: burst.body)
  }
}

// Only Darwin's URLProtocol declares this conformance.
#if !canImport(FoundationNetworking)
  extension StalledProtocol: @unchecked Sendable {}
#endif

@Test func stalledRefusalPreservesStatusWithoutAuthorizingRetry() async throws {
  let attempts = AsyncStream<Attempt>.makeStream()
  let client = try Avatcado(
    apiKey: syntheticKey, timeout: .milliseconds(300), maxRetries: 1,
    transport: URLSessionTransport(protocolClass: StalledProtocol.self),
    onAttempt: { attempts.continuation.yield($0) })
  do {
    _ = try await client.vat.validate("DE111111111")
    Issue.record("Expected a refusal")
  } catch let error as AvatcadoError {
    #expect(error.kind == .unauthorized)
    #expect(error.requestID == "refused")
    #expect(!error.retryable)
  }
  do {
    _ = try await client.vat.submit("DE111111111")
    Issue.record("Expected an incomplete refusal")
  } catch let error as AvatcadoError {
    #expect(error.kind == .rateLimited)
    #expect(error.code == "unknown_error")
    #expect(!error.retryable)
  }
  attempts.continuation.finish()
  var trace = [Attempt]()
  for await attempt in attempts.stream { trace.append(attempt) }
  #expect(trace.map(\.status) == [401, 429])
  #expect(trace.allSatisfy { !$0.willRetry })
}
