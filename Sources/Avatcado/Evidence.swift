import Foundation

// Keep wire-only checks internal. Public Codable permits persisting older callbacks.
protocol ResponseEvidence: Decodable, Sendable {
  associatedtype Meta: ResponseMetadata
  func valid(meta: Meta, submitted: Int?) -> Bool
}

func present(_ value: String) -> Bool { value.contains { !$0.isWhitespace } }

private func letters(_ value: String, count: Int) -> Bool {
  value.utf8.count == count
    && value.utf8.allSatisfy { (65...90).contains($0) || (97...122).contains($0) }
}

func validJob(_ value: String) -> Bool {
  value.utf8.count == 36 && UUID(uuidString: value) != nil
}

func provenance(
  _ source: String, _ status: SourceStatus, cached: Bool, stale: Bool,
  cachedAt: Date?, eori: Bool = false
) -> Bool {
  guard present(source), cached == (cachedAt != nil), cached || !stale else { return false }
  switch status {
  case .live: return !cached
  case .cached: return cached && !stale
  case .unavailable: return cached
  case .degraded: return !eori && cached
  case .fallback: return !eori && !cached
  default: return present(status.rawValue)
  }
}

extension VATValidation: ResponseEvidence {
  var complete: Bool { present(vatNumber) && letters(countryCode, count: 2) }
  func valid(meta: VATMeta, submitted: Int?) -> Bool {
    complete && meta.requestDurationMS >= 0 && (meta.mode == nil || meta.mode == "test")
      && provenance(
        meta.source, meta.sourceStatus, cached: meta.cached, stale: meta.stale,
        cachedAt: meta.cachedAt)
  }
}

extension EORIValidation: ResponseEvidence {
  func valid(meta: EORIMeta, submitted: Int?) -> Bool {
    present(eoriNumber) && letters(countryCode, count: 2)
      && meta.requestDurationMS >= 0 && (meta.mode == nil || meta.mode == "test")
      && provenance(
        meta.source, meta.sourceStatus, cached: meta.cached, stale: meta.stale,
        cachedAt: meta.cachedAt, eori: true)
  }
}

extension ItemError {
  func matches(_ number: String) -> Bool {
    present(code) && present(message) && (vatNumber == nil || vatNumber == number)
  }
}

extension BatchItem {
  func complete(historical: Bool) -> Bool {
    switch self {
    case .checked(let data, let meta):
      guard data.complete else { return false }
      guard let source = meta.source, let status = meta.sourceStatus,
        let cached = meta.cached, let stale = meta.stale
      else {
        return historical && (meta.source.map(present) ?? true)
          && !(meta.cached == false && (meta.cachedAt != nil || meta.stale == true))
      }
      return provenance(source, status, cached: cached, stale: stale, cachedAt: meta.cachedAt)
    case .failed(let error, let number):
      return error.matches(number)
    }
  }
}

extension VATBatch: ResponseEvidence {
  func valid(meta: BatchMeta, submitted: Int?) -> Bool {
    meta.requestDurationMS >= 0 && (meta.mode == nil || meta.mode == "test")
      && summary.total == submitted && results.allSatisfy { $0.complete(historical: false) }
  }
}

extension Submission: ResponseEvidence {
  func valid(meta: RequestMeta, submitted: Int?) -> Bool {
    validJob(requestID) && present(vatNumber) && status == "pending"
  }
}

extension BatchSubmission: ResponseEvidence {
  func valid(meta: RequestMeta, submitted: Int?) -> Bool {
    guard total == submitted, rejected.allSatisfy({ $0.error.matches($0.vatNumber) }) else {
      return false
    }
    if let batchID { return validJob(batchID) && status == "pending" }
    return status == "completed"
  }
}

extension VATRates: ResponseEvidence {
  fileprivate var complete: Bool {
    letters(countryCode, count: 2) && present(countryName) && letters(currency, count: 3)
  }
  func valid(meta: RequestMeta, submitted: Int?) -> Bool { complete }
}

extension Array: ResponseEvidence where Element == VATRates {
  func valid(meta: RatesMeta, submitted: Int?) -> Bool {
    count == meta.count && allSatisfy(\.complete)
  }
}

private func endpoint(_ url: String) -> Bool {
  guard let parts = URLComponents(string: url), parts.scheme == "https",
    let host = parts.host, present(host), parts.user == nil, parts.password == nil,
    parts.fragment == nil
  else { return false }
  return !url.contains(where: \.isWhitespace) && !url.contains("\\")
}

extension WebhookConfig: ResponseEvidence {
  func valid(meta: RequestMeta, submitted: Int?) -> Bool { endpoint(url) && present(signingSecret) }
}

extension DeletedWebhook: ResponseEvidence {
  func valid(meta: RequestMeta, submitted: Int?) -> Bool { deleted }
}

private func outcome(_ status: Int?, _ success: Bool) -> Bool {
  guard let status else { return !success }
  return (100...599).contains(status) && success == (200...299).contains(status)
}

extension WebhookAttempt: ResponseEvidence {
  func valid(meta: RequestMeta, submitted: Int?) -> Bool {
    durationMS >= 0 && outcome(statusCode, success)
  }
}

private protocol Delivery {
  var id: String { get }
  var eventType: String { get }
  var url: String { get }
  var success: Bool { get }
  var responseStatus: Int? { get }
  var durationMS: Int? { get }
  var attemptNumber: Int { get }
}
extension DeliverySummary: Delivery {}
extension WebhookDelivery: Delivery {}
extension Delivery {
  fileprivate var complete: Bool {
    validJob(id) && present(eventType) && endpoint(url) && attemptNumber > 0
      && (durationMS ?? 0) >= 0 && outcome(responseStatus, success)
  }
}

extension DeliveryPage: ResponseEvidence {
  func valid(meta: RequestMeta, submitted: Int?) -> Bool {
    (!hasMore || !deliveries.isEmpty) && deliveries.allSatisfy(\.complete)
  }
}

extension WebhookDelivery: ResponseEvidence {
  func valid(meta: RequestMeta, submitted: Int?) -> Bool { complete }
}
