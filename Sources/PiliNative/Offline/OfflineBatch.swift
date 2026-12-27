import Foundation

struct OfflineBatchResult {
  var added: [OfflineChoice] = []
  var skipped: [OfflineChoice] = []
  var failed: [OfflineChoice: String] = [:]
}

extension Downloads {
  func status(bvid: String, cid: Int64, owner: String, audioOnly: Bool = false) -> OfflineStatus {
    var item = OfflineVideo(bvid: bvid, cid: cid, title: "", part: "")
    item.audioOnly = audioOnly
    return OfflineStatus(existing(item, owner: owner)?.phase)
  }

  /// Ordered, account-bound requests. Cancellation leaves already queued items intact.
  func addBatch(_ choices: [OfflineChoice], quality: Int? = nil, audioQuality: Int? = nil,
    owner: String, extras: Bool = true, audioOnly: Bool = false,
    collection: (id: Int64, title: String, order: [String: Int])? = nil
  ) async throws -> OfflineBatchResult {
    await readyIndex()
    guard !indexUnavailable else { throw ServiceError("缓存清单不可用，请重新读取") }
    var result = OfflineBatchResult()
    var last: ArchiveCacheDetails?
    for choice in OfflineChoice.unique(choices) {
      try Task.checkCancellation()
      guard (try await AccountJar.shared.current(.role(.video))?.id ?? "") == owner else {
        throw ServiceError("视频账号已切换")
      }
      let bv = choice.bvid, cid = choice.cid
      if status(bvid: bv, cid: cid, owner: owner, audioOnly: audioOnly) != .missing {
        result.skipped.append(choice)
        continue
      }
      do {
        guard cid > 0, ArchiveNumber.av(bv) != nil else { throw ServiceError("无效的分集") }
        if last?.bvid != bv { last = try await BiliAPI.shared.offlineArchiveDetails(bv, owner: owner) }
        guard let detail = last else { throw ServiceError("无法取得稿件信息") }
        try detail.authorize(bv, cid: cid)
        try Task.checkCancellation()
        let pages = detail.pages ?? []
        let video = Video(aid: detail.aid, bvid: bv, title: detail.title ?? bv, pic: detail.pic ?? "",
          owner: nil, stat: nil, duration: detail.duration, desc: nil, cid: detail.cid,
          pages: pages.map { .init(cid: $0.cid, duration: $0.duration, page: $0.page ?? 1, part: $0.part ?? "") })
        var group: (id: Int64, title: String, order: Int)?
        if let collection {
          guard let order = collection.order[bv], (0..<10_000_000).contains(order) else {
            throw ServiceError("缺少合集顺序")
          }
          group = (collection.id, collection.title, order * 100_000 + (pages.firstIndex { $0.cid == cid } ?? 0))
        }
        if status(bvid: bv, cid: cid, owner: owner, audioOnly: audioOnly) != .missing {
          result.skipped.append(choice)
          continue
        }
        if let message = await add(video, cid: cid, quality: quality, audioQuality: audioQuality,
          owner: owner, extras: extras, audioOnly: audioOnly, collection: group) {
          result.failed[choice] = message
        } else { result.added.append(choice) }
      } catch {
        try Task.checkCancellation()
        result.failed[choice] = error.localizedDescription
      }
    }
    try Task.checkCancellation()
    return result
  }
}

extension BiliAPI {
  /// The embedded ugc_season can be truncated. Read all public archives in catalogue order.
  func offlineSeason(mid: Int64, seasonID: Int64, owner: String) async throws -> [Video] {
    guard mid > 0, seasonID > 0 else { throw ServiceError("无效的合集") }
    let owners = CreatorQueueOwners(try await AccountJar.shared.presentedState())
    guard owners.video == owner else { throw ServiceError("视频账号已切换") }
    let scope = CreatorArchiveScope(source: .season(mid, seasonID), title: "合集", order: "pubdate",
      reverse: false, tid: 0, special: nil, term: "", owners: owners)
    var rows = [Video](), seen = Set<String>(), page = 1
    while true {
      try Task.checkCancellation()
      let result = try await CreatorArchiveCatalog.page(scope, page)
      guard CreatorQueueOwners(try await AccountJar.shared.presentedState()) == owners else {
        throw ServiceError("账号已切换")
      }
      let fresh = result.videos.filter { seen.insert($0.bvid).inserted }
      if fresh.isEmpty && (result.more || (result.total ?? 0) > rows.count) {
        throw ServiceError("合集列表未完整返回，请刷新")
      }
      rows += fresh
      if !result.more { return rows }
      page += 1
    }
  }
}
