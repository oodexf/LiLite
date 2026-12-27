import Foundation

struct PlayerButtonLayout: Codable, Equatable {
  static let key = "player.buttons"
  enum Surface: String, CaseIterable { case portrait, portraitFull, landscapeFull, verticalFeed }
  enum Button: String, Codable, CaseIterable {
    case play, previous, next, episodes, chapters, bullets, captions, quality, speed, fullscreen
    case rotate, lock, capture, pictureInPicture, airPlay, audio, share, more, sponsorMark
    case like, coin, favorite, replies, follow
  }
  struct Bar: Codable, Equatable {
    var buttons: [Button]
    var topRight: [Button] = []
  }
  // The defaults are what the player drew before the layout existed (frontend, #26).
  var portrait = Bar(buttons: [.play, .fullscreen])
  var portraitFull = Bar(buttons: [.play, .next, .quality, .episodes, .speed, .bullets, .pictureInPicture, .more, .lock])
  var landscapeFull = Bar(buttons: [.play, .next, .quality, .episodes, .speed, .airPlay, .bullets, .pictureInPicture,
    .capture, .captions, .more, .lock])
  var verticalFeed = Bar(buttons: [.follow, .like, .replies, .favorite, .coin, .share, .more])

  subscript(_ surface: Surface) -> Bar {
    get {
      switch surface {
      case .portrait: return portrait
      case .portraitFull: return portraitFull
      case .landscapeFull: return landscapeFull
      case .verticalFeed: return verticalFeed
      }
    }
    set {
      switch surface {
      case .portrait: portrait = newValue
      case .portraitFull: portraitFull = newValue
      case .landscapeFull: landscapeFull = newValue
      case .verticalFeed: verticalFeed = newValue
      }
    }
  }
  func validate() throws {
    for surface in Surface.allCases {
      let bar = self[surface], all = bar.buttons + bar.topRight
      let fullscreen = surface == .portraitFull || surface == .landscapeFull
      guard Set(all).count == all.count, fullscreen || bar.topRight.isEmpty,
        bar.topRight.allSatisfy({ [.like, .coin, .favorite].contains($0) }) else {
        throw ServiceError("播放器按钮重复或位置无效")
      }
    }
  }
  static func current(_ d: UserDefaults = .standard) -> Self {
    guard let bytes = d.data(forKey: key), let layout = try? JSONDecoder().decode(Self.self, from: bytes),
      (try? layout.validate()) != nil else { return Self() }
    return layout
  }
  func save(_ d: UserDefaults = .standard) throws {
    try validate()
    d.set(try JSONEncoder().encode(self), forKey: Self.key)
  }
}

enum PlayerHold {
  static let speedKey = "player.holdSpeed", verticalKey = "player.verticalHoldSpeed", lockKey = "player.holdLock"
  enum Lock: Int, CaseIterable { case off, swipeUp, dragToBottom }
  static func speed(vertical: Bool, defaults: UserDefaults = .standard) -> Double {
    let value = defaults.double(forKey: vertical ? verticalKey : speedKey)
    return Float(value).isFinite && Float(value) > 0 ? value : (vertical ? 2 : 3)
  }
  static func lock(_ defaults: UserDefaults = .standard) -> Lock {
    guard let n = defaults.object(forKey: lockKey) as? NSNumber, let raw = Int(exactly: n.doubleValue) else { return .off }
    return Lock(rawValue: raw) ?? .off
  }
}
