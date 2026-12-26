import Foundation

enum OfflineSelection {
  static let highestBitrateKey = "offline.highestBitrate"
  static func preferred(_ family: String?, _ rate: Int, over other: String?, _ otherRate: Int,
    highest: Bool) -> Bool {
    if highest && rate != otherRate { return rate > otherRate }
    let priority = ["AV1": 3, "HEVC": 2, "DVH1": 2, "AVC": 1]
    let a = priority[family ?? "", default: 0], b = priority[other ?? "", default: 0]
    return a == b ? rate > otherRate : a > b
  }
}

struct OfflineTransfer {
  let downloaded: Int64, total: Int64?, bytesPerSecond: Double
}

struct OfflineSpeed {
  private var last: (bytes: Int64, time: TimeInterval)?
  private(set) var rate: Double = 0
  mutating func sample(_ bytes: Int64, now: TimeInterval) -> Double {
    if let last, bytes >= last.bytes, now >= last.time {
      let elapsed = now - last.time
      guard elapsed >= 0.5 else { return rate }
      rate = Double(bytes - last.bytes) / elapsed
    } else { rate = 0 }
    last = (bytes, now)
    return rate
  }
}
