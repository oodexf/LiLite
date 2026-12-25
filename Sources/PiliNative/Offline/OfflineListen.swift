import SwiftUI

extension ListenTrack {
  /// A cached part for 听视频. The queue fills in the uploader and the part list when it can reach
  /// the network; offline it plays the local audio under the cached title.
  init(offline v: OfflineVideo) {
    bvid = v.bvid
    cid = v.cid
    artist = ""
    cover = v.cover ?? ""
    title = v.part.isEmpty || v.part == v.title ? v.title : "\(v.title) · \(v.part)"
  }
}

/// Audio-only caches play in 听视频, never in the video player (#1).
@MainActor enum OfflineListen {
  /// Queues the finished audio-only parts of `rows` in their order and starts with `first`.
  static func start(_ first: OfflineVideo, in rows: [OfflineVideo]) {
    let audio = rows.filter { $0.isAudioOnly && $0.phase == .saved }
    let queue = ListenQueue.shared
    for v in audio.isEmpty ? [first] : audio { queue.add(ListenTrack(offline: v)) }
    let track = ListenTrack(offline: first)
    queue.add(track)
    queue.start(track, within: track.id, local: true)
  }
}

/// 听视频 over the offline list, closed with 关闭 like the video page's.
struct OfflineListenSheet: View {
  let close: () -> Void
  var body: some View {
    PiliNavigationStack {
      ListenView().toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("关闭", action: close) }
      }
    }
  }
}
