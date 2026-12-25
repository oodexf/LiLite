import Foundation

struct VideoDimensions: Decodable, Hashable {
  let width: Int?, height: Int?, rotate: Int?
  enum Keys: String, CodingKey { case width, height, rotate }
  init(from decoder: Decoder) throws {
    let c = try? decoder.container(keyedBy: Keys.self)
    width = try? c?.decode(Int.self, forKey: .width)
    height = try? c?.decode(Int.self, forKey: .height)
    rotate = try? c?.decode(Int.self, forKey: .rotate)
  }
  var vertical: Bool? {
    guard let width, let height, width > 0, height > 0 else { return nil }
    return rotate == 1 ? height < width : width < height
  }

  struct Page: Decodable {
    let cid: Int64
    let dimension: VideoDimensions?
  }

  static func find(in pages: [Page], cid: Int64?) -> VideoDimensions? {
    guard let cid, cid > 0 else { return pages.first?.dimension }
    return pages.first { $0.cid == cid }?.dimension
  }
}

actor FeedDimensions {
  static let shared = FeedDimensions()
  private enum Key: Hashable { case cid(Int64), bvid(String) }
  private struct Entry { let size: VideoDimensions?, expires: Date }
  private var cache: [Key: Entry] = [:]
  private var active = Set<Key>()
  private var waiting: [CheckedContinuation<Void, Never>] = []

  func lookup(bvid: String, cid: Int64?, fetch: @Sendable () async throws -> [VideoDimensions.Page]) async -> VideoDimensions? {
    let key: Key = (cid ?? 0) > 0 ? .cid(cid ?? 0) : .bvid(bvid)
    while !Task.isCancelled {
      if let hit = cache[key], hit.expires > Date() { return hit.size }
      if active.count < 2 && !active.contains(key) { break }
      await withCheckedContinuation { waiting.append($0) }
    }
    guard !Task.isCancelled else { return nil }
    active.insert(key)
    defer {
      active.remove(key)
      let pending = waiting
      waiting.removeAll()
      for waiter in pending { waiter.resume() }
    }
    let pages = try? await fetch()
    guard !Task.isCancelled else { return nil }
    let size = pages.flatMap { VideoDimensions.find(in: $0, cid: cid) }
    if cache.count >= 512, let oldest = cache.min(by: { $0.value.expires < $1.value.expires }) {
      cache.removeValue(forKey: oldest.key)
    }
    let valid = size?.vertical != nil
    cache[key] = Entry(size: valid ? size : nil, expires: Date().addingTimeInterval(valid ? 3600 : 60))
    return valid ? size : nil
  }
}
