import Foundation

/// The two feeds use unrelated opaque offsets. Keep the page number local to the opus feed.
struct GuestSpaceOpus {
  typealias Map = [String: Any]
  static let path = "/x/polymer/web-dynamic/v1/opus/feed/space"
  private static let prefix = "guest-opus:"
  let page: Int
  let offset: String

  init?(cursor: String?) {
    guard let cursor, !cursor.isEmpty else { page = 1; offset = ""; return }
    guard cursor.hasPrefix(Self.prefix) else { return nil }
    let parts = cursor.dropFirst(Self.prefix.count).split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
    guard parts.count == 2, let n = Int(parts[0]), n > 1, n < Int.max, !parts[1].isEmpty else { return nil }
    page = n
    offset = String(parts[1])
  }

  func fields(mid: Int64) -> [String: String] {
    ["host_mid": String(mid), "page": String(page), "offset": offset, "type": "all", "web_location": "333.1387"]
  }

  func next(_ data: Map) -> String? {
    guard data["has_more"] as? Bool == true, let value = data["offset"] as? String,
      !value.isEmpty, value != offset else { return nil }
    return Self.prefix + String(page + 1) + ":" + value
  }

  // Opus summaries use the same detail IDs as DynamicCard. Don't fetch each detail individually.
  static func cards(_ data: Map, mid: Int64, name: String? = nil, face: String? = nil) -> [Map] {
    var seen = Set<String>()
    return (data["items"] as? [Map] ?? []).compactMap { row -> Map? in
      guard let id = row["opus_id"] as? String, let number = UInt64(id), number > 0,
        seen.insert(id).inserted else { return nil }
      let author = row["author"] as? Map
      var profile: Map = ["mid": mid, "name": name ?? author?["name"] as? String ?? "UP 主 · UID \(mid)"]
      profile["face"] = face ?? author?["face"] as? String
      profile["pub_time"] = row["pub_time"] as? String
      var opus: Map = [:]
      let text = row["content"] as? String ?? ""
      opus["summary"] = ["text": text.isEmpty ? "图文" : text]
      if let cover = row["cover"] as? Map { opus["pics"] = [cover] }
      var modules: Map = ["module_author": profile,
        "module_dynamic": ["major": ["type": "MAJOR_TYPE_OPUS", "opus": opus]]]
      if let like = (row["stat"] as? Map)?["like"] { modules["module_stat"] = ["like": ["count": like]] }
      return ["id_str": id, "modules": modules]
    }
  }
}
