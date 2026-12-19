import Avatcado
import Foundation
import Testing

private let fixture: Fixture = {
  let file = Bundle.module.url(
    forResource: "contract-v1", withExtension: "json", subdirectory: "fixtures")!
  return try! JSONDecoder().decode(Fixture.self, from: Data(contentsOf: file))
}()

@Test func allOperations() {
  #expect(fixture.version == 1)
  #expect(fixture.cases.count == 53)
  #expect(Set(fixture.cases.map(\.id)).count == 53)
  #expect(Set(fixture.cases.map(\.operation)).count == 14)
  #expect(fixture.cases.flatMap { $0.callbacks ?? [] }.count == 5)
}

@Test(arguments: fixture.cases.map(\.id))
func apiContract(id: String) async throws {
  let sample = try #require(fixture.cases.first { $0.id == id })
  let client = try Avatcado(
    apiKey: syntheticKey,
    transport: Stub { request in
      let expected = sample.request
      #expect(request.url.absoluteString == "https://api.avatcado.com" + expected.path)
      #expect(request.method == expected.method)
      #expect(request.headers["authorization"] == "Bearer " + syntheticKey)
      #expect(request.headers["user-agent"]?.hasPrefix("avatcado-swift/") == true)
      for (key, value) in expected.headers { #expect(request.headers[key] == value) }
      if let body = expected.body {
        #expect(request.headers["content-type"] == "application/json")
        let raw = try #require(request.body)
        #expect(try JSONDecoder().decode([String: JSONValue].self, from: raw) == body)
      } else {
        #expect(request.body == nil)
      }
      return try HTTPResponse(
        status: sample.response.status, headers: sample.response.headers,
        body: JSONEncoder().encode(sample.response.body))
    })
  try await sample.verify(using: client)
  for callback in sample.callbacks ?? [] { try callback.verify(secret: fixture.webhookSecret) }
}
