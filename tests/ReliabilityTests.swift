import Avatcado
import Foundation
import Testing

let burst = HTTPResponse(
  status: 429, headers: ["Retry-After": "1", "X-Burst-Limit": "20", "X-Burst-Remaining": "0"],
  body: Data(
    #"{"error":{"code":"burst_limit_exceeded","message":"wait"},"meta":{"request_id":"trace"}}"#
      .utf8))

@Test func callerCancellationStopsExchange() async throws {
  let events = AsyncStream<String>.makeStream()
  let client = try Avatcado(
    apiKey: syntheticKey,
    transport: Stub { _ in
      events.continuation.yield("started")
      defer { events.continuation.yield("cancelled") }
      try await Task.sleep(for: .seconds(3))
      return burst
    })
  let job = Task { try await client.vat.validate("DE111111111") }
  var iterator = events.stream.makeAsyncIterator()
  #expect(await iterator.next() == "started")
  job.cancel()
  await #expect(throws: CancellationError.self) { _ = try await job.value }
  #expect(await iterator.next() == "cancelled")
}

@Test func callerCancellationStopsRetryAfter() async throws {
  let attempts = AsyncStream<Attempt>.makeStream()
  let fake = MockTransport(burst)
  let client = try Avatcado(
    apiKey: syntheticKey, maxRetries: 1, transport: fake,
    onAttempt: { attempt in
      attempts.continuation.yield(attempt)
    })
  let job = Task { try await client.vat.validate("DE111111111") }
  var iterator = attempts.stream.makeAsyncIterator()
  let first = await iterator.next()
  #expect(first?.willRetry == true)
  #expect(!String(reflecting: first).contains("DE111111111"))
  try await Task.sleep(for: .milliseconds(50))
  job.cancel()
  await #expect(throws: CancellationError.self) { _ = try await job.value }
  try await Task.sleep(for: .milliseconds(1050))
  try await fake.assertSatisfied()
}

@Test func overallBudgetStopsWaiting() async throws {
  let fake = MockTransport(burst)
  let client = try Avatcado(
    apiKey: syntheticKey, totalTimeout: .milliseconds(150), maxRetries: 2, transport: fake)
  do {
    _ = try await client.vat.validate("DE111111111")
    Issue.record("Expected rate limiting")
  } catch let error as AvatcadoError {
    #expect(error.kind == .rateLimited)
    #expect(error.rateLimit.retryAfter == .seconds(1))
    #expect(error.rateLimit.burstLimit == 20)
    #expect(error.rateLimit.burstRemaining == 0)
  }
  try await fake.assertSatisfied()

  let slow = try Avatcado(
    apiKey: syntheticKey, timeout: .seconds(2), totalTimeout: .milliseconds(120),
    transport: Stub { _ in
      try await Task.sleep(for: .seconds(2))
      return burst
    })
  do {
    _ = try await slow.vat.validate("DE111111111")
    Issue.record("Expected timeout")
  } catch let failure as AvatcadoError {
    #expect(failure.kind == .timeout)
    #expect(failure.requestID != nil)
  }
}

@Test func safeReadsHaveOneTraceAndRetry() async throws {
  let attempts = AsyncStream<Attempt>.makeStream()
  let offline = MockTransport(
    MockTransport.failure(status: 503, code: "upstream_unavailable"),
    MockTransport.vat("DE000000000", valid: false))
  let sdk = try Avatcado(
    apiKey: syntheticKey, maxRetries: 1, transport: offline,
    onAttempt: { attempts.continuation.yield($0) })
  let result = try await sdk.vat.validate("DE000000000", requestID: "trace")
  #expect(!result.data.valid)
  attempts.continuation.finish()
  var trace = [Attempt]()
  for await attempt in attempts.stream { trace.append(attempt) }
  #expect(trace.map(\.requestID) == ["trace", "trace"])
  #expect(trace.map(\.willRetry) == [true, false])
  #expect(trace.map(\.number) == [1, 2])
  try await offline.assertSatisfied()
}

private actor Failing: HTTPTransport {
  var count = 0
  func send(_ request: HTTPRequest) async throws -> HTTPResponse {
    count += 1
    throw NSError(domain: syntheticKey, code: 503)
  }
}

@Test func structuredPreDispatchRefusalsCanRetryWrites() async throws {
  let first = HTTPResponse(status: 429, headers: ["retry-after": "0"], body: burst.body)
  let second = HTTPResponse(
    status: 202,
    body: Data(
      """
      {"data":{"request_id":"00000000-0000-4000-8000-000000000001","status":"pending","vat_number":"DE111111111"},
      "meta":{"request_id":"trace"}}
      """.utf8))
  let fake = MockTransport(first, second)
  let client = try Avatcado(apiKey: syntheticKey, maxRetries: 1, transport: fake)
  let result = try await client.vat.submit("DE111111111")
  #expect(result.data.requestID == "00000000-0000-4000-8000-000000000001")
  #expect(result.meta.requestID == "trace")
  try await fake.assertSatisfied()
}

@Test func uncertainWritesAreNeverRetried() async throws {
  let transport = Failing()
  let api = try Avatcado(apiKey: syntheticKey, maxRetries: 3, transport: transport)
  for action in 0..<4 {
    do {
      switch action {
      case 0: _ = try await api.vat.submit("DE111111111")
      case 1: _ = try await api.vat.submitBatch(["DE111111111"])
      case 2: _ = try await api.webhooks.test()
      default: _ = try await api.webhooks.replay("00000000-0000-4000-8000-000000000001")
      }
      Issue.record("Expected a network failure")
    } catch let error as AvatcadoError {
      #expect(error.kind == .network)
      #expect(!error.retryable)
      #expect(!error.localizedDescription.contains(syntheticKey))
      #expect(!String(reflecting: error).contains(syntheticKey))
    }
  }
  #expect(await transport.count == 4)
}

@Test func testTransportIsolatedAndStrict() async throws {
  let yes = MockTransport(
    responses: (0..<30).map { _ in MockTransport.vat("DE111111111", valid: true) })
  let no = MockTransport(
    responses: (0..<30).map { _ in MockTransport.vat("DE000000000", valid: false) })
  let valid = try Avatcado(apiKey: syntheticKey, transport: yes)
  let invalid = try Avatcado(apiKey: syntheticKey, transport: no)
  await #expect(throws: MockTransport.Mismatch.self) { try await yes.assertSatisfied() }
  try await withThrowingTaskGroup(of: Void.self) { group in
    for _ in 0..<30 {
      group.addTask {
        let good = try await valid.vat.validate("DE111111111")
        let bad = try await invalid.vat.validate("DE000000000")
        #expect(good.data.valid)
        #expect(!bad.data.valid)
      }
    }
    try await group.waitForAll()
  }
  try await yes.assertSatisfied()
  try await no.assertSatisfied()
  await #expect(throws: AvatcadoError.self) { _ = try await invalid.vat.validate("DE000000000") }
  await #expect(throws: MockTransport.Mismatch.self) { try await no.assertSatisfied() }
}

@Test func malformedResponsesNeverBecomeNegative() async throws {
  let valid = String(decoding: negativeBody, as: UTF8.self)
  for body in [
    "{}", "bad JSON", valid.replacingOccurrences(of: "false", with: "0"),
    valid.replacingOccurrences(of: "\"company\":null,", with: ""),
    valid.replacingOccurrences(of: "2026-01-15T12:00:00.000Z", with: "not a timestamp"),
  ] {
    let api = try Avatcado(
      apiKey: syntheticKey,
      transport: MockTransport(HTTPResponse(status: 200, body: Data(body.utf8))))
    do {
      _ = try await api.vat.validate("DE111111111", requestID: "trace")
      Issue.record("Expected a decode error")
    } catch let failure as AvatcadoError {
      #expect(failure.kind == .invalidResponse)
      #expect(failure.requestID == "trace")
    }
  }
}

@Test func invalidEndpointsAndIdentifiersNeverDispatch() async throws {
  let fake = MockTransport()
  for url in [
    "https://example.test", "http://api.avatcado.com", "http://127.0.0.1:0",
    "http://127.0.0.1:8/wrong",
  ] {
    #expect(throws: AvatcadoError.self) {
      _ = try Avatcado(apiKey: syntheticKey, baseURL: url, transport: fake)
    }
  }
  let api = try Avatcado(apiKey: syntheticKey, transport: fake)
  await #expect(throws: AvatcadoError.self) {
    _ = try await api.rates.get("FR", requestID: "trace\ninvalid")
  }
  await #expect(throws: AvatcadoError.self) { _ = try await api.rates.get("FR/../secret") }
  await #expect(throws: AvatcadoError.self) { _ = try await api.webhooks.listDeliveries(limit: 51) }
  await #expect(throws: AvatcadoError.self) { _ = try await api.webhooks.getDelivery("bad") }
  try await fake.assertSatisfied()
}

@Test func allFlagCombinationsSurviveTheWire() async throws {
  let options: [Bool?] = [nil, true, false]
  for cache in options {
    for fallback in options {
      let client = try Avatcado(
        apiKey: syntheticKey,
        transport: Stub { request in
          if let body = request.body {
            let args = try JSONDecoder().decode([String: JSONValue].self, from: body)
            #expect(args["cache"] == cache.map(JSONValue.bool))
            #expect(args["fallback"] == fallback.map(JSONValue.bool))
            #expect(args["requester_vat_number"] == .string("NL111111111B01"))
          } else {
            let items =
              URLComponents(url: request.url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let args = Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
            #expect(args["cache"] == cache.map(String.init))
            #expect(args["fallback"] == fallback.map(String.init))
            #expect(args["requester_vat_number"] == "NL111111111B01")
            #expect(args["vat_number"] == "DE +&=")
          }
          return burst
        })
      let requester = "NL111111111B01"
      _ = try? await client.vat.validate(
        "DE +&=", requesterVatNumber: requester, cache: cache, fallback: fallback)
      _ = try? await client.vat.validateBatch(
        ["DE111111111"], requesterVatNumber: requester, cache: cache, fallback: fallback)
      _ = try? await client.vat.submit(
        "DE111111111", requesterVatNumber: requester, cache: cache, fallback: fallback)
      _ = try? await client.vat.submitBatch(
        ["DE111111111"], requesterVatNumber: requester, cache: cache, fallback: fallback)
    }
  }
}

@Test func simultaneousClientsKeepTheirOwnCredentialsAndDecisions() async throws {
  let clients = try ["one", "two"].map { tenant in
    try Avatcado(
      apiKey: "synthetic-" + tenant,
      transport: Stub { request in
        await Task.yield()
        #expect(request.headers["authorization"] == "Bearer synthetic-" + tenant)
        #expect(request.headers["x-request-id"]?.hasPrefix(tenant + "-") == true)
        return MockTransport.vat("DE111111111", valid: tenant == "one")
      })
  }
  try await withThrowingTaskGroup(of: Void.self) { jobs in
    for index in 0..<24 {
      let first = index.isMultiple(of: 2)
      let client = clients[first ? 0 : 1]
      jobs.addTask {
        let id = (first ? "one-" : "two-") + String(index)
        let answer = try await client.vat.validate("DE111111111", requestID: id)
        #expect(answer.data.valid == first)
      }
    }
    try await jobs.waitForAll()
  }
}
