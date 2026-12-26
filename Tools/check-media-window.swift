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
    print("MediaBufferWindow OK")
  }
}
