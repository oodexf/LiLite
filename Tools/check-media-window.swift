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
    print("MediaBufferWindow OK")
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
