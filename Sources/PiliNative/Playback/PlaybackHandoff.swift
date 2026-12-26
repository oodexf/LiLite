import Foundation

enum PlaybackHandoff: Equatable {
  case video(String, Int64), episode(Int64), live(Int64)
  static let type = "com.oodexf.LiLite.playback"
  func url(_ time: Double) -> URL? {
    let seconds = time.isFinite && time >= 0 && time < Double(Int32.max) ? Int(time) : 0
    switch self {
    case .video(let bv, let cid):
      guard cid > 0, bv.utf8.count == 12, bv.hasPrefix("BV"),
        bv.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else { return nil }
      return URL(string: "https://www.bilibili.com/video/\(bv)?cid=\(cid)&t=\(seconds)")
    case .episode(let id): return id > 0 ? URL(string: "https://www.bilibili.com/bangumi/play/ep\(id)?t=\(seconds)") : nil
    case .live(let id): return id > 0 ? URL(string: "https://live.bilibili.com/\(id)") : nil
    }
  }
}
