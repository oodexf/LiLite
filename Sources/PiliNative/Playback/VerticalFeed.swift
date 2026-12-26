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
  private var page = 1, loading = false, active = true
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
      await self.select(next)
      return self.index == next ? .advanced : .failed
    }
  }

  func more() async {
    guard active, !loading else { return }
    loading = true
    defer { loading = false }
    do {
      var seen = Set(videos.map(\.bvid))
      let policy = RecommendationFilter()
      // Bound empty/filtered batches even though the recommendation API never ends.
      for _ in 0..<3 {
        let batch = try await BiliAPI.shared.recommendations(page, mobile: true, screen: MobileFeed.screenEdges())
        guard active, !Task.isCancelled else { return }
        page += 1
        let candidates = batch.items.filter {
          $0.isVertical != false && $0.recommendationOpensVideo != false && ArchiveNumber.av($0.bvid) != nil
            && policy.allows($0, from: .mobileFeed) && !seen.contains($0.bvid)
        }
        // Only cards the feed labels 竖屏 say so up front; the rest need their dimensions, as
        // the home grid looks them up (`FeedModel.resolveDimensions`).
        let resolved = await Self.resolveDimensions(candidates)
        guard active, !Task.isCancelled else { return }
        let fresh = resolved.filter { $0.isVertical == true && seen.insert($0.bvid).inserted }
        if !fresh.isEmpty { videos += fresh; error = nil; break }
      }
    } catch { if active && !Task.isCancelled { self.error = error.localizedDescription } }
  }

  nonisolated private static func resolveDimensions(_ videos: [Video]) async -> [Video] {
    await withTaskGroup(of: (Int, VideoDimensions?).self) { group in
      for (i, v) in videos.enumerated() where v.isVertical == nil {
        group.addTask {
          let size = await FeedDimensions.shared.lookup(bvid: v.bvid, cid: v.cid) {
            try await BiliAPI.shared.read("/x/player/pagelist", ["bvid": v.bvid],
              as: [VideoDimensions.Page].self)
          }
          return (i, size)
        }
      }
      var out = videos
      for await (i, size) in group { if let size { out[i].dimension = size } }
      return out
    }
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
        videos[position] = video
        index = position
        await player.load(video.bvid, cid: cid, aid: video.aid, start: 0, playNow: true,
          mediaTitle: .init(title: video.title, artist: video.owner?.name, cover: httpsURL(video.pic)),
          vertical: prepared[video.bvid])
      }
      guard active, token == selection, !Task.isCancelled else { return }
      warmup = Task { [weak self] in
        guard let self else { return }
        if self.videos.count - position < 3 { await self.more() }
        guard !Task.isCancelled, self.active, self.selection == token else { return }
        await self.prepare(after: position)
      }
    } catch { if token == selection && active && !Task.isCancelled { self.error = error.localizedDescription } }
  }

  private func prepare(after position: Int) async {
    let range = VerticalPolicy.upcoming(after: position, count: videos.count)
    prepared = prepared.filter { VerticalPolicy.fresh($0.value.started) }
    if prepared.count > 6 { prepared = prepared.filter { key, _ in range.contains { videos[$0].bvid == key } } }
    let path = MediaNetwork.shared.monitor.currentPath
    guard !path.isConstrained, !path.isExpensive else { return }
    for i in range {
      do {
        try Task.checkCancellation()
        let owner = try await AccountJar.shared.current(.role(.video))?.id ?? ""
        let bv = videos[i].bvid
        var entry: VerticalPreparation
        if let hit = prepared[bv], hit.owner == owner { entry = hit }
        else {
          let video = try await ArchiveDetailPrefetch.shared.detail(bv)
          try Task.checkCancellation()
          guard let cid = video.cid ?? video.pages?.first?.cid, cid > 0 else { continue }
          videos[i] = video
          let started = Date()
          let formats = try await BiliAPI.shared.formats(bv, cid: cid, expectedAccount: owner)
          try Task.checkCancellation()
          guard !formats.isPreview else { continue }
          entry = VerticalPreparation(owner: owner, cid: cid, formats: formats, started: started)
          prepared[bv] = entry
        }
        // mpv reads the original CDN URL itself. Only the DASH bridge can reuse byte ranges.
        guard i == position + 1, player.engine.engineKind == .avplayer, entry.prefixes.isEmpty,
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
