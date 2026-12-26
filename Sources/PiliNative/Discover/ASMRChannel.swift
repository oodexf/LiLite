import Foundation

extension BiliAPI {
  private func guestASMR(_ query: ASMRQuery, page: Int) async throws -> Page<Video> {
    var fields = ["platform": "ios", "mobi_app": "iphone", "build": "8430300",
      "keyword": query.term, "pn": String(page), "ps": "20", "duration": String(query.length.rawValue)]
    if query.sort != .relevance { fields["order"] = query.sort.rawValue }
    let response = try await mobileREST("/x/v2/search", fields, use: .role(.recommend), expectedAccount: "")
    guard let root = try JSONSerialization.jsonObject(with: response.data) as? [String: Any] else { throw ServiceError("搜索响应异常") }
    guard root["code"] as? Int == 0, let data = root["data"] as? [String: Any] else {
      throw ServiceError("暂时无法获取助眠频道（\(root["code"] as? Int ?? -1)）")
    }
    let rows = data["item"] as? [[String: Any]] ?? []
    let videos = rows.compactMap { item -> Video? in
      guard item["goto"] as? String == "av", let aid = SearchHit.num(item["param"]), aid > 0 else { return nil }
      var row = item
      row["aid"] = aid
      row["pic"] = item["cover"]
      if let time = item["duration"] as? String, time.range(of: #"^[0-9]{1,6}(:[0-5][0-9]){0,2}$"#, options: .regularExpression) == nil {
        row.removeValue(forKey: "duration")
      }
      return SearchHit.video(row)
    }
    return Page(items: videos, next: SearchHit.num(data["next"]).map { String($0) })
  }

  func asmr(_ query: ASMRQuery, page: Int = 1, owner: String?, excluding: Set<String> = []) async throws -> Page<Video> {
    guard (1...1000).contains(page), query.term.utf8.count <= 512 else { throw ServiceError("请检查频道搜索条件") }
    let filter = RecommendationFilter()
    var seen = excluding, next = page
    // Advance past empty filtered pages, without an unbounded run of requests.
    for _ in 0..<3 {
      try Task.checkCancellation()
      let result = owner == nil ? try await guestASMR(query, page: next) : try await findVideos(query.term, order: query.sort.rawValue, duration: query.length.rawValue,
        page: next, owner: owner ?? "")
      try Task.checkCancellation()
      let rows = result.items.filter { video in
        query.matches(seconds: video.duration) && query.accepts(title: video.title, description: video.desc) &&
          filter.includes(title: video.title, zone: video.tname, seconds: video.duration,
            views: video.stat?.view, likes: video.stat?.like, followed: video.is_followed == 1,
            creator: video.owner?.mid, source: .feed) && seen.insert(video.bvid).inserted
      }
      guard let cursor = result.next, let n = Int(cursor), n > next, n <= 1000 else {
        return Page(items: rows, next: nil)
      }
      if !rows.isEmpty { return Page(items: rows, next: cursor) }
      next = n
    }
    return Page(items: [], next: String(next))
  }
}
