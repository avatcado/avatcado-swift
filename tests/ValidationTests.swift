import Avatcado
import Foundation
import Testing

let syntheticKey = "avat_test_sdk_fixture"
let negativeBody = Data(
  """
  {"data":{"valid":false,"vat_number":"DE000000000","country_code":"DE","company":null,
  "requested_at":"2026-01-15T12:00:00.000Z","future_field":"new"},
  "meta":{"request_id":"trace","request_duration_ms":2,"mode":"test","source":"test",
  "source_status":"live","cached":false,"stale":false}}
  """.utf8)

@Test func completedNegative() async throws {
  let client = try Avatcado(
    apiKey: syntheticKey,
    transport: Stub { request in
      #expect(request.method == "GET")
      #expect(
        request.url.absoluteString == "https://api.avatcado.com/v1/validate?vat_number=DE000000000")
      #expect(request.headers["x-request-id"] == "trace")
      #expect(request.headers["authorization"] == "Bearer \(syntheticKey)")
      #expect(!String(reflecting: request).contains(syntheticKey))
      return HTTPResponse(status: 200, body: negativeBody)
    })
  let result = try await client.vat.validate("DE000000000", requestID: "trace")
  #expect(!result.data.valid)
  #expect(result.data.company == nil)
  #expect(result.data.consultationNumber == nil)
  #expect(result.meta.sourceStatus == .live)
  #expect(result.meta.requestDuration == .milliseconds(2))
  #expect(result.meta.requestID == "trace")
  #expect(!String(describing: result).contains("DE000000000"))
}

@Test func invalidAndUnavailable() async throws {
  for (status, code, kind) in [
    (422, "invalid_vat_format", AvatcadoError.Kind.invalidInput),
    (503, "upstream_unavailable", .unavailable),
  ] {
    let api = try Avatcado(
      apiKey: syntheticKey,
      transport: Stub { _ in
        HTTPResponse(
          status: status,
          body: Data(
            """
            {"error":{"code":"\(code)","message":"DE123"},"meta":{"request_id":"trace"}}
            """.utf8))
      })
    do {
      _ = try await api.vat.validate("DE123")
      Issue.record("Expected an error")
    } catch let error as AvatcadoError {
      #expect(error.kind == kind)
      #expect(error.code == code)
      #expect(error.status == status)
      #expect(error.requestID == "trace")
      #expect(!String(reflecting: error).contains("DE123"))
    }
  }
}

struct Stub: HTTPTransport {
  let exchange: @Sendable (HTTPRequest) async throws -> HTTPResponse
  func send(_ request: HTTPRequest) async throws -> HTTPResponse {
    try await exchange(request)
  }
}
