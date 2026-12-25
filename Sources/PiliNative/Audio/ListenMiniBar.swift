import SwiftUI

/// How many 听视频 pages are on screen. The mini bar keeps out of their way.
@MainActor final class ListenPresence: ObservableObject {
  static let shared = ListenPresence()
  @Published private(set) var pages = 0
  func appear() { pages += 1 }
  func disappear() { pages = max(0, pages - 1) }
}

/// 听视频 over the current page, closed with 关闭 (the mini bar and offline caches open it).
struct ListenSheet: View {
  let close: () -> Void
  var body: some View {
    PiliNavigationStack {
      ListenView().toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("关闭", action: close) }
      }
    }
  }
}

/// The 听视频 mini bar (upstream 1.0.75): cover, title, play or pause, and ✕ to stop. Tapping it
/// opens 听视频.
struct ListenMiniBar: View {
  @ObservedObject private var queue = ListenQueue.shared
  @ObservedObject private var progress = ListenQueue.shared.progress
  /// In the tab bar's inline accessory slot: smaller cover, no ✕ and no progress line.
  var inline = false
  let open: () -> Void
  var body: some View {
    if let t = queue.current {
      HStack(spacing: 10) {
        SiteThumbnail(url: httpsURL(t.cover)) { $0.resizable().scaledToFill() } placeholder: {
          Color.secondary.opacity(0.15)
        }
        .frame(width: inline ? 28 : 40, height: inline ? 28 : 40)
        .clipShape(RoundedRectangle(cornerRadius: inline ? 6 : 8, style: .continuous))
        VStack(alignment: .leading, spacing: 1) {
          Text(t.title).font(.subheadline.weight(.medium)).lineLimit(1)
          if !inline, let line = queue.issue ?? (t.artist.isEmpty ? nil : t.artist) {
            Text(line).font(.caption).foregroundStyle(queue.issue == nil ? Color.secondary : .red)
              .lineLimit(1)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        Group {
          if queue.loading {
            ProgressView().frame(width: 36, height: 36)
          } else {
            Button {
              TouchFeedback.light()
              queue.playing ? queue.pause() : queue.resume()
            } label: {
              Image(systemName: queue.playing ? "pause.fill" : "play.fill").font(.system(size: 18))
                .frame(width: 36, height: 36).contentShape(Rectangle())
            }.accessibilityLabel(queue.playing ? "暂停" : "播放")
          }
          if !inline {
            Button {
              TouchFeedback.light()
              queue.stop()
            } label: {
              Image(systemName: "xmark").font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 32, height: 36).contentShape(Rectangle())
            }.accessibilityLabel("结束收听")
          }
        }.buttonStyle(.plain)
      }
      .padding(.leading, inline ? 10 : 8).padding(.trailing, 4).padding(.vertical, inline ? 0 : 7)
      .overlay(alignment: .bottom) {
        if !inline, queue.duration > 0 {
          GeometryReader { g in
            Capsule().fill(Color.accentColor)
              .frame(width: g.size.width * min(1, max(0, progress.seconds / queue.duration)))
          }
          .frame(height: 2).padding(.horizontal, 14)
        }
      }
      .contentShape(Rectangle())
      .onTapGesture(perform: open)
      .accessibilityElement(children: .contain)
      .accessibilityAction(named: "打开听视频", open)
    }
  }
}

/// Whether the mini bar should be up: something is queued and no 听视频 page is showing.
@MainActor private func miniBarWanted(_ queue: ListenQueue, _ presence: ListenPresence) -> Bool {
  queue.current != nil && presence.pages == 0
}

/// Where tab bars have no accessory slot to hold it (iPad, iOS before 26.1), the mini bar floats
/// over the bottom of each column as a safe-area inset, so lists end above it (2.0.1: on iPad it
/// floats at the bottom). It steps aside while the keyboard is up.
struct ListenMiniBarFloating: ViewModifier {
  let open: () -> Void
  @ObservedObject private var queue = ListenQueue.shared
  @ObservedObject private var presence = ListenPresence.shared
  @State private var keyboard = false
  func body(content: Content) -> some View {
    let shown = miniBarWanted(queue, presence) && !keyboard
    content.safeAreaInset(edge: .bottom, spacing: 0) {
      if shown {
        ListenMiniBar(open: open)
          .piliGlass(in: RoundedRectangle(cornerRadius: 18, style: .continuous), interactive: true)
          .shadow(color: .black.opacity(0.12), radius: 10, y: 3)
          .frame(maxWidth: 520)
          .padding(.horizontal, 16).padding(.bottom, 8)
          .transition(.move(edge: .bottom).combined(with: .opacity))
      }
    }
    .animation(.snappy(duration: 0.3), value: shown)
    .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
      keyboard = true
    }
    .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
      keyboard = false
    }
  }
}

/// iPhone on iOS 26.1+: the mini bar in the tab bar's bottom accessory, inline beside the
/// minimized tab bar.
@available(iOS 26.1, *)
struct ListenMiniBarAccessory: ViewModifier {
  let open: () -> Void
  @ObservedObject private var queue = ListenQueue.shared
  @ObservedObject private var presence = ListenPresence.shared
  func body(content: Content) -> some View {
    content.tabViewBottomAccessory(isEnabled: miniBarWanted(queue, presence)) {
      AccessoryContent(open: open)
    }
  }
  private struct AccessoryContent: View {
    let open: () -> Void
    @Environment(\.tabViewBottomAccessoryPlacement) private var placement
    var body: some View { ListenMiniBar(inline: placement == .inline, open: open) }
  }
}

enum ListenMiniBarPlacement {
  /// The tab bar accessory exists (iOS 26.1) and suits only the iPhone's bottom tab bar.
  @MainActor static var accessory: Bool {
    guard #available(iOS 26.1, *) else { return false }
    return UIDevice.current.userInterfaceIdiom == .phone
  }
}
