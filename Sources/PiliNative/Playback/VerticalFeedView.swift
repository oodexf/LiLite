import Combine
import SwiftUI

/// 竖屏刷视频 (#19, upstream 1.0.37): portrait videos from the recommendation feed, one per
/// page, swiped up and down. The page owns one `PlayerModel`; `VerticalFeed` (#61) picks, loads
/// and prefetches the videos. Tap pauses, double tap likes, a long press plays at 2× while held.
/// The right column has 赞、评论、分享 and the full video page; comments open in a half-height
/// drawer while the video keeps playing.
struct VerticalFeedView: View {
  static let key = "feed.verticalPager"
  /// A home card opens the pager: a portrait video (not a link to something else), with the
  /// setting on.
  static func opens(_ video: Video) -> Bool {
    guard video.isVertical == true, ArchiveNumber.av(video.bvid) != nil,
      UserDefaults.standard.object(forKey: key) as? Bool ?? true else { return false }
    let opensVideo = video.recommendationOpensVideo
      ?? video.recommendLink.flatMap(SharedLink.parse)?.opensVideoDetail ?? true
    return opensVideo
  }
  let seed: Video
  @StateObject private var host: Host
  @EnvironmentObject private var accounts: AccountContext
  @Environment(\.dismiss) private var dismiss
  @State private var position: Int?
  @State private var comments: Video?
  @State private var details: Video?
  @State private var liked: [String: Bool] = [:]
  @State private var likePulse = 0
  @State private var alert: String?
  @State private var fast = false
  @State private var started = false
  /// While the pager moves, every page (the current one too) shows its cover over the player.
  @State private var scrolling = false

  init(seed: Video) {
    self.seed = seed
    _host = StateObject(wrappedValue: Host(seed: seed))
  }

  /// Owns the page's player and feed, and passes on their changes: the page reads `ready`,
  /// `hasPlayed`, `index` and `videos`, and a nested object's changes do not reach it otherwise.
  @MainActor final class Host: ObservableObject {
    let model = PlayerModel()
    let feed: VerticalFeed
    private var relays: [AnyCancellable] = []
    init(seed: Video) {
      feed = VerticalFeed(player: model, seed: seed)
      relays = [
        model.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() },
        feed.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() },
      ]
    }
  }

  /// The player shows through the current page once it is drawing and the pager is still.
  private var pictureUp: Bool { host.model.ready && host.model.hasPlayed && !scrolling }

  var body: some View {
    let feed = host.feed
    // One player view behind the pager rather than one per page.
    ZStack {
      Color.black
      Theater(player: host.model.engine, overlay: AnyView(EmptyView()), showsControls: false)
        .allowsHitTesting(false)
      pager(feed)
    }
    .ignoresSafeArea()
    .background(Color.black)
    .overlay(alignment: .topLeading) {
      Button { dismiss() } label: {
        Image(systemName: "chevron.left").font(.system(size: 20, weight: .semibold))
          .foregroundStyle(.white).frame(width: 44, height: 44).contentShape(Rectangle())
          .shadow(color: .black.opacity(0.4), radius: 3)
      }.accessibilityLabel("返回").padding(.leading, 8)
    }
    .modifier(Lifecycle(view: self, feed: feed))
  }

  private func pager(_ feed: VerticalFeed) -> some View {
    ScrollView(.vertical) {
      LazyVStack(spacing: 0) {
        ForEach(Array(feed.videos.enumerated()), id: \.element.bvid) { i, video in
          page(video, index: i)
            .containerRelativeFrame([.horizontal, .vertical])
            .id(i)
        }
      }
      .scrollTargetLayout()
    }
    .scrollTargetBehavior(.paging)
    .scrollPosition(id: $position)
    .scrollIndicators(.hidden)
    .modifier(ScrollPhase(scrolling: $scrolling))
  }
  /// iOS 18 tells when the pager moves; before that the cover only follows the page change.
  private struct ScrollPhase: ViewModifier {
    @Binding var scrolling: Bool
    func body(content: Content) -> some View {
      if #available(iOS 18.0, *) {
        content.onScrollPhaseChange { _, phase in scrolling = phase.isScrolling }
      } else {
        content
      }
    }
  }

  /// The page's state and presentations, apart from `body` for the type checker.
  private struct Lifecycle: ViewModifier {
    let view: VerticalFeedView
    @ObservedObject var feed: VerticalFeed
    func body(content: Content) -> some View { view.lifecycle(content, feed) }
  }
  fileprivate func lifecycle(_ content: some View, _ feed: VerticalFeed) -> some View {
    content
    .overlay(alignment: .top) {
      if let error = feed.error {
        Text(error).font(.footnote).foregroundStyle(.white)
          .padding(.horizontal, 12).padding(.vertical, 6)
          .background(.black.opacity(0.6), in: Capsule()).padding(.top, 8)
      }
    }
    .toolbar(.hidden, for: .navigationBar)
    .toolbar(.hidden, for: .tabBar)
    .statusBarHidden(false)
    .preferredColorScheme(.dark)
    // Not `.task`: the zoom transition can make the page appear twice, and cancelling the first
    // task cancelled the player's load half way, leaving the first video black.
    .onAppear {
      if !started {
        started = true
        position = 0
        // Fill the pager while the first video loads, so the first swipe has somewhere to go.
        Task { await feed.more() }
      }
      // Also on coming back (from the full video page, or a transition that took the page
      // away for a moment): `select` does nothing while the video is already up.
      Task { await feed.select(feed.index) }
    }
    .onChange(of: position) { _, new in
      guard let new, new != feed.index || !host.model.showingVertical(feed.videos[new].bvid) else { return }
      Task { await feed.select(new) }
    }
    // Auto-advance (播完自动翻页) moves `feed.index`; follow it.
    .onChange(of: feed.index) { _, new in
      if position != new { withAnimation(.snappy) { position = new } }
    }
    // Release the player only when the page is really popped, as the video page does.
    .videoPageNavigation(stopOnDisappear: details == nil && comments == nil) {
      host.model.leavePlaybackPage()
    }
    .sheet(item: $comments) { video in
      commentDrawer(video)
    }
    .navigationDestination(item: $details) { video in
      DetailView(initial: video)
    }
    .alert("竖屏", isPresented: Binding(get: { alert != nil }, set: { if !$0 { alert = nil } })) {
      Button("好") {}
    } message: { Text(alert ?? "") }
  }

  @ViewBuilder private func page(_ video: Video, index: Int) -> some View {
    let model = host.model
    let current = index == host.feed.index
    ZStack {
      // The player is behind the pager; other pages, and this one until its video draws (or
      // while the pager moves), cover it. `ready` and `hasPlayed` reset with each load.
      if !current || !pictureUp {
        Color.black
        SiteThumbnail(url: video.cover) { $0.resizable().scaledToFit() } placeholder: { Color.black }
          .allowsHitTesting(false)
      } else {
        Color.clear
      }
      if current, model.ready, !model.playing, model.hasPlayed {
        Image(systemName: "play.fill").font(.system(size: 56)).foregroundStyle(.white.opacity(0.8))
          .allowsHitTesting(false).transition(.opacity)
      }
      if current, fast {
        Label("2 倍速播放中", systemImage: "forward.fill").font(.footnote.weight(.semibold))
          .foregroundStyle(.white).padding(.horizontal, 12).padding(.vertical, 6)
          .background(.black.opacity(0.5), in: Capsule())
          .frame(maxHeight: .infinity, alignment: .top).padding(.top, 70)
      }
    }
    .contentShape(Rectangle())
    .onTapGesture(count: 2) { if current { Task { await like(video, only: true) } } }
    .onTapGesture { if current, model.ready { model.toggle() } }
    .onLongPressGesture(minimumDuration: 0.4, maximumDistance: 12) {
    } onPressingChanged: { pressing in
      guard current, model.ready, model.playing || fast else { return }
      fast = pressing
      model.engine.rate = pressing ? 2 : 1
    }
    .overlay(alignment: .bottomTrailing) { actions(video).padding(.trailing, 10).padding(.bottom, 96) }
    .overlay(alignment: .bottomLeading) { caption(video).padding(.leading, 14).padding(.bottom, 44) }
    .overlay(alignment: .bottom) {
      if current { VerticalProgress(progress: model.progress, duration: model.duration, seek: model.seek) }
    }
  }

  private func actions(_ video: Video) -> some View {
    let on = liked[video.bvid] ?? false
    return VStack(spacing: 18) {
      if let mid = video.owner?.mid, mid > 0 {
        NavigationLink {
          CreatorSpace(mid: mid, name: video.owner?.name ?? "")
        } label: {
          SiteThumbnail(url: video.owner?.avatar) { $0.resizable().scaledToFill() } placeholder: {
            Color.gray.opacity(0.4)
          }
          .frame(width: 44, height: 44).clipShape(Circle())
          .overlay(Circle().strokeBorder(.white, lineWidth: 1.5))
        }.accessibilityLabel((video.owner?.name ?? "UP 主") + "的空间")
      }
      column(on ? "hand.thumbsup.fill" : "hand.thumbsup", count(video.stat?.like, plus: on), tint: on ? .pink : .white,
        label: on ? "取消点赞" : "点赞") { Task { await like(video, only: false) } }
        .keyframeAnimator(initialValue: CGFloat(1), trigger: likePulse) { v, s in v.scaleEffect(s) } keyframes: { _ in
          KeyframeTrack { CubicKeyframe(1.3, duration: 0.12); SpringKeyframe(1, duration: 0.35) }
        }
      column("text.bubble.fill", count(video.stat?.reply), label: "评论") { comments = video }
      if let url = URL(string: "https://www.bilibili.com/video/\(video.bvid)") {
        ShareLink(item: url, subject: Text(video.title)) {
          columnLabel("arrowshape.turn.up.right.fill", count(video.stat?.share), tint: .white)
        }.accessibilityLabel("分享")
      }
      column("rectangle.portrait.on.rectangle.portrait", "详情", label: "打开视频页") {
        host.model.engine.pause()
        details = video
      }
    }
  }
  private func column(_ symbol: String, _ text: String, tint: Color = .white, label: String,
    action: @escaping () -> Void) -> some View
  {
    Button(action: { TouchFeedback.light(); action() }) { columnLabel(symbol, text, tint: tint) }
      .buttonStyle(.plain).accessibilityLabel(label)
  }
  private func columnLabel(_ symbol: String, _ text: String, tint: Color) -> some View {
    VStack(spacing: 4) {
      Image(systemName: symbol).font(.system(size: 28)).foregroundStyle(tint)
      Text(text).font(.caption.weight(.medium)).foregroundStyle(.white).monospacedDigit()
    }
    .shadow(color: .black.opacity(0.45), radius: 3)
    .frame(minWidth: 48)
  }
  private func count(_ n: Int?, plus: Bool = false) -> String {
    guard let n, n > 0 else { return plus ? "1" : "" }
    return Int64(n + (plus ? 1 : 0)).formatted(.number.notation(.compactName))
  }
  private func caption(_ video: Video) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      if let name = video.owner?.name { Text("@" + name).font(.subheadline.weight(.semibold)) }
      Text(video.title).font(.subheadline).lineLimit(2)
    }
    .foregroundStyle(.white).shadow(color: .black.opacity(0.5), radius: 3)
    .frame(maxWidth: 280, alignment: .leading)
    .allowsHitTesting(false)
  }
  private func commentDrawer(_ video: Video) -> some View {
    NavigationStack {
      Group {
        if let aid = video.aid ?? ArchiveNumber.av(video.bvid) {
          Discussion(oid: aid, type: 1, owner: video.owner?.mid, intro: video.desc)
        } else {
          ContentUnavailableView("暂无评论", systemImage: "text.bubble")
        }
      }
      .navigationTitle("评论").navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("关闭") { comments = nil } }
      }
    }
    .presentationDetents([.fraction(0.68), .large])
    .presentationBackgroundInteraction(.enabled(upThrough: .fraction(0.68)))
  }
  /// Like (or, from the button, toggle the like) as the current account.
  @MainActor private func like(_ video: Video, only: Bool) async {
    guard let uid = accounts.state.active else { alert = "登录后才能点赞"; return }
    let next = only ? true : !(liked[video.bvid] ?? false)
    if only, liked[video.bvid] == true { likePulse &+= 1; return }
    guard let aid = video.aid ?? ArchiveNumber.av(video.bvid) else { return }
    do {
      let item = EngagementItem(bvid: video.bvid, aid: aid, episode: nil, copyright: video.copyright)
      let request = try PlaybackSocialRequest.like(item, on: next)
      try await BiliAPI.shared.submit(request.path, request.fields, expectedAccount: uid)
      liked[video.bvid] = next
      if next { likePulse &+= 1; TouchFeedback.light() }
    } catch { alert = error.localizedDescription }
  }
}

/// The thin progress line along the bottom; drag it to seek.
private struct VerticalProgress: View {
  @ObservedObject var progress: PlaybackProgress
  let duration: Double
  let seek: (Double) -> Void
  @State private var dragging: Double?
  var body: some View {
    GeometryReader { g in
      let value = dragging ?? (duration > 0 ? min(1, max(0, progress.seconds / duration)) : 0)
      ZStack(alignment: .leading) {
        Capsule().fill(.white.opacity(0.25))
        Capsule().fill(.white.opacity(0.9)).frame(width: g.size.width * value)
      }
      .frame(height: dragging == nil ? 2 : 6)
      .frame(maxHeight: .infinity, alignment: .bottom)
      .contentShape(Rectangle())
      .gesture(DragGesture(minimumDistance: 0).onChanged { v in
        dragging = min(1, max(0, v.location.x / max(1, g.size.width)))
      }.onEnded { _ in
        if let d = dragging, duration > 0 { seek(d * duration) }
        dragging = nil
      })
    }
    .frame(height: 28)
    .padding(.horizontal, 12).padding(.bottom, 14)
    .accessibilityElement().accessibilityLabel("播放进度")
  }
}

struct VerticalFeedSettingsRow: View {
  @AppStorage(VerticalFeedView.key) private var enabled = true
  var body: some View {
    SettingToggle(title: "竖屏视频进入竖屏模式", symbol: "rectangle.portrait.arrowtriangle.2.outward",
      color: .indigo, isOn: $enabled)
      .settingAnchor("ViewportSettings/竖屏视频进入竖屏模式")
  }
}
