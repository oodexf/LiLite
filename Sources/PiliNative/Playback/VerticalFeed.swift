import Foundation
import Combine

struct VerticalPreparation {
  let owner: String, cid: Int64, formats: DashFormats
  let started: Date
  var prefixes: [URL: Data] = [:]

  mutating func warm(_ stream: DashStream, audio: Bool, reference: URL) async throws {
    guard let url = stream.routes(audio: audio).first else { return }
    let count = audio ? 256 * 1024 : 1536 * 1024
    var request = URLRequest(url: url)
    MediaClientIdentity.expected(for: url).apply(to: &request, reference: reference)
    request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
    request.setValue("bytes=0-\(count - 1)", forHTTPHeaderField: "Range")
    request.allowsExpensiveNetworkAccess = false
    request.allowsConstrainedNetworkAccess = false
    let transport = RangeTransport()
    defer { transport.close() }
    prefixes[url] = try await transport.read(request, limit: count, acceptsShortResource: true)
  }
}

/// One player per pager. The presenting detail page retains its model during a handoff.
@MainActor final class VerticalFeed: ObservableObject {
  let player: PlayerModel
  @Published private(set) var videos: [Video]
  @Published private(set) var index = 0
  @Published private(set) var error: String?
  @Published var mode: VideoRepeat = .order { didSet { if active { player.verticalMode = mode } } }
  private var page = 1, active = true
  private var loading: UUID?
  private var selection = UUID()
  private var warmup: Task<Void, Never>?
  private var prepared: [String: VerticalPreparation] = [:]
  private let previousEnd: ((VideoRepeat, () -> Bool) async -> NextPlayback)?

  init(player: PlayerModel, seed: Video) {
    self.player = player
    videos = [seed]
    previousEnd = player.queueEnd
    player.verticalMode = mode
    player.queueEnd = { [weak self] mode, valid in
      guard let self, self.active else { return .end }
      if self.index + 1 == self.videos.count { await self.more() }
      guard valid(), self.active else { return .end }
      guard let next = mode.after(self.index, in: Array(self.videos.indices)) else { return .end }
      let target = self.videos[next].bvid
      await self.select(next)
      return self.videos[self.index].bvid == target ? .advanced : .failed
    }
  }

  private var recommendations: (videos: [Video], index: Int, page: Int)?
  private var uploads: CreatorPlaybackCursor?
  @Published private(set) var uploadsError: String?
  @Published private(set) var uploadMID: Int64?
  @Published private(set) var hasPrevious = false
  @Published private(set) var hasMore = true
  private var firstPage = 0, lastPage = 0
  private var locating = UUID()

  /// Keep the current player and callbacks. Commit the new source only after matching the BV.
  @discardableResult func useUploads(mid: Int64) async -> Bool {
    guard active else { return false }
    let seed = videos[index], token = UUID(), current = selection
    locating = token
    uploadsError = nil
    func valid() -> Bool { active && locating == token && selection == current && !Task.isCancelled }
    do {
      guard mid > 0 else { throw ServiceError("无效的 UP 主编号") }
      guard let aid = ArchiveNumber.av(seed.bvid) else { throw ServiceError("无效的视频编号") }
      let owners = CreatorQueueOwners(try await AccountJar.shared.presentedState())
      let scope = CreatorArchiveScope(source: .uploads(mid), title: "投稿", order: "pubdate",
        reverse: false, tid: 0, special: nil, term: "", owners: owners)
      let cursor = CreatorPlaybackCursor(scope, type: 1, desc: true, sort: scope.sortField, reportable: false)
      let result = try await cursor.get(CreatorPlaybackCursor.centre, anchor: aid, initial: true)
      guard valid() else { return false }
      var rows = VerticalPolicy.unique(result.videos, excluding: [], id: \.bvid)
      guard let position = rows.firstIndex(where: { $0.bvid == seed.bvid }) else {
        throw ServiceError("投稿列表中找不到当前视频")
      }
      warmup?.cancel()
      selection = UUID()
      if uploads == nil { recommendations = (videos, index, page) }
      loading = nil
      prepared.removeAll()
      rows[position] = videos[index]
      uploads = cursor
      uploadMID = mid
      firstPage = result.number
      lastPage = result.number
      hasPrevious = result.prior
      hasMore = result.later
      videos = rows
      index = position
      error = nil
      schedulePreparation()
      return true
    } catch { if valid() { uploadsError = error.localizedDescription } }
    return false
  }

  /// Also invalidate a pending lookup when the user swipes back before it finishes.
  func leaveUploads() {
    guard active else { return }
    locating = UUID()
    uploadsError = nil
    guard let saved = recommendations else { return }
    warmup?.cancel()
    selection = UUID()
    prepared.removeAll()
    let current = videos[index]
    recommendations = nil
    uploads = nil
    uploadMID = nil
    hasPrevious = false
    hasMore = true
    page = saved.page
    videos = VerticalPolicy.restoring(saved.videos, at: saved.index, current: current, id: \.bvid)
    index = saved.index
    error = nil
    schedulePreparation()
  }

  func previous() async { await extendUploads(before: true) }

  func jump(to bvid: String) async {
    if let position = videos.firstIndex(where: { $0.bvid == bvid }) { await select(position) }
  }

  private func extendUploads(before: Bool) async {
    guard active, let cursor = uploads, before ? hasPrevious : hasMore else { return }
    let pn = before ? firstPage - 1 : lastPage + 1
    do {
      let result = try await cursor.get(pn)
      guard active, !Task.isCancelled, uploads === cursor,
        pn == (before ? firstPage - 1 : lastPage + 1) else { return }
      let fresh = VerticalPolicy.unique(result.videos, excluding: videos, id: \.bvid)
      if before {
        firstPage = pn
        hasPrevious = result.prior
        videos.insert(contentsOf: fresh, at: 0)
        index += fresh.count
      } else {
        lastPage = pn
        hasMore = result.later
        videos += fresh
      }
      error = nil
    } catch { if active && uploads === cursor && !Task.isCancelled { self.error = error.localizedDescription } }
  }

  private func schedulePreparation() {
    let token = selection
    warmup = Task { [weak self] in
      guard let self, self.active, !Task.isCancelled else { return }
      if self.videos.count - self.index < 3 { await self.more() }
      guard !Task.isCancelled, self.active, self.selection == token else { return }
      await self.prepare(after: self.index)
    }
  }

  func more() async {
    if uploads != nil { await extendUploads(before: false); return }
    guard active, loading == nil else { return }
    let request = UUID()
    loading = request
    defer { if loading == request { loading = nil } }
    do {
      var seen = Set(videos.map(\.bvid))
      let policy = RecommendationFilter()
      // Bound empty/filtered batches even though the recommendation API never ends.
      for _ in 0..<3 {
        let batch = try await BiliAPI.shared.recommendations(page, mobile: true, screen: MobileFeed.screenEdges())
        guard active, !Task.isCancelled else { return }
        guard loading == request else { return }
        page += 1
        let fresh = batch.items.filter {
          $0.isVertical == true && $0.recommendationOpensVideo != false && ArchiveNumber.av($0.bvid) != nil
            && policy.allows($0, from: .mobileFeed) && seen.insert($0.bvid).inserted
        }
        if !fresh.isEmpty { videos += fresh; error = nil; break }
      }
    } catch { if active && loading == request && !Task.isCancelled { self.error = error.localizedDescription } }
  }

  func select(_ position: Int) async {
    guard active, videos.indices.contains(position) else { return }
    let token = UUID()
    selection = token
    warmup?.cancel()
    error = nil
    do {
      let card = videos[position]
      if position != index || !player.showingVertical(card.bvid) {
        let video = prepared[card.bvid] == nil ? try await ArchiveDetailPrefetch.shared.detail(card.bvid) : card
        guard let cid = video.cid ?? video.pages?.first?.cid, cid > 0 else { throw ServiceError("没有可播放的分 P") }
        guard active, token == selection, !Task.isCancelled else { return }
        guard let position = videos.firstIndex(where: { $0.bvid == card.bvid }) else { return }
        videos[position] = video
        index = position
        await player.load(video.bvid, cid: cid, aid: video.aid, start: 0, playNow: true,
          mediaTitle: .init(title: video.title, artist: video.owner?.name, cover: httpsURL(video.pic)),
          vertical: prepared[video.bvid])
      }
      guard active, token == selection, !Task.isCancelled else { return }
      schedulePreparation()
    } catch { if token == selection && active && !Task.isCancelled { self.error = error.localizedDescription } }
  }

  private func prepare(after position: Int) async {
    let range = VerticalPolicy.upcoming(after: position, count: videos.count)
    prepared = prepared.filter { VerticalPolicy.fresh($0.value.started) }
    if prepared.count > 6 { prepared = prepared.filter { key, _ in range.contains { videos[$0].bvid == key } } }
    let path = MediaNetwork.shared.monitor.currentPath
    guard !path.isConstrained, !path.isExpensive else { return }
    for (offset, bv) in videos[range].map(\.bvid).enumerated() {
      do {
        try Task.checkCancellation()
        let owner = try await AccountJar.shared.current(.role(.video))?.id ?? ""
        var entry: VerticalPreparation
        if let hit = prepared[bv], hit.owner == owner { entry = hit }
        else {
          let video = try await ArchiveDetailPrefetch.shared.detail(bv)
          try Task.checkCancellation()
          guard let cid = video.cid ?? video.pages?.first?.cid, cid > 0 else { continue }
          guard let i = videos.firstIndex(where: { $0.bvid == bv }) else { continue }
          videos[i] = video
          let started = Date()
          let formats = try await BiliAPI.shared.formats(bv, cid: cid, expectedAccount: owner)
          try Task.checkCancellation()
          guard !formats.isPreview else { continue }
          entry = VerticalPreparation(owner: owner, cid: cid, formats: formats, started: started)
          prepared[bv] = entry
        }
        // mpv reads the original CDN URL itself. Only the DASH bridge can reuse byte ranges.
        guard offset == 0, player.engine.engineKind == .avplayer, entry.prefixes.isEmpty,
          let ref = URL(string: "https://www.bilibili.com/video/\(bv)/") else { continue }
        let streams = entry.formats.video.filter { PlaybackOption.supportsVideo($0, engine: .avplayer) }
        if let q = VerticalPolicy.quality(streams.map(\.id)),
          let stream = PlaybackOption.chooseVideo(streams.filter { $0.id == q }, engine: .avplayer) {
          try? await entry.warm(stream, audio: false, reference: ref)
        }
        try Task.checkCancellation()
        if let audio = PlaybackOption.chooseAudio(entry.formats.audio ?? []) {
          try? await entry.warm(audio, audio: true, reference: ref)
        }
        try Task.checkCancellation()
        prepared[bv] = entry
      } catch { continue }
    }
  }

  @discardableResult func handoff() -> Video {
    if active {
      active = false
      warmup?.cancel()
      prepared.removeAll()
      player.verticalMode = nil
      player.queueEnd = previousEnd
    }
    return videos[index]
  }
}
