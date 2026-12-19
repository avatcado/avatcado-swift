import Foundation

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

/// Contains a bearer key and customer identifiers. Never log the request or forward redirects.
public struct HTTPRequest: SensitiveValue {
  public let method: String
  public let url: URL
  public let headers: [String: String]
  public let body: Data?
  public let timeout: Duration
  let refusal = PendingRefusal()
}

// Per attempt, shared only between the delegate and the deadline task.
// A response that has not finished cannot authorize a write retry.
final class PendingRefusal: @unchecked Sendable {
  private let lock = NSLock()
  private var response: HTTPResponse?

  func received(_ head: HTTPURLResponse) {
    guard head.statusCode >= 300 else { return }
    let status = HTTPResponse(head: head, body: Data())
    lock.withLock { response = status }
  }

  var snapshot: HTTPResponse? { lock.withLock { response } }
}

public struct HTTPResponse: SensitiveValue {
  public let status: Int
  public let headers: [String: String]
  public let body: Data
  public init(status: Int, headers: [String: String] = [:], body: Data) {
    self.status = status
    self.headers = Dictionary(
      headers.map { ($0.key.lowercased(), $0.value) }, uniquingKeysWith: { _, _ in "" })
    self.body = body
  }

  fileprivate init(head: HTTPURLResponse, body: Data) {
    var headers = [String: String]()
    for (key, value) in head.allHeaderFields {
      if let key = key as? String, let value = value as? String { headers[key] = value }
    }
    self.init(status: head.statusCode, headers: headers, body: body)
  }
}

/// Perform one cancellable exchange. Return non-2xx HTTP responses for the client to classify.
public protocol HTTPTransport: Sendable {
  func send(_ request: HTTPRequest) async throws -> HTTPResponse
}

// URLSession invokes callbacks outside the caller's task. The lock protects every transfer
// until it is removed, with exactly one owner then responsible for resuming its continuation.
private final class ResponseDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
  private final class Transfer {
    let continuation: CheckedContinuation<HTTPResponse, any Error>
    let refusal: PendingRefusal
    var head: HTTPURLResponse?
    var body = Data()
    init(_ continuation: CheckedContinuation<HTTPResponse, any Error>, refusal: PendingRefusal) {
      self.continuation = continuation
      self.refusal = refusal
    }
  }

  private let lock = NSLock()
  private var transfers: [Int: Transfer] = [:]
  private let limit = 2 * 1024 * 1024

  func send(_ task: URLSessionDataTask, refusal: PendingRefusal) async throws -> HTTPResponse {
    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        let start = lock.withLock {
          guard !Task.isCancelled else { return false }
          transfers[task.taskIdentifier] = Transfer(continuation, refusal: refusal)
          return true
        }
        if start {
          task.resume()
        } else {
          continuation.resume(throwing: CancellationError())
        }
      }
    } onCancel: {
      self.fail(task, CancellationError())
      task.cancel()
    }
  }

  private func fail(_ task: URLSessionTask, _ error: any Error) {
    let transfer = lock.withLock { transfers.removeValue(forKey: task.taskIdentifier) }
    transfer?.continuation.resume(throwing: error)
  }

  func urlSession(
    _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
    completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
  ) {
    guard let head = response as? HTTPURLResponse else {
      fail(dataTask, InvalidWireValue.shape)
      completionHandler(.cancel)
      return
    }
    guard head.expectedContentLength <= limit else {
      fail(dataTask, InvalidWireValue.tooLarge)
      completionHandler(.cancel)
      return
    }
    lock.withLock {
      let transfer = transfers[dataTask.taskIdentifier]
      transfer?.head = head
      transfer?.refusal.received(head)
    }
    completionHandler(.allow)
  }

  func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
    let accepted = lock.withLock {
      guard let transfer = transfers[dataTask.taskIdentifier],
        data.count <= limit - transfer.body.count
      else { return false }
      transfer.body.append(data)
      return true
    }
    if !accepted {
      fail(dataTask, InvalidWireValue.tooLarge)
      dataTask.cancel()
    }
  }

  func urlSession(
    _ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?
  ) {
    guard let transfer = lock.withLock({ transfers.removeValue(forKey: task.taskIdentifier) })
    else { return }
    guard let head = transfer.head else {
      transfer.continuation.resume(throwing: error ?? InvalidWireValue.shape)
      return
    }
    if let error, (error as? URLError)?.code == .cancelled {
      transfer.continuation.resume(throwing: error)
      return
    }
    // Some Foundation backends report a clean EOF even if an identity body was cut short.
    // Encoded Content-Length refers to compressed bytes, not the delegate's decoded bytes.
    let encoding = head.value(forHTTPHeaderField: "Content-Encoding")?.lowercased()
    let identity = encoding == nil || encoding == "identity"
    let declared = head.value(forHTTPHeaderField: "Content-Length")
    let incomplete = identity && declared.map { Int($0) != transfer.body.count } == true
    if let error, !incomplete && head.statusCode < 300 {
      transfer.continuation.resume(throwing: error)
      return
    }
    // A truncated refusal still has a status. Its partial body cannot authorize a retry.
    transfer.continuation.resume(
      returning: HTTPResponse(
        head: head, body: error == nil && !incomplete ? transfer.body : Data()))
  }

  func urlSession(
    _ session: URLSession, task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
    completionHandler: @escaping @Sendable (URLRequest?) -> Void
  ) {
    completionHandler(nil)
  }
}

public final class URLSessionTransport: HTTPTransport {
  private let session: URLSession
  private let responses = ResponseDelegate()

  init(protocolClass: URLProtocol.Type) {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [protocolClass]
    session = URLSession(configuration: config, delegate: responses, delegateQueue: nil)
  }

  public init() {
    let config = URLSessionConfiguration.ephemeral
    config.urlCache = nil
    config.httpShouldSetCookies = false
    config.urlCredentialStorage = nil
    config.requestCachePolicy = .reloadIgnoringLocalCacheData
    #if os(macOS)
      config.connectionProxyDictionary = [:]
    #endif
    session = URLSession(configuration: config, delegate: responses, delegateQueue: nil)
  }

  deinit { session.invalidateAndCancel() }

  public func send(_ request: HTTPRequest) async throws -> HTTPResponse {
    var message = URLRequest(url: request.url)
    message.httpMethod = request.method
    message.httpBody = request.body
    message.allHTTPHeaderFields = request.headers
    message.timeoutInterval = request.timeout.timeInterval
    return try await responses.send(session.dataTask(with: message), refusal: request.refusal)
  }
}

extension Duration {
  var timeInterval: TimeInterval {
    Double(components.seconds) + Double(components.attoseconds) / 1e18
  }
}
