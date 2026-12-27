import AVFoundation
import Combine
import SwiftUI

enum PlaybackEngineKind: String, CaseIterable {
  case mpv
  case avplayer
  static let key = "player.engine"
  static var selected: Self { Self(rawValue: UserDefaults.standard.string(forKey: key) ?? "") ?? .mpv }
  var title: String { self == .mpv ? "mpv" : "AVPlayer" }
}

/// Shared transport and clock contract. System-only surfaces unwrap AVPlayer at their boundary.
@MainActor protocol PlaybackEngine: AnyObject {
  var engineKind: PlaybackEngineKind { get }
  var playbackItem: AnyObject? { get }
  var playbackDuration: Double { get }
  var playbackSize: CGSize { get }
  var playbackReady: Bool { get }
  var playbackBuffers: [ClosedRange<Double>] { get }
  var itemPublisher: AnyPublisher<AnyObject?, Never> { get }
  var statePublisher: AnyPublisher<Void, Never> { get }
  var rate: Float { get set }
  var defaultRate: Float { get set }
  var presentationVolume: Float { get set }
  var isMuted: Bool { get set }
  var isExternalPlaybackActive: Bool { get }
  var timeControlStatus: AVPlayer.TimeControlStatus { get }
  func currentTime() -> CMTime
  func play()
  func pause()
  func playImmediately(atRate rate: Float)
  func seek(to time: CMTime, toleranceBefore: CMTime, toleranceAfter: CMTime, completionHandler: @escaping (Bool) -> Void)
  func addPeriodicTimeObserver(forInterval interval: CMTime, queue: DispatchQueue?, using block: @escaping (CMTime) -> Void) -> Any
  func removeTimeObserver(_ observer: Any)
}

extension PlaybackEngine {
  var supportsSystemVideo: Bool { engineKind == .avplayer }
  var nativePlayer: AVPlayer? { self as? AVPlayer }
  func seek(to time: CMTime) {
    seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero) { _ in }
  }
  func seek(to time: CMTime, toleranceBefore: CMTime, toleranceAfter: CMTime) {
    seek(to: time, toleranceBefore: toleranceBefore, toleranceAfter: toleranceAfter) { _ in }
  }
  func seek(to time: CMTime, toleranceBefore: CMTime, toleranceAfter: CMTime) async -> Bool {
    await withCheckedContinuation { continuation in
      seek(to: time, toleranceBefore: toleranceBefore, toleranceAfter: toleranceAfter) {
        continuation.resume(returning: $0)
      }
    }
  }
}

extension AVPlayer: PlaybackEngine {
  var engineKind: PlaybackEngineKind { .avplayer }
  var playbackItem: AnyObject? { currentItem }
  var playbackDuration: Double { currentItem?.duration.seconds ?? 0 }
  var playbackSize: CGSize { currentItem?.presentationSize ?? .zero }
  var playbackReady: Bool { currentItem?.status == .readyToPlay }
  var playbackBuffers: [ClosedRange<Double>] {
    let span = currentItem.flatMap(PlaybackItemSpan.span(of:))
    return (currentItem?.loadedTimeRanges ?? []).compactMap {
      let range = $0.timeRangeValue
      var start = max(0, range.start.seconds)
      var end = range.end.seconds
      if let span {
        start = max(start, span.lowerBound)
        end = min(end, span.upperBound)
      }
      return start.isFinite && end.isFinite && end > start ? start...end : nil
    }
  }
  var itemPublisher: AnyPublisher<AnyObject?, Never> {
    publisher(for: \.currentItem).map { $0 as AnyObject? }.eraseToAnyPublisher()
  }
  var statePublisher: AnyPublisher<Void, Never> {
    Publishers.MergeMany([
      publisher(for: \.rate).map { _ in () }.eraseToAnyPublisher(),
      publisher(for: \.defaultRate).map { _ in () }.eraseToAnyPublisher(),
      publisher(for: \.timeControlStatus).map { _ in () }.eraseToAnyPublisher(),
      publisher(for: \.isExternalPlaybackActive).map { _ in () }.eraseToAnyPublisher(),
    ]).eraseToAnyPublisher()
  }
}

struct PlaybackEnginePicker: View {
  @AppStorage(PlaybackEngineKind.key) private var selected = PlaybackEngineKind.mpv.rawValue
  var body: some View {
    Picker("播放器内核", selection: $selected) {
      ForEach(PlaybackEngineKind.allCases, id: \.self) { Text($0.title).tag($0.rawValue) }
    }
  }
}

/// One checked row per engine with what it is for under the name, as the original's choice lists.
struct PlaybackEngineSettings: View {
  @AppStorage(PlaybackEngineKind.key) private var selected = PlaybackEngineKind.mpv.rawValue
  var body: some View {
    List {
      Section {
        ForEach(PlaybackEngineKind.allCases, id: \.self) { kind in
          Button {
            TouchFeedback.light()
            selected = kind.rawValue
          } label: {
            HStack(spacing: 12) {
              SettingsRowLabel(title: kind.title, symbol: kind == .mpv ? "film.stack" : "play.rectangle", color: kind == .mpv ? .purple : .blue)
              Spacer(minLength: 8)
              if selected == kind.rawValue {
                Image(systemName: "checkmark").font(.body.weight(.semibold)).foregroundStyle(.tint)
              }
            }.contentShape(Rectangle())
          }.buttonStyle(.plain)
        }
      } footer: {
        Text("mpv 与原版同款内核，支持更多解码格式与倍速；AVPlayer 为系统播放器，另支持隔空播放。两种内核均支持画中画与投屏，重新进入视频后生效。")
      }
    }.navigationTitle("播放器内核")
  }
}

/// An item replaced by the same media at the same time (PlayerModel moving between the bridge's
/// HLS and its file-based movie) is still the same playback for anything that compares items:
/// a held speed boost waiting to restore the rate, the viewport's zoom and fit, a resume after a
/// sheet. Every replacement keeps the item its chain began with, which stands for all of them.
@MainActor enum PlaybackItemSuccession {
  private static let roots = NSMapTable<AnyObject, AnyObject>.weakToStrongObjects()
  static func record(_ old: AnyObject, _ new: AnyObject) { roots.setObject(root(of: old), forKey: new) }
  static func root(of item: AnyObject) -> AnyObject { roots.object(forKey: item) ?? item }
  static func identity(_ item: AnyObject?) -> ObjectIdentifier? { item.map { ObjectIdentifier(root(of: $0)) } }
  static func same(_ a: AnyObject?, _ b: AnyObject?) -> Bool {
    guard let a, let b else { return false }
    return root(of: a) === root(of: b)
  }
}

/// The part of an item's timeline that holds media. A movie built over a window of the fragments
/// fills the rest with empty edits, which AVFoundation reports as loaded.
@MainActor enum PlaybackItemSpan {
  private final class Span {
    let range: ClosedRange<Double>
    init(_ range: ClosedRange<Double>) { self.range = range }
  }
  private static let spans = NSMapTable<AnyObject, Span>.weakToStrongObjects()
  static func set(_ item: AnyObject, _ range: ClosedRange<Double>) { spans.setObject(Span(range), forKey: item) }
  static func span(of item: AnyObject) -> ClosedRange<Double>? { spans.object(forKey: item)?.range }
}
