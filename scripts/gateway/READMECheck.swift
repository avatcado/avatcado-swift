import Avatcado
import Foundation

@main
struct READMECheck {
  static func main() async {
    do {
      try await offlineDemo()
      let mock = MockTransport(
        MockTransport.vat("DE111111111", valid: true),
        MockTransport.vat("DE000000000", valid: false),
        MockTransport.failure(status: 422, code: "invalid_vat_format"),
        MockTransport.failure(status: 503, code: "upstream_unavailable"))
      let api = try Avatcado(apiKey: "avat_test_sdk_fixture", transport: mock)
      for (input, expected) in [
        ("DE111111111", "Verified"), ("DE000000000", "Negative"),
        ("DE123", "Correct the format"), ("DE999999999", "Try later"),
      ] {
        guard try await checkCustomer(input, using: api) == expected else { exit(1) }
      }
      try await mock.assertSatisfied()
      let body = try Data(contentsOf: URL(fileURLWithPath: "body.json"))
      let headers = try JSONDecoder().decode(
        [String: String].self, from: Data(contentsOf: URL(fileURLWithPath: "headers.json")))
      let secret = try String(contentsOfFile: "secret.txt", encoding: .utf8)
      let clock = Date(timeIntervalSince1970: 1_768_478_400)
      let event = try receive(body: body, headers: headers, secret: secret, now: clock)
      guard case .validationCompleted(let result, let meta, _) = event, result.valid,
        !meta.requestID.isEmpty
      else { exit(1) }
      do {
        _ = try receive(body: body + Data([32]), headers: headers, secret: secret, now: clock)
        exit(1)
      } catch let failure as AvatcadoError where failure.kind == .invalidWebhook {}
      print("Swift README checks passed")
    } catch { exit(1) }
  }
}
