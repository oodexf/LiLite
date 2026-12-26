import Foundation

enum RegionResolverPolicy {
  typealias Map = [String: Any]
  /// -10403 alone also covers platform, account and other restrictions.
  static func areaDenied(_ body: Data) -> Bool {
    guard let root = try? JSONSerialization.jsonObject(with: body) as? Map,
      let code = root["code"] as? Int, !EpisodePlayPayload.preview(body) else { return false }
    let payload = root["data"] as? Map ?? root["result"] as? Map ?? [:]
    let info = payload["video_info"] as? Map ?? [:]
    let reason = payload["not_playable_reason"] as? Map ?? info["not_playable_reason"] as? Map
    let limited = [payload, info, payload["rights"] as? Map ?? [:]].contains {
      ($0["area_limit"] as? Int) == 1 || ($0["area_limit"] as? String) == "1"
    }
    guard code != 0 || reason != nil || limited else { return false }
    guard ![-101, -111, -352, -412, -429].contains(code) else { return false }
    for row in [payload, info, payload["arc"] as? Map ?? [:]] {
      if row["dash"] != nil || row["durl"] != nil || row["drm_info"] != nil ||
        EpisodeCachePolicy.flag(row["is_drm"]) == true { return false }
    }
    let message = [reason?["message"] as? String, root["message"] as? String]
      .compactMap { $0 }.joined(separator: " ")
    if ["会员", "付费", "购买", "登录", "平台", "版权到期", "试看", "DRM"].contains(where: message.contains) { return false }
    return limited || [
      "所在地区暂不支持播放", "所在地区暂时无法观看", "所在地区暂时不可观看", "所在地区无法观看", "所在地区不可观看", "您所在的地区不可观看",
      "所在地区暂不可观看", "所在地区无法播放", "仅限港澳台地区", "仅限台湾地区", "仅限港澳地区",
      "所在的地区无法观看", "所在地区暂不支持观看", "所在地區無法觀看", "所在區域無法觀看"
    ].contains(where: message.contains)
  }

  static func mediaURL(_ raw: String) -> Bool {
    guard raw.utf8.count <= 16384, !raw.contains("\\"), !raw.contains(where: { $0.isWhitespace }),
      let c = URLComponents(string: raw), c.scheme?.lowercased() == "https", c.user == nil, c.password == nil,
      c.fragment == nil, c.port == nil || c.port == 443, let host = c.host?.lowercased(),
      c.url?.host?.lowercased() == host, !c.path.isEmpty,
      !(c.queryItems ?? []).contains(where: { ["access_key", "sessdata", "cookie"].contains($0.name.lowercased()) })
    else { return false }
    guard host.split(separator: ".", omittingEmptySubsequences: false).allSatisfy({ label in
      !label.isEmpty && label.utf8.count <= 63 && label.first != "-" && label.last != "-" &&
        label.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }
    }) else { return false }
    return host == "upos-hz-mirrorakam.akamaized.net" || ["bilivideo.com", "bilivideo.cn", "acgvideo.com"].contains {
      host == $0 || host.hasSuffix("." + $0)
    }
  }

  static func validated(_ bytes: Data, episode: Int64, cid: Int64) throws -> EpisodePlayPayload.Info {
    guard let root = try JSONSerialization.jsonObject(with: bytes) as? Map,
      let payload = root["data"] as? Map ?? root["result"] as? Map else { throw ServiceError("解析失败") }
    for row in [payload, payload["video_info"] as? Map ?? [:], payload["arc"] as? Map ?? [:]] {
      for (key, expected) in [("ep_id", episode), ("cid", cid)] {
        if let value = row[key], String(describing: value) != String(expected) { throw ServiceError("分集不匹配") }
      }
    }
    let envelope = try EpisodePlayPayload(bytes, legacy: true)
    guard case .play(let info) = envelope.route, !info.preview else { throw ServiceError("无可用线路") }
    let streams = (info.dash?.video ?? []) + (info.dash?.audio ?? [])
    let parts = info.durl ?? []
    guard streams.allSatisfy({ ([$0.baseUrl] + ($0.backupUrl ?? [])).allSatisfy(mediaURL) }),
      parts.allSatisfy({ ([$0.url] + ($0.backup_url ?? [])).allSatisfy(mediaURL) }) else {
      throw ServiceError("播放地址无效")
    }
    if info.dash?.video.isEmpty != false { _ = try info.legacy.parts }
    return info
  }
}
