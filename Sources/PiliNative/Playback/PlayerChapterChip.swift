import SwiftUI

/// 1.0.62: the current chapter over the player; tapping it opens the chapter list with thumbnails.
struct PlayerChapterChip: View {
  let model: PlayerModel
  @ObservedObject private var timeline: TimelineState
  @ObservedObject private var progress: PlaybackProgress
  let open: () -> Void
  init(model: PlayerModel, open: @escaping () -> Void) {
    self.model = model
    timeline = model.timeline
    progress = model.progress
    self.open = open
  }
  var body: some View {
    if let chapter = timeline.currentChapter(at: progress.seconds, duration: model.duration),
      let title = chapter.content?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
      Button(action: open) {
        HStack(spacing: 3) {
          Text(title).lineLimit(1)
          Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold))
        }
        .font(.system(size: 12, weight: .medium)).foregroundStyle(.white)
        .padding(.horizontal, 8).frame(height: 24)
        .background(.black.opacity(0.35), in: Capsule())
        .contentShape(Capsule())
      }
      .buttonStyle(.plain)
      .accessibilityLabel("当前章节：" + title)
      .transition(.opacity)
    }
  }
}
