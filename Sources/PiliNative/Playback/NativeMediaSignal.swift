import Foundation

/// Inspect only the sample description. Never rewrite the init segment or the media payload.
struct NativeMediaSignal: Equatable {
  var range: String?
  var supplemental: String?
  var joc: Int?
  var attributes: String {
    var result = range.map { ",VIDEO-RANGE=" + $0 } ?? ""
    if let supplemental { result += ",SUPPLEMENTAL-CODECS=\"" + supplemental + "\"" }
    return result
  }
  var audioAttributes: String { joc.map { ",CHANNELS=\"\($0)/JOC\"" } ?? "" }

  static func read(_ bytes: Data, audio: Bool, codec: String) throws -> Self {
    guard bytes.count <= 4 * 1024 * 1024 else { throw LocalIndexIssue.invalid }
    let p = MovieBoxes(Data(bytes))
    guard let moov = try p.list(0, Int64(bytes.count)).first(where: { $0.kind == "moov" }) else { return Self() }
    for track in try p.children(moov) where track.kind == "trak" {
      let mdia = try p.one(track, "mdia")
      guard try p.number(p.one(mdia, "hdlr"), 8) == (audio ? 0x736f756e : 0x76696465) else { continue }
      let stsd = try p.one(p.one(p.one(mdia, "minf"), "stbl"), "stsd")
      let entries = try p.children(stsd, skip: 8)
      guard entries.count == 1, let entry = entries.first, try p.number(stsd, 4) == 1 else { return Self() }
      if audio {
        guard entry.kind == "ec-3", codec.lowercased() == "ec-3", try p.number(entry, 8, 2) == 0,
          let box = try p.children(entry, skip: 28).first(where: { $0.kind == "dec3" }) else { return Self() }
        // EC3SpecificBox has one variable-length entry per independent substream.
        var cursor = 2
        for _ in 0...Int(try p.number(box, 1, 1) & 7) {
          let dependent = try p.number(box, cursor + 2, 1) & 0x1e
          cursor += dependent == 0 ? 3 : 4
        }
        guard box.end - box.body >= cursor + 2, try p.number(box, cursor, 1) & 1 == 1 else { return Self() }
        let count = Int(try p.number(box, cursor + 1, 1))
        return Self(joc: count > 0 ? count : nil)
      }
      guard ["hvc1", "hev1", "dvh1", "dvhe", "av01"].contains(entry.kind) else { return Self() }
      let boxes = try p.children(entry, skip: 78)
      var result = Self()
      if let color = boxes.first(where: { $0.kind == "colr" }),
        [0x6e636c78, 0x6e636c63].contains(try p.number(color, 0)) {
        switch try p.number(color, 6, 2) {
        case 16: result.range = "PQ"
        case 18: result.range = "HLG"
        default: break
        }
      }
      if let dv = boxes.first(where: { ["dvvC", "dvcC"].contains($0.kind) }) {
        let raw = try p.number(dv, 2, 2), profile = raw >> 9, level = (raw >> 3) & 63
        if profile == 5 { result.range = "PQ" }
        if profile == 8, level > 0, raw & 5 == 5 {
          let base = try p.number(dv, 4, 1) >> 4
          if base == 1 || base == 4 {
            result.range = base == 4 ? "HLG" : "PQ"
            if codec.lowercased().hasPrefix("hvc1.") {
              result.supplemental = String(format: "dvh1.08.%02d/", Int(level)) + (base == 4 ? "db4h" : "db1p")
            }
          }
        }
      }
      return result
    }
    return Self()
  }
}

/// These are requests to libmpv. The display link and audio device still negotiate actual output.
enum MPVOutputPolicy {
  static let interpolationKey = "play.mpv.interpolation"
  static func blockReason(width: Int?, height: Int?, fps: Double?, hdr: Bool, speed: Double,
    picture: Bool, lowPower: Bool, hot: Bool, sync: Bool) -> String? {
    if hdr { return "HDR 视频" }
    guard let width, let height, min(width,height) > 0, max(width,height) <= 1920, min(width,height) <= 1080
    else { return "分辨率未知或超过 1080P" }
    guard let fps, [24.0,25.0,30.0].contains(where: { abs($0 - fps) < 0.1 }) else { return "源帧率不支持" }
    if speed != 1 { return "倍速播放" }
    if picture { return "画中画或后台播放" }
    if lowPower { return "低电量模式" }
    if hot { return "设备过热" }
    if !sync { return "需要显示同步重采样" }
    return nil
  }
  static func channels(dolby: Bool, speaker: Bool, bluetooth: Bool, maximum: Int) -> String {
    guard dolby else { return "auto-safe" }
    if speaker { return "stereo" }
    if bluetooth && maximum >= 6 { return "5.1,stereo" }
    return "auto-safe"
  }
}
