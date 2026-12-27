import SwiftUI
import UIKit

/// What a page shows when its video finishes (#26, closed-source 1.0.76):
/// - the end screen, when nothing plays next (recommendations, replay, share; fullscreen adds the
///   creator and the action row);
/// - the 10-second "next" card, when the next part, collection entry, episode or queue row (稍后再看,
///   播放列表) would start while the reader is in the comments or down the intro. Watching the
///   player, it starts at once.
///
/// Its own object, so the countdown ticking re-renders only the card, never the page.
@MainActor final class PlayerEnding: ObservableObject {
  struct UpNext: Identifiable, Equatable {
    let id = UUID()
    /// "下一P", "合集下一集", "下一集", "稍后再看 · 下一条".
    let heading: String
    let title: String
    let cover: URL?
    let seconds: Int
  }
  /// The video whose end screen is up; cleared when playback starts again or the video changes.
  @Published private(set) var finished: String?
  @Published private(set) var recommendations: [Video] = []
  @Published private(set) var loadingRecommendations = false
  /// A bangumi episode's end screen: shows like this one, in place of `recommendations`.
  @Published private(set) var shows: [SeasonRelatedPage.Item] = []
  @Published private(set) var upNext: UpNext?
  /// Share of the countdown left, 1 → 0.
  @Published private(set) var remaining = 1.0
  /// The comments tab is the one showing under the player.
  var commentsShown = false
  /// How far the list under the player is scrolled down (0 at the top).
  private(set) var listOffset: CGFloat = 0
  private var scrolledAt: TimeInterval = 0
  private var pending: CheckedContinuation<Bool, Never>?
  private var ticker: Task<Void, Never>?
  private var loader: Task<Void, Never>?
  /// Reading below the player rather than watching it.
  var reading: Bool { commentsShown || listOffset > 44 }
  /// Whether `confirm` would wait on a card rather than go on at once. A queue reads its next
  /// row ahead (CloudPlaybackList.previewNext) only then.
  func asks(fullscreen: Bool) -> Bool { !fullscreen && reading }

  func scrolled(to offset: CGFloat) {
    listOffset = max(0, offset)
    scrolledAt = ProcessInfo.processInfo.systemUptime
  }

  // MARK: End screen

  /// Shows the end screen for `bvid` and reads its recommendations once.
  func finish(_ bvid: String, owner: String?, excluding: Set<String> = []) {
    guard !bvid.isEmpty else { return }
    if finished != bvid { finished = bvid }
    // Read once per video: replaying and finishing again keeps the same row.
    guard recommendationsFor != bvid else { return }
    loader?.cancel()
    recommendationsFor = bvid
    recommendations = []
    loadingRecommendations = true
    loader = Task { [weak self] in
      let rows = (try? await BiliAPI.shared.endRecommendations(bvid, owner: owner, excluding: excluding)) ?? []
      guard let self, !Task.isCancelled, self.recommendationsFor == bvid else { return }
      self.recommendations = Array(rows.prefix(12))
      self.loadingRecommendations = false
      self.loader = nil
    }
  }
  private var recommendationsFor: String?
  func dismissFinished() { if finished != nil { finished = nil } }

  /// `finished` for a bangumi episode (episodes have a BV of their own, so not the bvid).
  static func episodeKey(_ id: Int64) -> String { "ep\(id)" }
  /// Shows the end screen for episode `id` and reads the shows related to `show` once
  /// (`/pgc/season/web/related/recommend`, as the intro's 相关推荐).
  func finishEpisode(_ id: Int64, show: Int64?) {
    guard id > 0 else { return }
    let key = Self.episodeKey(id)
    if finished != key { finished = key }
    guard let show, show > 0, showsFor != show else { return }
    loader?.cancel()
    showsFor = show
    shows = []
    loadingRecommendations = true
    loader = Task { [weak self] in
      let page = try? await BiliAPI.shared.read(
        "/pgc/season/web/related/recommend", ["season_id": String(show)], as: SeasonRelatedPage.self)
      guard let self, !Task.isCancelled, self.showsFor == show else { return }
      self.shows = Array((page?.season ?? []).filter { $0.id > 0 && $0.id != show }.prefix(12))
      self.loadingRecommendations = false
      self.loader = nil
    }
  }
  private var showsFor: Int64?

  // MARK: Next card

  /// Waits on the card while the reader is below the player; true to go on to the next video.
  /// Fullscreen, or watching the player, it goes on at once.
  func confirm(_ card: UpNext, fullscreen: Bool) async -> Bool {
    resolve(false)
    guard card.seconds > 0, !fullscreen, reading else { return true }
    remaining = 1
    upNext = card
    return await withCheckedContinuation { c in
      pending = c
      ticker = Task { [weak self] in await self?.count(card) }
    }
  }
  func playNow() { resolve(true) }
  func cancelNext() { resolve(false) }
  /// The page left or the video changed.
  func reset() {
    resolve(false)
    loader?.cancel(); loader = nil
    loadingRecommendations = false
    recommendationsFor = nil
    if !recommendations.isEmpty { recommendations = [] }
    showsFor = nil
    if !shows.isEmpty { shows = [] }
    dismissFinished()
  }
  private func resolve(_ go: Bool) {
    ticker?.cancel(); ticker = nil
    if upNext != nil { upNext = nil }
    let c = pending
    pending = nil
    c?.resume(returning: go)
  }
  /// Counts down in tenths. Paused while the list moves (滑动) or the app is in the background.
  private func count(_ card: UpNext) async {
    let total = Double(card.seconds)
    var left = total
    while left > 0 {
      do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
      guard upNext?.id == card.id else { return }
      let still = ProcessInfo.processInfo.systemUptime - scrolledAt > 0.6
      guard still, UIApplication.shared.applicationState == .active else { continue }
      left -= 0.1
      remaining = max(0, left / total)
    }
    resolve(true)
  }
}

extension PlayerEnding.UpNext {
  static func part(_ page: Video.Part, of video: Video) -> Self {
    .init(heading: "下一P", title: "P\(page.page) \(page.part)",
      cover: page.first_frame.flatMap(httpsURL) ?? video.cover,
      seconds: PlayerNext.part(page.cid).countdownSeconds ?? 0)
  }
  static func collection(_ video: Video) -> Self {
    .init(heading: "合集下一集", title: video.title, cover: video.cover,
      seconds: PlayerNext.collection(video.bvid).countdownSeconds ?? 0)
  }
  static func episode(_ episode: SeasonInfo.Episode) -> Self {
    .init(heading: "下一集", title: episode.label, cover: episode.cover.flatMap(httpsURL),
      seconds: PlayerNext.episode(episode.id).countdownSeconds ?? 0)
  }
  /// The next row of 稍后再看 or a playlist; `list` is its name.
  static func queue(_ entry: CloudEntry, list: String) -> Self {
    .init(heading: list.isEmpty ? "下一条" : list + " · 下一条", title: entry.title, cover: entry.queueCover,
      seconds: PlayerNext.queue(entry.id).countdownSeconds ?? 0)
  }
}

/// What a library queue (稍后再看, a favourites folder, 播放列表) plays next, read ahead without
/// moving to it; nil when the queue would stop, restart the same row or could not tell.
typealias CloudPeek = @MainActor (VideoRepeat) async -> PlayerEnding.UpNext?

/// The card over the page while the next video waits: cover, title, a ring that runs down, and
/// 取消 / 立即播放.
struct UpNextCard: View {
  @ObservedObject var ending: PlayerEnding
  var body: some View {
    ZStack {
      if let card = ending.upNext { content(card) }
    }
    .animation(.snappy(duration: 0.3), value: ending.upNext?.id)
  }
  private func content(_ card: PlayerEnding.UpNext) -> some View {
      HStack(spacing: 12) {
        SiteThumbnail(url: card.cover) { $0.resizable().scaledToFill() } placeholder: {
          Color.secondary.opacity(0.2)
        }
        .frame(width: 96, height: 54)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay {
          CountdownRing(progress: ending.remaining,
            seconds: Int((ending.remaining * Double(card.seconds)).rounded(.up)))
        }
        VStack(alignment: .leading, spacing: 3) {
          Text(card.heading).font(.caption).foregroundStyle(.secondary)
          Text(card.title).font(.subheadline.weight(.semibold)).lineLimit(2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        VStack(spacing: 6) {
          Button("立即播放") { ending.playNow() }
            .font(.footnote.weight(.semibold)).piliGlassButton(prominent: true)
          Button("取消") { ending.cancelNext() }
            .font(.footnote).piliGlassButton()
        }
        .controlSize(.small)
      }
      .padding(10)
      .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
      .shadow(color: .black.opacity(0.18), radius: 12, y: 4)
      // Clear of the comments' compose button in the bottom corner.
      .padding(.horizontal, 12).padding(.bottom, 68)
      .transition(.move(edge: .bottom).combined(with: .opacity))
      .accessibilityElement(children: .contain)
      .accessibilityLabel("\(card.heading)：\(card.title)")
  }
}

private struct CountdownRing: View {
  let progress: Double
  let seconds: Int
  var body: some View {
    ZStack {
      Color.black.opacity(0.35)
      Circle().stroke(.white.opacity(0.3), lineWidth: 3).frame(width: 30, height: 30)
      Circle().trim(from: 0, to: progress).stroke(.white, style: .init(lineWidth: 3, lineCap: .round))
        .rotationEffect(.degrees(-90)).frame(width: 30, height: 30)
        .animation(.linear(duration: 0.1), value: progress)
      Text("\(seconds)").font(.caption.weight(.bold)).monospacedDigit().foregroundStyle(.white)
    }
    .accessibilityLabel("\(seconds) 秒后播放")
  }
}

/// The end screen over a finished video. Inline: recommendations, 重播 · 立即播放 · 分享.
/// Fullscreen also has the creator with 关注 and the action row (点赞, 不喜欢, 投币, 收藏).
struct ArchiveEndScreen: View {
  @ObservedObject var ending: PlayerEnding
  let video: Video
  var fullscreen = false
  var engagement: EngagementItem? = nil
  let replay: () -> Void
  let open: (Video) -> Void
  var body: some View {
    if ending.finished == video.bvid {
      EndScreenFrame(fullscreen: fullscreen) {
        EndScreenInline(
          heading: ending.recommendations.isEmpty ? "已播完" : "推荐视频", ending: ending,
          hasRow: !ending.recommendations.isEmpty
        ) {
          recommendationRow(width: 112, titleLines: 1)
        } actions: {
          EndScreenButton(title: "重播", symbol: "arrow.counterclockwise", action: replay)
          if let first = ending.recommendations.first {
            EndScreenButton(title: "立即播放", symbol: "play.fill") { open(first) }
          }
          shareButton
        }
      } full: {
        EndScreenFull(ending: ending, rowTitle: "推荐视频",
          hasRow: !ending.recommendations.isEmpty || ending.loadingRecommendations
        ) {
          if let owner = video.owner {
            SiteThumbnail(url: owner.avatar) { $0.resizable().scaledToFill() } placeholder: {
              Color.white.opacity(0.15)
            }
            .frame(width: 40, height: 40).clipShape(Circle())
            Text(owner.name ?? "UP 主").font(.headline).lineLimit(1)
            if let mid = owner.mid { CreatorQuickRelation(mid: mid) }
          }
        } actions: {
          EndScreenButton(title: "重播", symbol: "arrow.counterclockwise", action: replay)
          if let engagement { EndScreenEngagement(item: engagement) }
          shareButton
        } row: {
          recommendationRow(width: 168, titleLines: 2)
        }
      }
    }
  }
  private var shareURL: URL? { ArchiveSharePoint.archive(video.bvid, page: nil) }

  @ViewBuilder private func recommendationRow(width: CGFloat, titleLines: Int) -> some View {
    EndScreenRow(items: ending.recommendations, loading: ending.loadingRecommendations, width: width) { item in
      Button { open(item) } label: {
        EndScreenCard(cover: item.cover, title: item.title, corner: item.duration.flatMap { $0 > 0 ? Self.clock($0) : nil },
          width: width, titleLines: titleLines)
      }
      .buttonStyle(PlayerPressStyle())
      .accessibilityLabel(item.title)
    }
  }

  @ViewBuilder private var shareButton: some View {
    if let url = shareURL {
      EndScreenShare { ArchiveShareButtons(normal: url, title: video.title, cover: video.cover) { url } }
    }
  }

  static func clock(_ seconds: Int) -> String {
    let h = seconds / 3600, m = seconds / 60 % 60, s = seconds % 60
    return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%02d:%02d", m, s)
  }
}

/// A bangumi episode's end screen, when nothing plays next (#26): shows like this one (as the
/// intro's 相关推荐), 重播, 下一集 when the catalog has one (the order stops after each episode), and
/// 分享. Fullscreen also has the show's title with 追番 and the episode's action row.
struct EpisodeEndScreen: View {
  @ObservedObject var ending: PlayerEnding
  let episode: SeasonInfo.Episode
  var show: String? = nil
  var showID: Int64? = nil
  var showType: Int? = nil
  var fullscreen = false
  /// The catalog's next playable episode.
  var next: SeasonInfo.Episode? = nil
  let replay: () -> Void
  let playNext: (SeasonInfo.Episode) -> Void
  let open: (SeasonRelatedPage.Item) -> Void
  var body: some View {
    if ending.finished == PlayerEnding.episodeKey(episode.id) {
      EndScreenFrame(fullscreen: fullscreen) {
        EndScreenInline(
          heading: ending.shows.isEmpty ? "已播完" : "相关推荐", ending: ending, hasRow: !ending.shows.isEmpty
        ) {
          showRow(width: 112, titleLines: 1)
        } actions: {
          actions()
        }
      } full: {
        EndScreenFull(ending: ending, rowTitle: "相关推荐",
          hasRow: !ending.shows.isEmpty || ending.loadingRecommendations
        ) {
          VStack(alignment: .leading, spacing: 2) {
            Text(show ?? episode.label).font(.headline).lineLimit(1)
            if show != nil { Text(episode.label).font(.caption).foregroundStyle(.white.opacity(0.7)).lineLimit(1) }
          }
          if let showID { SeasonFollowButton(id: showID, type: showType) }
        } actions: {
          actions(engagement: true)
        } row: {
          showRow(width: 168, titleLines: 2)
        }
      }
    }
  }
  @ViewBuilder private func actions(engagement: Bool = false) -> some View {
    EndScreenButton(title: "重播", symbol: "arrow.counterclockwise", action: replay)
    if let next {
      EndScreenButton(title: "下一集", symbol: "forward.end.fill") { playNext(next) }
    }
    if engagement {
      EndScreenEngagement(item: .init(bvid: episode.bvid, aid: episode.aid, episode: episode.id, copyright: 1))
    }
    if let url = ArchiveSharePoint.episode(episode.id) {
      EndScreenShare {
        ArchiveShareButtons(normal: url, title: [show, episode.label].compactMap { $0 }.joined(separator: " "),
          cover: episode.cover.flatMap(httpsURL), kind: .season) { url }
      }
    }
  }
  private func showRow(width: CGFloat, titleLines: Int) -> some View {
    EndScreenRow(items: ending.shows, loading: ending.loadingRecommendations, width: width) { item in
      Button { open(item) } label: {
        EndScreenCard(
          cover: (item.new_ep?.cover ?? item.cover).flatMap(httpsURL), title: item.title ?? "",
          corner: item.rating?.score.flatMap { $0 > 0 ? $0.formatted(.number.precision(.fractionLength(1))) + "分" : nil }
            ?? item.new_ep?.index_show,
          width: width, titleLines: titleLines)
      }
      .buttonStyle(PlayerPressStyle())
      .accessibilityLabel(item.title ?? "番剧")
    }
  }
}

// MARK: End screen parts

/// Black over the picture, white type; inline or fullscreen.
private struct EndScreenFrame<Inline: View, Full: View>: View {
  let fullscreen: Bool
  @ViewBuilder let inline: Inline
  @ViewBuilder let full: Full
  var body: some View {
    Group {
      if fullscreen { full } else { inline }
    }
    .foregroundStyle(.white)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(.black.opacity(0.86))
    .transition(.opacity)
  }
}

/// The inline player: heading and ✕, the row when there is room, then the buttons.
private struct EndScreenInline<Row: View, Actions: View>: View {
  let heading: String
  @ObservedObject var ending: PlayerEnding
  let hasRow: Bool
  @ViewBuilder let row: Row
  @ViewBuilder let actions: Actions
  var body: some View {
    GeometryReader { g in
      let roomy = g.size.height >= 180
      VStack(spacing: roomy ? 10 : 6) {
        HStack {
          Text(heading).font(.system(size: 13, weight: .semibold)).foregroundStyle(.white.opacity(0.85))
          Spacer()
          EndScreenClose(ending: ending)
        }
        .padding(.leading, 44)
        if roomy || hasRow { row }
        Spacer(minLength: 0)
        HStack(spacing: 26) { actions }
      }
      .padding(.horizontal, 12).padding(.top, 6).padding(.bottom, 10)
      .frame(width: g.size.width, height: g.size.height)
    }
  }
}

/// Fullscreen: who made it (or the show) and ✕, the action row, then the recommendations.
private struct EndScreenFull<Header: View, Actions: View, Row: View>: View {
  @ObservedObject var ending: PlayerEnding
  let rowTitle: String
  let hasRow: Bool
  @ViewBuilder let header: Header
  @ViewBuilder let actions: Actions
  @ViewBuilder let row: Row
  var body: some View {
    VStack(spacing: 18) {
      HStack(spacing: 10) {
        header
        Spacer()
        EndScreenClose(ending: ending)
      }
      HStack(alignment: .top, spacing: 14) { actions }
      Spacer(minLength: 0)
      if hasRow {
        VStack(alignment: .leading, spacing: 8) {
          Text(rowTitle).font(.system(size: 14, weight: .semibold)).foregroundStyle(.white.opacity(0.85))
          row
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      }
    }
    .padding(.horizontal, 48).padding(.vertical, 28)
  }
}

/// A row of cards, or a spinner while it loads.
private struct EndScreenRow<Item: Identifiable, Card: View>: View {
  let items: [Item]
  let loading: Bool
  let width: CGFloat
  @ViewBuilder let card: (Item) -> Card
  var body: some View {
    if items.isEmpty {
      if loading {
        ProgressView().tint(.white).frame(maxWidth: .infinity, minHeight: width * 9 / 16)
      }
    } else {
      ScrollView(.horizontal, showsIndicators: false) {
        HStack(alignment: .top, spacing: 10) {
          ForEach(items) { card($0) }
        }
      }
      .scrollClipDisabled()
    }
  }
}

private struct EndScreenCard: View {
  let cover: URL?
  let title: String
  /// Bottom right on the cover: the duration, or a show's score.
  var corner: String?
  let width: CGFloat
  let titleLines: Int
  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      Rectangle().fill(.white.opacity(0.12))
        .overlay {
          SiteThumbnail(url: cover) { $0.resizable().scaledToFill() } placeholder: { Color.clear }
        }
        .overlay(alignment: .bottomTrailing) {
          if let corner, !corner.isEmpty {
            Text(corner).font(.system(size: 10, weight: .medium)).monospacedDigit()
              .padding(.horizontal, 4).padding(.vertical, 1)
              .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 3))
              .padding(4)
          }
        }
        .frame(width: width, height: width * 9 / 16)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
      Text(title).font(.system(size: 12)).lineLimit(titleLines)
        .multilineTextAlignment(.leading)
        .frame(width: width, alignment: .leading)
    }
    .contentShape(Rectangle())
  }
}

private struct EndScreenClose: View {
  let ending: PlayerEnding
  var body: some View {
    Button { ending.dismissFinished() } label: {
      Image(systemName: "xmark").font(.system(size: 15, weight: .semibold))
        .frame(width: 32, height: 32).contentShape(Rectangle())
    }
    .buttonStyle(PlayerPressStyle()).accessibilityLabel("关闭结束页")
  }
}

private struct EndScreenButton: View {
  let title: String
  let symbol: String
  let action: () -> Void
  var body: some View {
    Button(action: action) { EndScreenLabel(title: title, symbol: symbol) }
      .buttonStyle(PlayerPressStyle()).accessibilityLabel(title)
  }
}

private struct EndScreenShare<Buttons: View>: View {
  @ViewBuilder let buttons: Buttons
  var body: some View {
    Menu { buttons } label: { EndScreenLabel(title: "分享", symbol: "square.and.arrow.up") }
      .menuStyle(.button).buttonStyle(PlayerPressStyle())
      .accessibilityLabel("分享")
  }
}

/// 点赞, 不喜欢, 投币, 收藏 as the fullscreen action row draws them, grouped in one pill.
private struct EndScreenEngagement: View {
  let item: EngagementItem
  var body: some View {
    EngagementBar(item: item).environment(\.engagementCompact, true)
      .padding(.horizontal, 6).frame(height: 40)
      .background(.white.opacity(0.16), in: Capsule())
  }
}

private struct EndScreenLabel: View {
  let title: String
  let symbol: String
  var body: some View {
    VStack(spacing: 4) {
      Image(systemName: symbol).font(.system(size: 19, weight: .medium))
        .frame(width: 40, height: 40)
        .background(.white.opacity(0.16), in: Circle())
      Text(title).font(.system(size: 11))
    }
    .foregroundStyle(.white)
    .contentShape(Rectangle())
  }
}
