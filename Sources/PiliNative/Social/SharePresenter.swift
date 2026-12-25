import SwiftUI

/// Presents the system share sheet from UIKit. A SwiftUI `.sheet` hung on a menu item goes away
/// with the menu, so share actions inside menus present from the top view controller instead;
/// on iPad the sheet is a popover anchored to the middle of the window.
@MainActor enum SharePresenter {
  static func present(_ payload: SharePayload) {
    let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
    guard let scene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first,
      let window = scene.windows.first(where: \.isKeyWindow) ?? scene.windows.first,
      var top = window.rootViewController
    else { return }
    while let next = top.presentedViewController, !next.isBeingDismissed { top = next }
    let controller = UIActivityViewController(activityItems: [ShareItemSource(payload)], applicationActivities: nil)
    if let popover = controller.popoverPresentationController {
      popover.sourceView = window
      popover.sourceRect = CGRect(x: window.bounds.midX, y: window.bounds.midY, width: 0, height: 0)
      popover.permittedArrowDirections = []
    }
    top.present(controller, animated: true)
  }

  /// The cover for the share preview, if it arrives quickly; sharing never waits long for it.
  static func cover(_ url: URL?, within seconds: Double = 1.5) async -> UIImage? {
    guard let url else { return nil }
    return await withTaskGroup(of: UIImage?.self) { group in
      group.addTask { try? await ArtworkStore.shared.image(url, pixels: 600) }
      group.addTask {
        try? await Task.sleep(for: .seconds(seconds))
        return nil
      }
      let first = await group.next() ?? nil
      group.cancelAll()
      return first
    }
  }
}

extension DynamicEntry {
  /// What a shared dynamic is called in the card: its own title, the video it carries, or the
  /// start of its text.
  var shareTitle: String {
    if let title = opusTitle, !title.isEmpty { return title }
    if let title = card?.title, !title.isEmpty { return title }
    let text = body.trimmingCharacters(in: .whitespacesAndNewlines)
    return text.isEmpty ? author + " 的动态" : String(text.prefix(40))
  }
  var shareCover: URL? { card?.cover ?? media.first?.url }
}
