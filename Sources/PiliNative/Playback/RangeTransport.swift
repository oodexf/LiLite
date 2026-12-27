import Foundation

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

struct RangeHTTPStatus: LocalizedError {
  let code: Int
  var isRateLimit: Bool { code == 412 || code == 429 }
  var errorDescription: String? { "媒体服务器返回 HTTP \(code)" }
}

/// Shared by DASH indexes and fragments. Validate HTTP headers before accepting any body data.
final class RangeTransport: CertificateSessionDelegate, URLSessionDataDelegate, @unchecked Sendable {
  struct Response { let data: Data, total: Int64, mimeType: String? }
  private final class Transfer {
    let acceptsShortResource: Bool
    var multipart = false
    let limit: Int, request: String, continuation: CheckedContinuation<Response, Error>
    var bytes = Data(), range: MediaRange?, mimeType: String?
    init(
      _ limit: Int, _ request: String, _ acceptsShortResource: Bool,
      _ continuation: CheckedContinuation<Response, Error>
    ) {
      self.acceptsShortResource = acceptsShortResource
      self.limit = limit
      self.request = request
      self.continuation = continuation
    }
  }
  private final class CancelLink: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private weak var task: URLSessionTask?
    func start(_ t: URLSessionTask) {
      lock.lock()
      task = t
      let cancel = cancelled
      lock.unlock()
      t.resume()
      if cancel { t.cancel() }
    }
    func cancel() {
      lock.lock()
      cancelled = true
      let t = task
      lock.unlock()
      t?.cancel()
    }
  }
  private var session: URLSession!
  private let lock = NSLock()
  private var tasks: [Int: Transfer] = [:]
  // Playback transports are scoped to one item. Other clients can probe unrelated resources.
  private let stopOnRateLimit: Bool
  private var limitStatus: RangeHTTPStatus?
  var rateLimit: RangeHTTPStatus? { lock.withLock { limitStatus } }
  init(stopOnRateLimit: Bool = false, connections: Int? = nil) {
    self.stopOnRateLimit = stopOnRateLimit
    super.init()
    let c = URLSessionConfiguration.ephemeral
    if let connections { c.httpMaximumConnectionsPerHost = connections }
    c.urlCache = nil
    c.timeoutIntervalForRequest = 20
    c.urlCredentialStorage = nil
    c.httpCookieStorage = nil
    c.httpShouldSetCookies = false
    let q = OperationQueue()
    q.maxConcurrentOperationCount = 1
    session = URLSession(configuration: c, delegate: self, delegateQueue: q)
  }
  // Delegate callbacks run on a serial queue. The lock protects registration and removal
  // relative to callers, while only the delegate queue mutates individual transfer buffers.
  private func transfer(_ id: Int, remove: Bool = false) -> Transfer? {
    lock.lock()
    defer { lock.unlock() }
    return remove ? tasks.removeValue(forKey: id) : tasks[id]
  }
  func read(_ r: URLRequest, limit: Int, acceptsShortResource: Bool = false) async throws -> Data {
    try await response(r, limit: limit, acceptsShortResource: acceptsShortResource).data
  }
  func response(_ r: URLRequest, limit: Int, acceptsShortResource: Bool = false) async throws -> Response {
    guard limit > 0, limit <= 48 * 1024 * 1024, let request = r.value(forHTTPHeaderField: "Range")
    else { throw URLError(.badURL) }
    if let rateLimit { throw rateLimit }
    let owner = CancelLink()
    return try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { cont in
        let task = session.dataTask(with: r)
        lock.lock()
        tasks[task.taskIdentifier] = Transfer(limit, request, acceptsShortResource, cont)
        lock.unlock()
        owner.start(task)
      }
    } onCancel: {
      owner.cancel()
    }
  }
  /// Several ranges in one request. The body stays raw for the caller to split; only a 206 that
  /// carries no single Content-Range and fits `limit` is accepted, so a full-file 200 never streams.
  func multipart(_ r: URLRequest, limit: Int) async throws -> Data {
    guard limit > 0, limit <= 8 * 1024 * 1024, let request = r.value(forHTTPHeaderField: "Range"),
      request.contains(",")
    else { throw URLError(.badURL) }
    if let rateLimit { throw rateLimit }
    let owner = CancelLink()
    return try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { cont in
        let task = session.dataTask(with: r)
        let t = Transfer(limit, request, false, cont)
        t.multipart = true
        lock.lock()
        tasks[task.taskIdentifier] = t
        lock.unlock()
        owner.start(task)
      }
    } onCancel: {
      owner.cancel()
    }.data
  }
  func close() { session.invalidateAndCancel() }
  func urlSession(
    _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
  ) {
    let id = dataTask.taskIdentifier
    guard let t = transfer(id) else {
      completionHandler(.cancel)
      return
    }
    if let h = response as? HTTPURLResponse, h.statusCode != 206 {
      let status = RangeHTTPStatus(code: h.statusCode)
      if stopOnRateLimit && status.isRateLimit { lock.withLock { limitStatus = status } }
      transfer(id, remove: true)?.continuation.resume(throwing: status)
      completionHandler(.cancel)
      return
    }
    if t.multipart {
      guard let h = response as? HTTPURLResponse, h.value(forHTTPHeaderField: "Content-Range") == nil,
        h.expectedContentLength <= Int64(t.limit)
      else {
        transfer(id, remove: true)?.continuation.resume(throwing: URLError(.badServerResponse))
        completionHandler(.cancel)
        return
      }
      completionHandler(.allow)
      return
    }
    guard let h = response as? HTTPURLResponse, h.statusCode == 206,
      let rng = MediaRange(
        field: h.value(forHTTPHeaderField: "Content-Range"), request: t.request,
        declared: h.expectedContentLength),
      rng.length == t.limit
        || (t.acceptsShortResource && rng.length < t.limit && rng.length == rng.total)
    else {
      transfer(id, remove: true)?.continuation.resume(throwing: URLError(.badServerResponse))
      completionHandler(.cancel)
      return
    }
    t.mimeType = h.mimeType
    t.range = rng
    t.bytes.reserveCapacity(t.limit)
    completionHandler(.allow)
  }
  func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
    let id = dataTask.taskIdentifier
    guard let t = transfer(id) else { return }
    if t.multipart {
      guard t.bytes.count + data.count <= t.limit else {
        transfer(id, remove: true)?.continuation.resume(throwing: URLError(.badServerResponse))
        dataTask.cancel()
        return
      }
      t.bytes.append(data)
      return
    }
    guard t.range?.accept(data.count) == true else {
      transfer(id, remove: true)?.continuation.resume(throwing: URLError(.badServerResponse))
      dataTask.cancel()
      return
    }
    t.bytes.append(data)
  }
  override func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
    guard let t = transfer(task.taskIdentifier, remove: true) else { return }
    if let error {
      t.continuation.resume(throwing: error)
    } else if t.multipart {
      let declared = task.response?.expectedContentLength ?? -1
      if declared < 0 || declared == Int64(t.bytes.count) {
        t.continuation.resume(returning: .init(data: t.bytes, total: Int64(t.bytes.count), mimeType: nil))
      } else {
        t.continuation.resume(throwing: URLError(.networkConnectionLost))
      }
    } else if let range = t.range, range.complete {
      t.continuation.resume(returning: .init(data: t.bytes, total: range.total, mimeType: t.mimeType))
    } else {
      t.continuation.resume(throwing: URLError(.networkConnectionLost))
    }
  }
}
