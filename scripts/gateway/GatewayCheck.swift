import Avatcado
import Foundation

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

/// Separate, installed-package test executable. The broker and key are always synthetic.
@main
struct GatewayCheck {
  private static let key = "avat_test_sdk_fixture"

  static func main() async {
    do {
      let url = try required(ProcessInfo.processInfo.environment["AVATCADO_BASE_URL"])
      let prefix = "http://127.0.0.1:"
      let port = try required(UInt16(url.dropFirst(prefix.count)))
      try ensure(port > 0 && url == prefix + String(port))
      let fixture = try JSONDecoder().decode(
        Fixture.self, from: Data(contentsOf: URL(fileURLWithPath: "contract.json")))
      try ensure(
        fixture.version == 1 && fixture.cases.count == 53
          && Set(fixture.cases.map(\.id)).count == 53)
      try await withThrowingTaskGroup(of: Void.self) { group in
        for sample in fixture.cases {
          group.addTask {
            // Each URLSession has its own connection pool. The broker waits for all 53 operations.
            let api = try Avatcado(
              apiKey: key, baseURL: url, timeout: .seconds(300), totalTimeout: .seconds(300))
            try await sample.verify(using: api)
          }
        }
        try await group.waitForAll()
      }
      let expected = fixture.cases.flatMap { $0.callbacks ?? [] }
      let callbacks = try await events(from: url)
      try ensure(callbacks.count == 5 && expected == callbacks)
      for event in callbacks { try event.verify(secret: fixture.webhookSecret) }
      print("Swift gateway checks passed")
    } catch {
      FileHandle.standardError.write(Data("Swift gateway checks failed\n".utf8))
      exit(1)
    }
  }

  private final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(
      _ session: URLSession, task: URLSessionTask,
      willPerformHTTPRedirection response: HTTPURLResponse,
      newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
      completionHandler(nil)
    }
  }

  private static func events(from url: String) async throws -> [Callback] {
    let config = URLSessionConfiguration.ephemeral
    config.urlCache = nil
    config.urlCredentialStorage = nil
    config.httpShouldSetCookies = false
    #if os(macOS)
      config.connectionProxyDictionary = [:]
    #endif
    let session = URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
    defer { session.invalidateAndCancel() }
    var request = URLRequest(url: try required(URL(string: url + "/__sdk/callbacks")))
    request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
    let (body, response) = try await session.data(for: request)
    try ensure((response as? HTTPURLResponse)?.statusCode == 200)
    return try JSONDecoder().decode([Callback].self, from: body)
  }
}
