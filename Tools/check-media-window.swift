import Foundation

private actor Source {
  var requests = 0, active = 0, peak = 0
  func fetch(_ a: Int64, _ b: Int64) async throws -> Data {
    requests += 1
    active += 1
    defer { active -= 1 }
    peak = max(active, peak)
    precondition(b >= a && b - a < 2 * 1024 * 1024)
    try await Task.sleep(nanoseconds: a == 0 ? 80_000_000 : 5_000_000)
    return Data(repeating: UInt8(a / 2097152), count: Int(b - a + 1))
  }
}

private actor MovieSource {
  var ranges: [ClosedRange<Int64>] = []
  func fetch(_ a: Int64, _ b: Int64) async throws -> Data {
    ranges.append(a...b)
    try await Task.sleep(nanoseconds: 50_000_000)
    return Data(repeating: 1, count: Int(b - a + 1))
  }
}

@main struct CheckMediaWindow {
  static func main() async throws {
    let source = Source(), window = MediaBufferWindow(capacity: 4096)
    let chunk = 2 * 1024 * 1024
    @Sendable func read() async throws -> Data {
      try await window.read(lane: 0, from: 0, through: Int64(2 * chunk + 6), endOfMedia: nil,
        parallel: true) { try await source.fetch($0, $1) }
    }
    async let a = read()
    async let b = read()
    let (one, two) = try await (a, b)
    let requests = await source.requests, peak = await source.peak
    precondition(requests == 3 && peak == 2)
    precondition(one == two && one.count == 2 * chunk + 7)
    precondition(one[0] == 0 && one[chunk] == 1 && one.last == 2)
    let usage = await window.usage
    precondition(usage.behind <= 4096 && usage.ahead == 0)
    await window.close()
    do { _ = try await read(); fatalError("closed window returned data") }
    catch is CancellationError {}
    let empty = MediaBufferWindow(capacity: 0)
    do {
      _ = try await empty.read(lane: 0, from: 0, through: Int64(chunk), endOfMedia: nil,
        parallel: true) { _, _ in Data() }
      fatalError("short response accepted")
    } catch let error as URLError { precondition(error.code == .networkConnectionLost) }
    try await checkRevisit()
    try await checkServed()
    try await checkMovieReads()
    try await checkReopen()
    print("MediaBufferWindow OK")
  }

  // Two overlapping AVPlayer connections after a seek to 900 seconds.
  static func checkReopen() async throws {
    let window = MediaBufferWindow(capacity: 0), source = MovieSource()
    let spans: [ClosedRange<Int64>] = [
      397518520...397597589, 399484896...400107245, 395509678...397518519,
      397553541...397597589, 399519917...400107245, 395509678...397553540,
    ]
    try await withThrowingTaskGroup(of: Void.self) { group in
      for span in spans {
        group.addTask {
          let bytes = try await window.movie(0, from: span.lowerBound, through: span.upperBound) { a, b in
            try await source.fetch(a, b)
          }
          precondition(bytes.count == span.count && bytes.allSatisfy { $0 == 1 })
        }
      }
      try await group.waitForAll()
    }
    let ranges = await source.ranges.sorted { $0.lowerBound < $1.lowerBound }
    precondition(zip(ranges, ranges.dropFirst()).allSatisfy { $0.upperBound < $1.lowerBound })
    precondition(ranges.reduce(0) { $0 + $1.count } == spans.prefix(3).reduce(0) { $0 + $1.count })
    await window.close()
  }

  static func checkMovieReads() async throws {
    let window = MediaBufferWindow(capacity: 0)
    func waitForReaders(_ count: Int) async throws {
      for _ in 0..<1000 {
        if await window.movieReaderCount == count { return }
        try await Task.sleep(nanoseconds: 1_000_000)
      }
      fatalError("movie readers did not settle")
    }
    // One reader closes while another still needs the middle of its range.
    let owner = Task {
      try await window.movie(0, from: 4, through: 11) { a, b in
        precondition(a == 4 && b == 11)
        try await Task.sleep(nanoseconds: 150_000_000)
        return Data(4...11)
      }
    }
    try await waitForReaders(1)
    let shifted = Task {
      try await window.movie(0, from: 6, through: 15) { a, b in
        precondition(a == 12 && b == 15)
        return Data(12...15)
      }
    }
    let prefix = Task {
      try await window.movie(0, from: 0, through: 7) { a, b in
        precondition(a == 0 && b == 3)
        return Data(0...3)
      }
    }
    let audio = try await window.movie(1, from: 4, through: 11) { _, _ in Data(repeating: 88, count: 8) }
    precondition(audio == Data(repeating: 88, count: 8))
    try await waitForReaders(3)
    owner.cancel()
    do { _ = try await owner.value; fatalError("cancelled reader returned data") }
    catch is CancellationError {}
    let suffix = try await shifted.value, head = try await prefix.value
    precondition(suffix == Data(6...15) && head == Data(0...7))
    let replay = try await window.movie(0, from: 0, through: 15) { _, _ in fatalError("duplicate fetch") }
    precondition(replay == Data(0...15))
    // A failed read must leave the range available for a retry.
    do {
      _ = try await window.movie(0, from: 16, through: 17) { _, _ in Data([16]) }
      fatalError("accepted short movie read")
    } catch let error as URLError { precondition(error.code == .networkConnectionLost) }
    let retry = try await window.movie(0, from: 16, through: 17) { _, _ in Data([16, 17]) }
    precondition(retry == Data([16, 17]))
    for close in [false, true] {
      let pending = Task {
        try await window.movie(0, from: 20, through: 30) { _, _ in
          try await Task.sleep(nanoseconds: 5_000_000_000)
          fatalError("orphaned fetch")
        }
      }
      try await waitForReaders(1)
      if close { await window.close() } else { pending.cancel() }
      do { _ = try await pending.value; fatalError("unfinished movie read") }
      catch is CancellationError {}
      try await waitForReaders(0)
    }
  }

  static func checkServed() async throws {
    let window = MediaBufferWindow(capacity: 4096)
    let budget = MediaBufferWindow.servedBudget
    precondition(budget == min(32 * 1024 * 1024, Int(ProcessInfo.processInfo.physicalMemory / 128)))
    await window.keep(0, from: 4, Data([4, 5]))
    await window.keep(0, from: 6, Data([6, 7]))
    await window.keep(1, from: 0, Data([9]))
    let missing = await window.held(0, from: 0, through: 7)
    let gap = await window.gapEnd(0, from: 0, through: 7)
    precondition(missing.isEmpty && gap == 3)
    let joined = try await window.read(lane: 0, from: 0, through: 7, endOfMedia: nil) { a, b in
      precondition(a == 0 && b == 3)
      return Data([0, 1, 2, 3])
    }
    let held = await window.held(0, from: 1, through: 9)
    precondition(joined == Data(0...7) && held == Data(1...7))
    await window.keep(1, from: 10, Data(repeating: 8, count: budget + 1))
    let evicted = await window.held(0, from: 4, through: 7)
    let trimmed = await window.held(1, from: 10, through: 11)
    let kept = await window.held(1, from: 11, through: 11)
    precondition(evicted.isEmpty && trimmed.isEmpty && kept == Data([8]))
    await window.pressure()
    await window.keep(1, from: 11, Data([9]))
    let purged = await window.held(1, from: 11, through: 11)
    let history = await window.held(0, from: 0, through: 3)
    precondition(purged.isEmpty && history.isEmpty)
    await window.close()
  }

  static func checkRevisit() async throws {
    let window = MediaBufferWindow(capacity: 32768)
    // Two resident islands on the video track. Audio covers the gap at the same offsets.
    for (lane, start, end) in [(0, 8192, 12287), (0, 16384, 20479), (1, 4096, 8191)] {
      _ = try await window.read(lane: lane, from: Int64(start), through: Int64(end), endOfMedia: nil) { a, b in
        Data(repeating: lane == 0 ? 2 : 9, count: Int(b - a + 1))
      }
    }
    _ = try await window.read(lane: 0, from: 0, through: 4095, endOfMedia: 20479) { a, b in
      precondition((a == 0 || a == 4096 || a == 12288) && b == a + 4095)
      return Data(repeating: 1, count: 4096)
    }
    for _ in 0..<200 {
      if await window.usage.ahead == 8192 { break }
      try await Task.sleep(nanoseconds: 5_000_000)
    }
    let usage = await window.usage
    precondition(usage.ahead == 8192 && usage.behind == 16384)
    let data = try await window.read(lane: 0, from: 4096, through: 20479, endOfMedia: nil) { _, _ in
      fatalError("revisited cached bytes were fetched again")
    }
    let pair = Data(repeating: 1, count: 4096) + Data(repeating: 2, count: 4096)
    precondition(data == pair + pair)
    let joined = try await window.read(lane: 1, from: 0, through: 6143, endOfMedia: nil) { a, b in
      precondition(a == 0 && b == 4095)
      return Data(repeating: 3, count: 4096)
    }
    precondition(joined == Data(repeating: 3, count: 4096) + Data(repeating: 9, count: 2048))
    await window.close()
  }
}
