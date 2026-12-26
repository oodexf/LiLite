import Foundation

/// One budget per playing video. Concurrent seeks use direct reads while a batch is in flight.
final class VODAcceleration: @unchecked Sendable {
  static let key = "vod.acceleration"
  static func workers(_ setting: Int, cores: Int = ProcessInfo.processInfo.activeProcessorCount) -> Int {
    switch setting {
    case -1: return min(16, max(4, cores))
    case 4, 8, 16: return setting
    default: return 0
    }
  }
  private let lock = NSLock()
  private var busy = false, failed = false
  private let workers: Int
  init(setting: Int = UserDefaults.standard.integer(forKey: VODAcceleration.key)) {
    workers = Self.workers(setting)
  }
  static func nodes(_ urls: [URL]) -> [URL] {
    var hosts = Set<String>()
    return VODLine.originals(urls).compactMap { url in
      guard let host = url.host, hosts.insert(host.lowercased()).inserted else { return nil }
      return url
    }
  }
  func read(_ lower: Int64, _ upper: Int64, urls: [URL], total: Int64? = nil,
    fetch: @escaping @Sendable (URL, Int64, Int64) async throws -> (Data, Int64)) async throws -> Data? {
    guard workers > 0, lower >= 0, upper >= lower, upper < Int64.max,
      upper - lower < 2 * 1024 * 1024, upper - lower >= 128 * 1024 - 1 else { return nil }
    let nodes = Self.nodes(urls)
    guard nodes.count > 1, lock.withLock({
      guard !busy && !failed else { return false }
      busy = true
      return true
    }) else { return nil }
    defer { lock.withLock { busy = false } }
    let size = upper - lower + 1
    let count = min(workers, Int(size / (32 * 1024)))
    do {
      return try await withThrowingTaskGroup(of: (Int, Data, Int64).self) { group in
        for i in 0..<count {
          let start = lower + size * Int64(i) / Int64(count)
          let end = lower + size * Int64(i + 1) / Int64(count) - 1
          group.addTask {
            try Task.checkCancellation()
            let (bytes, length) = try await fetch(nodes[i % nodes.count], start, end)
            guard bytes.count == end - start + 1, length > upper else { throw URLError(.badServerResponse) }
            return (i, bytes, length)
          }
        }
        var expected = total
        var parts = [Data](repeating: Data(), count: count)
        for try await (i, bytes, length) in group {
          guard expected == nil || expected == length else { throw URLError(.badServerResponse) }
          expected = length
          parts[i] = bytes
        }
        try Task.checkCancellation()
        return parts.reduce(into: Data()) { $0.append($1) }
      }
    } catch {
      try Task.checkCancellation()
      if let status = error as? RangeHTTPStatus, status.isRateLimit { throw status }
      lock.withLock { failed = true }
      return nil
    }
  }
}
