import SwiftUI

// The player button layout (#26, closed-source 1.0.62 / 1.0.75) as the player and the editor use
// it. PlayerButtonLayout (`player.buttons`) holds, per surface, which buttons show and in what
// order; each button keeps its own place on the player (PlayerButtonLayout.Button.Region), and the
// order applies within that place.

extension PlayerButtonLayout.Surface {
  var title: String {
    switch self {
    case .portrait: "竖屏"
    case .portraitFull: "竖屏全屏"
    case .landscapeFull: "横屏全屏"
    case .verticalFeed: "竖屏刷视频"
    }
  }
  var fullscreen: Bool { self == .portraitFull || self == .landscapeFull }
  /// The surfaces the player draws today. 竖屏刷视频 joins once its page exists.
  static let editable: [Self] = [.portrait, .portraitFull, .landscapeFull]
  /// What the player can draw here, in the editor's order.
  var candidates: [PlayerButtonLayout.Button] {
    switch self {
    case .portrait:
      [.play, .previous, .next, .episodes, .bullets, .captions, .quality, .speed, .pictureInPicture, .airPlay,
       .fullscreen]
    case .portraitFull, .landscapeFull:
      [.play, .previous, .next, .quality, .episodes, .speed, .rotate, .airPlay, .bullets, .pictureInPicture,
       .capture, .captions, .more, .lock, .like, .coin, .favorite]
    case .verticalFeed:
      [.follow, .like, .replies, .favorite, .coin, .share, .more]
    }
  }
  /// Where the editor explains this surface.
  var note: String {
    switch self {
    case .portrait: "iPhone 竖着看视频时页面顶部的小播放器。横屏布局和 iPad 的播放器不受影响。"
    case .portraitFull: "竖屏视频全屏时（手机竖着）。"
    case .landscapeFull: "横屏全屏时。"
    case .verticalFeed: ""
    }
  }
}

extension PlayerButtonLayout.Button: Identifiable {
  var id: String { rawValue }
  var title: String {
    switch self {
    case .play: "播放 / 暂停"
    case .previous: "上一集"
    case .next: "下一集"
    case .episodes: "选集"
    case .chapters: "章节"
    case .bullets: "弹幕开关"
    case .captions: "字幕"
    case .quality: "画质"
    case .speed: "倍速"
    case .fullscreen: "全屏"
    case .rotate: "转屏"
    case .lock: "锁定"
    case .capture: "截图"
    case .pictureInPicture: "画中画"
    case .airPlay: "隔空播放"
    case .audio: "听视频"
    case .share: "分享"
    case .more: "更多"
    case .sponsorMark: "空降标记"
    case .like: "点赞"
    case .coin: "投币"
    case .favorite: "收藏"
    case .replies: "评论"
    case .follow: "关注"
    }
  }
  var symbol: String {
    switch self {
    case .play: "playpause.fill"
    case .previous: "backward.end.fill"
    case .next: "forward.end.fill"
    case .episodes: "list.bullet"
    case .chapters: "list.bullet.indent"
    case .bullets: "text.bubble"
    case .captions: "captions.bubble"
    case .quality: "4k.tv"
    case .speed: "gauge.with.dots.needle.67percent"
    case .fullscreen: "arrow.up.left.and.arrow.down.right"
    case .rotate: "rectangle.portrait.rotate"
    case .lock: "lock"
    case .capture: "camera"
    case .pictureInPicture: "pip.enter"
    case .airPlay: "airplayvideo"
    case .audio: "headphones"
    case .share: "square.and.arrow.up"
    case .more: "ellipsis.circle"
    case .sponsorMark: "flag"
    case .like: "hand.thumbsup"
    case .coin: "bitcoinsign.circle"
    case .favorite: "star"
    case .replies: "text.bubble"
    case .follow: "person.badge.plus"
    }
  }
  /// The place on the player.
  enum Region: CaseIterable {
    /// Left of the bottom row, with play.
    case leading
    /// Right of the bottom row.
    case trailing
    /// The fullscreen header's icons (inline, they join the bottom row's right).
    case header
    /// Not drawn in a row: the lock the fullscreen player offers once the controls hide.
    case edge
    var title: String {
      switch self {
      case .leading: "底栏左侧"
      case .trailing: "底栏右侧"
      case .header: "顶栏"
      case .edge: "其他"
      }
    }
  }
  func region(fullscreen: Bool) -> Region {
    switch self {
    case .play, .previous, .next: .leading
    case .bullets, .captions, .capture, .pictureInPicture, .airPlay, .more, .audio, .share, .sponsorMark:
      fullscreen ? .header : .trailing
    case .lock: .edge
    default: .trailing
    }
  }
  /// Like, coin and favourite can also sit in the fullscreen header's top right corner.
  var cornerCapable: Bool { [.like, .coin, .favorite].contains(self) }
}

extension PlayerButtonLayout {
  /// The stored layout (`player.buttons`), or the default.
  static func decode(_ data: Data) -> Self {
    guard !data.isEmpty, let layout = try? JSONDecoder().decode(Self.self, from: data),
      (try? layout.validate()) != nil else { return Self() }
    return layout
  }
  /// What `surface` draws in `region`, in order.
  func shown(_ surface: Surface, _ region: Button.Region) -> [Button] {
    self[surface].buttons.filter { $0.region(fullscreen: surface.fullscreen) == region }
  }
  func shows(_ surface: Surface, _ button: Button) -> Bool { self[surface].buttons.contains(button) }
}

/// The player decodes the stored layout once per change, not on every redraw.
@MainActor enum PlayerButtonLayoutCache {
  private static var last: (Data, PlayerButtonLayout)?
  static func layout(_ data: Data) -> PlayerButtonLayout {
    if let last, last.0 == data { return last.1 }
    let layout = PlayerButtonLayout.decode(data)
    last = (data, layout)
    return layout
  }
}

extension PlayerChromeSlots {
  /// The buttons an inline page (video, bangumi) offers the 竖屏 layout beside play and
  /// fullscreen: previous / next when it can step, 选集 when it has a list, the bullet switch,
  /// subtitles, quality, speed, picture in picture and AirPlay.
  @MainActor static func inlineButtons(
    model: PlayerModel, step: ((Bool) -> Void)?, episodes: AnyView?
  ) -> [PlayerButtonLayout.Button: AnyView] {
    var b: [PlayerButtonLayout.Button: AnyView] = [:]
    if let step {
      b[.previous] = AnyView(
        Button { TouchFeedback.light(); step(false) } label: { PlayerGlyph(symbol: "backward.end.fill", size: 17) }
          .accessibilityLabel("上一集"))
      b[.next] = AnyView(
        Button { TouchFeedback.light(); step(true) } label: { PlayerGlyph(symbol: "forward.end.fill", size: 17) }
          .accessibilityLabel("下一集"))
    }
    if let episodes { b[.episodes] = episodes }
    b[.bullets] = AnyView(InlineBulletSwitch(preferences: model.preferences))
    b[.captions] = AnyView(PlayerCaptionMenu(session: model.captions))
    b[.quality] = AnyView(PlayerQualityMenu(model: model))
    b[.speed] = AnyView(PlayerSpeedMenu(model: model))
    b[.pictureInPicture] = AnyView(PlayerPiPButton(player: model.engine))
    b[.airPlay] = AnyView(PlayerRoutePicker().frame(width: 40, height: 40).accessibilityLabel("隔空播放"))
    return b
  }
}

/// 弹 in the inline row: the session's bullet switch (the page's own setting).
private struct InlineBulletSwitch: View {
  @ObservedObject var preferences: PlayerSessionPreferences
  var body: some View {
    Button {
      TouchFeedback.light()
      preferences.bullets.toggle()
    } label: {
      PlayerBulletGlyph(on: preferences.bullets).frame(width: 40, height: 40)
    }
    .accessibilityLabel(preferences.bullets ? "关闭弹幕" : "开启弹幕")
  }
}
