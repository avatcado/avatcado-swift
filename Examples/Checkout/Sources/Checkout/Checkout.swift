import Avatcado
import Foundation

/// A server-side verification step. Your application owns the tax decision.
@main
struct Checkout {
  enum Review: String {
    case verified, negative, editNumber, reviewSource, tryLater, contactSupport
  }

  static func review(_ number: String, with api: Avatcado) async throws -> Review {
    do {
      let result = try await api.vat.validate(number)
      guard !result.meta.stale, [SourceStatus.live, .cached].contains(result.meta.sourceStatus)
      else { return .reviewSource }
      return result.data.valid ? .verified : .negative
    } catch let error as AvatcadoError {
      switch error.kind {
      case .invalidInput: return .editNumber
      case .unavailable, .network, .timeout, .rateLimited: return .tryLater
      default: return .contactSupport
      }
    }
  }

  static func main() async {
    do {
      switch Array(CommandLine.arguments.dropFirst()) {
      case []:
        let fake = MockTransport(
          MockTransport.vat("DE111111111", valid: true),
          MockTransport.vat("DE000000000", valid: false),
          MockTransport.failure(status: 422, code: "invalid_vat_format"),
          MockTransport.failure(status: 503, code: "upstream_unavailable"))
        let client = try Avatcado(apiKey: "avat_test_sdk_fixture", transport: fake)
        for number in ["DE111111111", "DE000000000", "DE123", "DE999999999"] {
          print(try await review(number, with: client).rawValue)
        }
        try await fake.assertSatisfied()
      case ["--test"]:
        guard let key = ProcessInfo.processInfo.environment["AVATCADO_TEST_KEY"],
          key.hasPrefix("avat_test_")
        else {
          print("Set AVATCADO_TEST_KEY to a test key on the server.")
          exit(2)
        }
        let client = try Avatcado(apiKey: key)
        print(try await review("DE111111111", with: client).rawValue)
      default:
        print("Usage: Checkout [--test]")
        exit(2)
      }
    } catch {
      print("Unable to complete checkout review.")
      exit(1)
    }
  }
}
