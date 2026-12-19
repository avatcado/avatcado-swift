import Foundation

public struct RateLimit: Sendable, Equatable {
  public let limit: Int?
  public let remaining: Int?
  public let reset: Date?
  public let burstLimit: Int?
  public let burstRemaining: Int?
  public let retryAfter: Duration?

  init(_ headers: [String: String] = [:]) {
    func count(_ name: String) -> Int? {
      guard let value = headers[name], value.utf8.allSatisfy({ (48...57).contains($0) }),
        let number = Int(value)
      else { return nil }
      return number
    }
    limit = count("x-ratelimit-limit")
    remaining = count("x-ratelimit-remaining")
    reset = headers["x-ratelimit-reset"].flatMap(AvatcadoJSON.timestamp)
    burstLimit = count("x-burst-limit")
    burstRemaining = count("x-burst-remaining")
    retryAfter = headers["retry-after"].flatMap(Self.delay)
  }

  private static func delay(_ header: String) -> Duration? {
    if header.utf8.allSatisfy({ (48...57).contains($0) }), let n = Int(header) {
      return .seconds(n)
    }
    let format = DateFormatter()
    format.locale = Locale(identifier: "en_US_POSIX")
    format.timeZone = TimeZone(secondsFromGMT: 0)
    format.dateFormat = "EEE',' dd MMM yyyy HH':'mm':'ss 'GMT'"
    guard let date = format.date(from: header), format.string(from: date) == header else {
      return nil
    }
    return .seconds(max(0, date.timeIntervalSinceNow))
  }
}

public struct FieldIssue: Codable, SensitiveValue {
  public let field: String
  public let message: String
}

/// Treat messages, identifiers and URLs as sensitive, untrusted input.
public struct ErrorInfo: Codable, SensitiveValue {
  public let code: String
  public let message: String
  public let docsURL: String?
  public let vatNumber: String?
  public let requesterVatNumber: String?
  public let eoriNumber: String?
  public let details: [FieldIssue]?
  public let plan: String?
  public let limit: Int?
  public let resetsAt: Date?
  public let upgradeURL: String?

  enum CodingKeys: String, CodingKey {
    case code, message, details, plan, limit
    case docsURL = "docs_url"
    case vatNumber = "vat_number"
    case requesterVatNumber = "requester_vat_number"
    case eoriNumber = "eori_number"
    case resetsAt = "resets_at"
    case upgradeURL = "upgrade_url"
  }
}

struct Rejection: Decodable {
  struct Meta: Decodable {
    let requestID: String
    let validationID: String?
    enum CodingKeys: String, CodingKey {
      case requestID = "request_id"
      case validationID = "validation_id"
    }
  }
  let error: ErrorInfo
  let meta: Meta

  static func decode(_ body: Data, using decoder: JSONDecoder) -> Self? {
    guard WireKeys.valid(body, as: .rejection),
      let raw = try? decoder.decode(Self.self, from: body),
      present(raw.meta.requestID), present(raw.error.message)
    else { return nil }
    let issue = raw.error
    let valid =
      issue.code.utf8.count <= 80 && (97...122).contains(issue.code.utf8.first ?? 0)
      && issue.code.utf8.allSatisfy {
        (97...122).contains($0) || (48...57).contains($0) || $0 == 95
      }
      && !["avat_", "vtly_", "whsec_"].contains(where: issue.code.hasPrefix)
    let code = valid ? issue.code : "unknown_error"
    let billing = issue.upgradeURL.flatMap { value in
      ["https://www.avatcado.com/dashboard/billing", "https://avatcado.com/dashboard/billing"]
        .contains(value) ? value : nil
    }
    let docs = issue.docsURL == "https://docs.avatcado.com/errors/" + code ? issue.docsURL : nil
    let info = ErrorInfo(
      code: code, message: issue.message, docsURL: docs, vatNumber: issue.vatNumber,
      requesterVatNumber: issue.requesterVatNumber, eoriNumber: issue.eoriNumber,
      details: issue.details, plan: issue.plan, limit: issue.limit, resetsAt: issue.resetsAt,
      upgradeURL: billing)
    return Self(error: info, meta: raw.meta)
  }
}

/// Client and HTTP failures. Cancellation propagates separately as `CancellationError`.
public struct AvatcadoError: Error, SensitiveValue, LocalizedError {
  public enum Kind: String, Sendable {
    case invalidArgument, invalidInput, unauthorized, forbidden, notFound, rateLimited
    case unavailable, network, timeout, invalidResponse, invalidWebhook, other
  }
  public let kind: Kind
  public let code: String
  public let status: Int
  public let requestID: String?
  public let validationID: String?
  public let rateLimit: RateLimit
  public let info: ErrorInfo?
  public let retryable: Bool
  public var errorDescription: String? { "Avatcado \(kind.rawValue) (status \(status))" }

  init(
    _ kind: Kind, code: String, status: Int = 0, requestID: String? = nil,
    validationID: String? = nil,
    rateLimit: RateLimit = RateLimit(), info: ErrorInfo? = nil, retryable: Bool = false
  ) {
    self.kind = kind
    self.code = code
    self.status = status
    self.requestID = requestID
    self.validationID = validationID
    self.rateLimit = rateLimit
    self.info = info
    self.retryable = retryable
  }
  static let invalidArgument = AvatcadoError(.invalidArgument, code: "invalid_argument")
  static let invalidWebhook = AvatcadoError(.invalidWebhook, code: "invalid_webhook")
}

public struct Attempt: SensitiveValue {
  public let operation: String
  public let number: Int
  public let status: Int
  public let code: String?
  public let requestID: String
  public let elapsed: Duration
  public let willRetry: Bool
}
