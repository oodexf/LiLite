import Foundation

/// A window belongs to exactly one AV asset / DASH representation. Audio and video have separate
/// byte offsets but share the two budgets. Never keep URLs or authentication material here.
actor MediaBufferWindow {
  typealias Fetch = @Sendable (Int64, Int64) async throws -> Data
  private struct Part {
    let lane: Int, start: Int64, data: Data
    var end: Int64 { start + Int64(data.count) }
    func piece(_ a: Int64, _ b: Int64) -> Data {
      if a == start && b == end { return data }
      return data.subdata(in: data.startIndex + Int(a - start)..<data.startIndex + Int(b - start))
    }
  }
  private struct Waiter {
    let id: UUID, lane: Int, first: Int64, last: Int64
    let wake: CheckedContinuation<Data?, Error>
  }
  private var history: [Part] = [], forward: [Part] = [], busy = Set<Int>(), waiting: [Waiter] = []
  /// Bytes a file-based movie of the same representation read, on a budget of their own: the
  /// next movie or the HLS item that takes over at the same time asks for them again at once.
  private var served: [Part] = []
  private struct MovieRead {
    let lane: Int, first: Int64, last: Int64, task: Task<Void, Never>
    var readers: [UUID: CheckedContinuation<Data, Error>] = [:]
  }
  private var movieReads: [UUID: MovieRead] = [:]
  static let servedBudget = Int(min(UInt64(32 * 1024 * 1024), ProcessInfo.processInfo.physicalMemory / 128))
  private var stopped = false, generation: UInt64 = 0, reducedUntil: TimeInterval = 0
  private struct Forecast { let id: UUID, start: Int64, end: Int64, task: Task<Void, Never> }
  private var forecasts: [Int: Forecast] = [:], lanes = Set<Int>()
  private let normal: Int
  init(capacity: Int) { normal = max(0, capacity) }
  private var cap: Int {
    ProcessInfo.processInfo.systemUptime < reducedUntil ? min(normal, 256 * 1024) : normal
  }
  var usage: (behind: Int, ahead: Int) {
    (history.reduce(0) { $0 + $1.data.count }, forward.reduce(0) { $0 + $1.data.count })
  }
  func pressure() {
    reducedUntil = ProcessInfo.processInfo.systemUptime + 30
    purge()
  }
  private func purge() {
    forecasts.values.forEach { $0.task.cancel() }
    forecasts.removeAll()
    generation &+= 1
    history.removeAll(keepingCapacity: false)
    forward.removeAll(keepingCapacity: false)
    served.removeAll(keepingCapacity: false)
  }
  func close() {
    stopped = true
    for read in movieReads.values {
      read.task.cancel()
      for reader in read.readers.values { reader.resume(throwing: CancellationError()) }
    }
    movieReads.removeAll()
    purge()
    let q = waiting
    waiting.removeAll()
    q.forEach { $0.wake.resume(throwing: CancellationError()) }
  }
  private func cancel(_ id: UUID) {
    guard let n = waiting.firstIndex(where: { $0.id == id }) else { return }
    waiting.remove(at: n).wake.resume(throwing: CancellationError())
  }
  private func acquire(_ lane: Int, first: Int64, last: Int64) async throws -> Data? {
    try Task.checkCancellation()
    guard !stopped else { throw CancellationError() }
    if busy.insert(lane).inserted { return nil }
    let id = UUID()
    return try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { (c: CheckedContinuation<Data?, Error>) in
        if Task.isCancelled || stopped {
          c.resume(throwing: CancellationError())
        } else {
          waiting.append(.init(id: id, lane: lane, first: first, last: last, wake: c))
        }
      }
    } onCancel: {
      Task { await self.cancel(id) }
    }
  }
  private func release(_ lane: Int) {
    if let n = waiting.firstIndex(where: { $0.lane == lane }) {
      waiting.remove(at: n).wake.resume(returning: nil)
    } else {
      busy.remove(lane)
    }
  }
  private static func remember(_ part: Part, in list: inout [Part], limit: Int, tail: Bool) {
    guard limit > 0, !part.data.isEmpty else { return }
    let start = tail ? max(part.start, part.end - Int64(limit)) : part.start
    let end = start + Int64(min(limit, part.data.count))
    let p = Part(lane: part.lane, start: start, data: part.piece(start, end))
    list.removeAll { $0.lane == p.lane && $0.start < p.end && p.start < $0.end }
    list.append(p)
    var n = list.reduce(0) { $0 + $1.data.count }
    while n > limit || list.count > 256 {
      let first = list.removeFirst()
      if list.count < 256 && n - first.data.count < limit {
        // Preserve the nearest end of the oldest history, or the beginning of future data.
        let keep = limit - (n - first.data.count)
        if keep > 0 && keep < first.data.count {
          let lo = tail ? first.end - Int64(keep) : first.start
          list.insert(
            Part(lane: first.lane, start: lo, data: first.piece(lo, lo + Int64(keep))), at: 0)
          break
        }
      }
      n -= first.data.count
    }
  }
  private func cached(_ lane: Int, _ offset: Int64, _ end: Int64) -> Data? {
    let limit = cap
    if let i = forward.lastIndex(where: { $0.lane == lane && $0.start <= offset && offset < $0.end }
    ) {
      let part = forward.remove(at: i)
      let hi = min(part.end, end)
      if part.start < offset {
        Self.remember(
          .init(lane: lane, start: part.start, data: part.piece(part.start, offset)), in: &history,
          limit: limit, tail: true)
      }
      if hi < part.end {
        Self.remember(
          .init(lane: lane, start: hi, data: part.piece(hi, part.end)), in: &forward, limit: limit,
          tail: false)
      }
      let data = part.piece(offset, hi)
      Self.remember(
        .init(lane: lane, start: offset, data: data), in: &history, limit: limit, tail: true)
      return data
    }
    if let i = history.lastIndex(where: { $0.lane == lane && $0.start <= offset && offset < $0.end }
    ) {
      let part = history.remove(at: i)
      history.append(part)
      return part.piece(offset, min(end, part.end))
    }
    if let part = served.last(where: { $0.lane == lane && $0.start <= offset && offset < $0.end }) {
      return part.piece(offset, min(end, part.end))
    }
    return nil
  }
  /// The longest run from `first` toward `last` already held, without fetching or forecasting.
  func held(_ lane: Int, from first: Int64, through last: Int64) -> Data {
    guard first >= 0, last >= first, last < Int64.max else { return Data() }
    var result = Data(), cursor = first
    let end = last + 1
    while cursor < end, !stopped {
      guard let part = [served, history, forward].lazy.compactMap({ parts in
        parts.last { $0.lane == lane && $0.start <= cursor && cursor < $0.end }
      }).first
      else { break }
      let hi = min(end, part.end)
      result.append(part.piece(cursor, hi))
      cursor = hi
    }
    return result
  }
  var movieReaderCount: Int { movieReads.values.reduce(0) { $0 + $1.readers.count } }
  // Check held bytes and register the gap in one actor turn. A later request may
  // start inside a read, or start before it and need only the missing prefix.
  func movie(_ lane: Int, from first: Int64, through last: Int64, fetch: @escaping Fetch) async throws -> Data {
    guard first >= 0, last >= first, last < Int64.max, last - first < 2 * 1024 * 1024 else {
      throw URLError(.badURL)
    }
    var data = Data(), cursor = first
    while cursor <= last {
      try Task.checkCancellation()
      guard !stopped else { throw CancellationError() }
      let cached = held(lane, from: cursor, through: last)
      data.append(cached)
      cursor += Int64(cached.count)
      if cursor > last { break }
      var end = gapEnd(lane, from: cursor, through: last)
      var id = UUID(), start = cursor
      for (key, read) in movieReads where read.lane == lane && read.last >= cursor {
        if read.first <= cursor {
          id = key
          start = read.first
          end = min(last, read.last)
          break
        }
        end = min(end, read.first - 1)
      }
      let reader = UUID(), key = id
      let bytes: Data = try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { continuation in
          if movieReads[key] == nil {
            let task = Task { [start, end] in
              do {
                try Task.checkCancellation()
                let bytes = try await fetch(start, end)
                guard bytes.count == end - start + 1 else { throw URLError(.networkConnectionLost) }
                finishMovie(key, .success(bytes))
              } catch { finishMovie(key, .failure(error)) }
            }
            movieReads[key] = MovieRead(lane: lane, first: start, last: end, task: task)
          }
          movieReads[key]?.readers[reader] = continuation
        }
      } onCancel: {
        Task { await self.cancelMovie(key, reader) }
      }
      try Task.checkCancellation()
      let lo = bytes.startIndex + Int(cursor - start)
      data.append(bytes[lo..<(lo + Int(end - cursor + 1))])
      cursor = end + 1
    }
    return data
  }
  private func finishMovie(_ key: UUID, _ result: Result<Data, Error>) {
    guard let read = movieReads.removeValue(forKey: key) else { return }
    if case .success(let bytes) = result { keep(read.lane, from: read.first, bytes) }
    for reader in read.readers.values { reader.resume(with: result) }
  }
  private func cancelMovie(_ key: UUID, _ reader: UUID) {
    guard let waiter = movieReads[key]?.readers.removeValue(forKey: reader) else { return }
    if movieReads[key]?.readers.isEmpty == true { movieReads.removeValue(forKey: key)?.task.cancel() }
    waiter.resume(throwing: CancellationError())
  }
  func gapEnd(_ lane: Int, from first: Int64, through last: Int64) -> Int64 {
    (nextCached(lane, from: first, until: last + 1)?.lowerBound ?? last + 1) - 1
  }
  /// Keeps bytes a movie read outside `read`; the oldest go first.
  func keep(_ lane: Int, from start: Int64, _ data: Data) {
    guard !stopped, start >= 0, start <= Int64.max - Int64(data.count), ProcessInfo.processInfo.systemUptime >= reducedUntil else { return }
    Self.remember(.init(lane: lane, start: start, data: data), in: &served, limit: Self.servedBudget, tail: true)
  }
  private func cancelForecast(_ lane: Int) {
    forecasts.removeValue(forKey: lane)?.task.cancel()
  }
  private func forecast(_ lane: Int, from start: Int64, mediaEnd: Int64, deferStart: Bool, fetch: @escaping Fetch) {
    let share = cap / max(1, lanes.count)
    guard !stopped, share > 0, start <= mediaEnd,
      ProcessInfo.processInfo.systemUptime >= reducedUntil
    else { return }
    let end = start + min(Int64(share), mediaEnd + 1 - start)
    if let old = forecasts[lane], old.start <= start, old.end >= start,
      old.end - start >= (end - start) / 2
    {
      return
    }
    cancelForecast(lane)
    let id = UUID()
    let task = Task<Void, Never>(priority: .utility) { [weak self] in
      // During HLS bursts the next real segment arrives within a few milliseconds.
      // Give it priority before opening a speculative connection that it would cancel.
      if deferStart {
        do { try await Task.sleep(nanoseconds: 30_000_000) } catch { return }
      }
      await self?.warm(lane, from: start, end: end, id: id, fetch: fetch)
    }
    forecasts[lane] = Forecast(id: id, start: start, end: end, task: task)
  }
  // Fast forward can revisit earlier DASH segments. A future offset relative to
  // this request may already be in history. Keep speculative scans read-only.
  private func nextCached(_ lane: Int, from cursor: Int64, until end: Int64) -> Range<Int64>? {
    var next: Range<Int64>?
    for parts in [history, forward, served] {
      for part in parts where part.lane == lane && part.end > cursor && part.start < end {
        if part.start <= cursor { return cursor..<min(end, part.end) }
        if part.start < (next?.lowerBound ?? end) { next = part.start..<min(end, part.end) }
      }
    }
    return next
  }
  private func warm(_ lane: Int, from start: Int64, end: Int64, id: UUID, fetch: Fetch) async {
    guard forecasts[lane]?.id == id else { return }
    defer { if forecasts[lane]?.id == id { forecasts[lane] = nil } }
    let timeout = ProcessInfo.processInfo.systemUptime + 4
    var cursor = start
    while cursor < end && !Task.isCancelled && !stopped && forecasts[lane]?.id == id
      && ProcessInfo.processInfo.systemUptime < timeout
    {
      let next = nextCached(lane, from: cursor, until: end)
      if let next, next.lowerBound == cursor {
        cursor = next.upperBound
        continue
      }
      let hi = cursor + min(512 * 1024, (next?.lowerBound ?? end) - cursor)
      do {
        let data = try await fetch(cursor, hi - 1)
        guard !Task.isCancelled, !stopped, forecasts[lane]?.id == id, data.count == Int(hi - cursor)
        else { return }
        let limit = cap
        Self.remember(
          .init(lane: lane, start: cursor, data: data), in: &forward, limit: limit, tail: false)
        cursor = hi
      } catch { return }  // The next real read reports a real error or uses a listed backup.
    }
  }
  /// Inclusive request, caller-supplied final byte of this exact representation. Without a verified
  /// final byte (e.g. initial SIDX), fetch precisely what was requested, never speculate past EOF.
  func read(
    lane: Int, from first: Int64, through last: Int64, endOfMedia: Int64?,
    parallel: Bool = false, deferForecast: Bool = false, fetch: @escaping Fetch
  )
    async throws -> Data
  {
    let maxResponse = 48 * 1024 * 1024
    guard first >= 0, last >= first, last < Int64.max, last - first < Int64(maxResponse),
      endOfMedia.map({ $0 >= last && $0 < Int64.max }) ?? true
    else { throw URLError(.badURL) }
    if let shared = try await acquire(lane, first: first, last: last) {
      try Task.checkCancellation()
      guard !stopped else { throw CancellationError() }
      return shared
    }
    defer { release(lane) }
    lanes.insert(lane)
    let requestGeneration = generation
    if let flow = forecasts[lane], first < flow.start || first >= flow.end { cancelForecast(lane) }
    var result = Data()
    let end = last + 1
    result.reserveCapacity(Int(end - first))
    var cursor = first
    while cursor < end {
      try Task.checkCancellation()
      guard !stopped else { throw CancellationError() }
      if let saved = cached(lane, cursor, end) {
        result.append(saved)
        cursor += Int64(saved.count)
        continue
      }
      // Foreground reads win over speculative requests, including after a seek.
      cancelForecast(lane)
      let chunk: Int64 = 2 * 1024 * 1024
      // Stop at the next resident byte so a gap fill cannot replace a larger cached part.
      let upper = cursor + min(end - cursor, parallel ? 2 * chunk : chunk)
      let endDemand = nextCached(lane, from: cursor, until: upper)?.lowerBound ?? upper
      let gen = generation
      // Release the bytes AVPlayer is waiting for as soon as they arrive. Read-ahead is a
      // separate cancellable request; even a tiny audio fragment must not wait for 512 KiB more.
      let bytes: Data
      if endDemand - cursor > chunk {
        // Both ranges belong to this demand. Keep cancellation scoped to the reader and
        // validate each half before joining, even if the second request finishes first.
        let start = cursor, split = start + chunk
        async let head = fetch(start, split - 1)
        let tail = try await fetch(split, endDemand - 1)
        guard tail.count == endDemand - split else { throw URLError(.networkConnectionLost) }
        bytes = try await head + tail
      } else {
        bytes = try await fetch(cursor, endDemand - 1)
      }
      try Task.checkCancellation()
      guard !stopped else { throw CancellationError() }
      guard bytes.count == Int(endDemand - cursor) else { throw URLError(.networkConnectionLost) }
      if cursor == first && endDemand == end { result = bytes } else { result.append(bytes) }
      if gen == generation {
        let limit = cap
        Self.remember(
          .init(lane: lane, start: cursor, data: bytes), in: &history, limit: limit, tail: true)
      }
      cursor = endDemand
    }
    // AVPlayer can request the same segment again while switching rates. Deliver the
    // completed Data to those readers before releasing the lane, even when the segment
    // exceeds the history budget. Failed or cancelled reads never satisfy other clients.
    if generation == requestGeneration {
      waiting.removeAll { waiter in
        guard waiter.lane == lane, waiter.first == first, waiter.last == last else { return false }
        waiter.wake.resume(returning: result)
        return true
      }
    }
    if let endOfMedia, end - first >= 4096, generation == requestGeneration,
      !waiting.contains(where: { $0.lane == lane })
    {
      forecast(lane, from: end, mediaEnd: endOfMedia, deferStart: deferForecast, fetch: fetch)
    }
    return result
  }
}

final class MediaBufferSession: @unchecked Sendable {
  let window: MediaBufferWindow
  private let pressure: MediaBufferPressure
  init(capacity: Int = MediaBufferPolicy.current(live: false)) {
    let window = MediaBufferWindow(capacity: capacity)
    self.window = window
    pressure = MediaBufferPressure { Task { await window.pressure() } }
  }
  func close() { Task { await window.close() } }
}
