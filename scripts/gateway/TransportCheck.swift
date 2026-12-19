import Avatcado
import Foundation

@main
struct TransportCheck {
  static func main() async {
    do {
      guard let url = ProcessInfo.processInfo.environment["AVATCADO_BASE_URL"],
        url.hasPrefix("http://127.0.0.1:")
      else { exit(1) }
      let api = try Avatcado(apiKey: "avat_test_sdk_fixture", baseURL: url, maxRetries: 1)
      let pending = Task { try await api.vat.validate("DE111111111", requestID: "cancel") }
      try await Task.sleep(for: .milliseconds(500))
      pending.cancel()
      do {
        _ = try await pending.value
        exit(1)
      } catch is CancellationError {}
      do {
        _ = try await api.vat.validate("DE111111111", requestID: "redirect")
        exit(1)
      } catch let error as AvatcadoError where error.kind == .invalidResponse {}
      for (trace, kind) in [
        ("truncated", AvatcadoError.Kind.unauthorized), ("truncated-burst", .rateLimited),
        ("truncated-success", .invalidResponse), ("repeated", .rateLimited),
        ("oversize", .invalidResponse),
      ] {
        do {
          if trace == "truncated-success" {
            _ = try await api.vat.submit("DE111111111", requestID: trace)
          } else {
            _ = try await api.vat.validate("DE111111111", requestID: trace)
          }
          exit(1)
        } catch let error as AvatcadoError {
          // Some Foundation backends surface a connection loss before handing us a response.
          if trace == "truncated-success" && error.kind == .network && !error.retryable { continue }
          guard error.kind == kind, !error.retryable else { exit(1) }
          if trace == "truncated-burst" {
            guard error.status == 429, error.info == nil else { exit(1) }
          }
          if trace == "truncated" {
            guard error.status == 401, error.info == nil else { exit(1) }
          }
        }
      }
      print("Swift transport checks passed")
    } catch {
      exit(1)
    }
  }
}
