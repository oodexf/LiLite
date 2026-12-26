import Foundation

extension BiliAPI {
  /// Pass the recommendation account, including nil for guest. Preserve service ranking.
  func endRecommendations(_ bvid: String, owner: String?, excluding: Set<String> = []) async throws -> [Video] {
    guard !bvid.isEmpty, UserDefaults.standard.object(forKey: "detail.related") as? Bool ?? true else { return [] }
    let rows = try await read("/x/web-interface/archive/related", ["bvid": bvid],
      expectedAccount: owner ?? "", as: [Video].self)
    let filter = RecommendationFilter()
    var seen = excluding.union([bvid])
    try Task.checkCancellation()
    return rows.filter { !$0.bvid.isEmpty && filter.allows($0, from: .related) && seen.insert($0.bvid).inserted }
  }
}

extension PlayerNext {
  static func archive(mode: VideoRepeat, video: Video, cid: Int64, descendingParts: Bool = false,
    reversedSections: Set<Int64> = [], queue: Queue = .absent, related: [Video] = []) -> Self {
    let pages = (video.pages ?? []).map(\.cid)
    let entries = (video.ugc_season?.sections ?? []).flatMap { $0.ordered(reversedSections) }
      .compactMap { $0.playable(by: video.owner?.name)?.bvid }
    return archive(mode: mode, bvid: video.bvid, cid: cid, parts: descendingParts ? Array(pages.reversed()) : pages,
      collection: entries, queue: queue, related: related.map(\.bvid))
  }

  static func episode(mode: VideoRepeat, current: Int64, catalog: [SeasonInfo.Episode], queue: Queue = .absent) -> Self {
    episode(mode: mode, current: current, playable: catalog.filter(\.canRequestPlayback).map(\.id), queue: queue)
  }
}
