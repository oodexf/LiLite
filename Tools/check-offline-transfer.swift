import Foundation

@main struct CheckTransfer {
  static func main() throws {
    var speed = OfflineSpeed()
    precondition(speed.sample(1024, now: 1) == 0)
    precondition(speed.sample(2048, now: 1.5) == 2048)
    precondition(speed.sample(10, now: 2) == 0)
    precondition(OfflineSelection.preferred("AV1", 100, over: "HEVC", 300, highest: false))
    precondition(OfflineSelection.preferred("HEVC", 100, over: "AVC", 300, highest: false))
    precondition(OfflineSelection.preferred("AVC", 300, over: "AV1", 100, highest: true))
    let fm = FileManager.default
    let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try fm.createDirectory(at: dir, withIntermediateDirectories: false)
    defer { try? fm.removeItem(at: dir) }
    let work = OfflinePieces(base: dir.appendingPathComponent("track"), identity: "video")
    var chunk: URL { dir.appendingPathComponent("chunk") }
    let span = Int(OfflinePieces.span)
    let first = Data("0000ftyp".utf8) + Data(repeating: 1, count: span - 8)
    let tail = Data(repeating: 2, count: 100)
    let total = span + tail.count
    func slice(_ start: Int, _ length: Int, _ etag: String?) -> OfflinePieces.Slice {
      let range = "\(start)-\(start + length - 1)"
      return OfflinePieces.Slice(range: "bytes \(range)/\(total)", requested: work.request(work.state()),
        expected: Int64(length), etag: etag)!
    }
    try first.write(to: chunk)
    guard case .more = try work.accept(chunk, slice(0, span, nil)) else { fatalError() }
    let overlap = 65536
    let next = slice(span - overlap, overlap + tail.count, #""new""#)
    try Data(repeating: 3, count: overlap + tail.count).write(to: chunk)
    do { _ = try work.accept(chunk, next); fatalError() } catch OfflinePieces.Failure.changed {}
    precondition(work.state()?.committed == Int64(span))
    try (first.suffix(overlap) + tail).write(to: chunk)
    guard case .complete = try work.accept(chunk, next) else { fatalError() }
    let saved = try Data(contentsOf: work.partial)
    precondition(saved == first + tail)
  }
}
