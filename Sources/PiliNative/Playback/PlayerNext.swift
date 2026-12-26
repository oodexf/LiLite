import Foundation

/// A preview never selects a row. A missing queue and an exhausted queue have different precedence.
enum PlayerNext: Equatable {
  case part(Int64), collection(String), episode(Int64), queue(String), related(String)
  case restart, end
  enum Queue: Equatable { case absent, item(String), restart, exhausted }

  static func archive(mode: VideoRepeat, bvid: String, cid: Int64, parts: [Int64],
    collection: [String], queue: Queue = .absent, related: [String] = []) -> Self {
    guard mode != .pause, cid > 0, !bvid.isEmpty else { return .end }
    if mode == .one { return .restart }
    let valid = parts.filter { $0 > 0 }
    if let next = mode.after(cid, in: valid, wrap: queue == .absent && collection.isEmpty), next != cid {
      return .part(next)
    }
    switch queue {
    case .item(let id): return .queue(id)
    case .restart:
      if let first = valid.first, first != cid { return .part(first) }
      return .restart
    case .absent:
      if let bv = mode.after(bvid, in: collection) { return bv == bvid ? .restart : .collection(bv) }
      if mode == .cycle { return .restart }
    case .exhausted: break
    }
    if mode == .related, let bv = related.first(where: { !$0.isEmpty && $0 != bvid }) { return .related(bv) }
    return .end
  }

  static func episode(mode: VideoRepeat, current: Int64, playable: [Int64], queue: Queue = .absent) -> Self {
    guard mode != .pause, current > 0 else { return .end }
    if mode == .one { return .restart }
    switch queue {
    case .item(let id): return .queue(id)
    case .restart: return .restart
    case .exhausted: return .end
    case .absent: break
    }
    guard let id = mode.after(current, in: playable) else {
      return mode == .cycle && playable.isEmpty ? .restart : .end
    }
    return id == current ? .restart : .episode(id)
  }

  var countdownSeconds: Int? {
    switch self {
    case .part, .collection, .episode, .queue: return 10
    case .related, .restart, .end: return nil
    }
  }
}
