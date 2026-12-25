import SwiftUI
import LinkPresentation

struct SharePayload {
  enum Kind { case video, season, dynamic, live, article, space }
  let kind: Kind
  let title: String
  let url: URL
  let cover: UIImage?

  init(kind: Kind, title: String, url: URL, cover: UIImage? = nil) {
    self.kind = kind
    self.title = title
    self.url = url
    self.cover = cover
  }

  // Opt in only for plain video links. Never discard an episode, page or timestamp.
  func shortened() async -> Self {
    guard kind == .video, url.scheme == "https", url.host == "www.bilibili.com",
      url.query == nil, url.fragment == nil, url.pathComponents.count == 3,
      url.pathComponents[1] == "video", let aid = ArchiveNumber.av(url.lastPathComponent) else { return self }
    var request = URLRequest(url: URL(string: "https://api.bilibili.com/x/share/click")!, timeoutInterval: 3)
    request.httpMethod = "POST"
    request.httpShouldHandleCookies = false
    request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
    request.setValue(MobileClientSigning.userAgent, forHTTPHeaderField: "User-Agent")
    let fields = ["platform": "ios", "build": "9190400", "buvid": MobileDeviceID.guest(),
      "share_channel": "COPY", "share_mode": "4", "share_id": "main.ugc-video-detail.0.0.pv",
      "share_origin": "vinfo_share", "oid": String(aid)]
    request.httpBody = Data(MobileClientSigning.formEncoded(MobileClientSigning.signed(fields)).utf8)
    let session = URLSession(configuration: .ephemeral, delegate: CertificateSessionDelegate(), delegateQueue: nil)
    defer { session.invalidateAndCancel() }
    guard let (data, response) = try? await session.data(for: request),
      let http = response as? HTTPURLResponse else { return self }
    return Self(kind: kind, title: title,
      url: ShareContent.resolve(url, status: http.statusCode, data: data), cover: cover)
  }
}

final class ShareItemSource: NSObject, UIActivityItemSource {
  let payload: SharePayload
  init(_ payload: SharePayload) { self.payload = payload }
  func activityViewControllerPlaceholderItem(_ controller: UIActivityViewController) -> Any { payload.url }
  func activityViewController(_ controller: UIActivityViewController,
    itemForActivityType type: UIActivity.ActivityType?) -> Any? {
    if let text = ShareContent.message(title: payload.title, url: payload.url, activity: type?.rawValue ?? "") {
      return text
    }
    return payload.url
  }
  func activityViewController(_ controller: UIActivityViewController,
    subjectForActivityType type: UIActivity.ActivityType?) -> String { payload.title }
  func activityViewControllerLinkMetadata(_ controller: UIActivityViewController) -> LPLinkMetadata? {
    let result = LPLinkMetadata()
    result.originalURL = payload.url
    result.url = payload.url
    result.title = payload.title
    if let cover = payload.cover { result.imageProvider = NSItemProvider(object: cover) }
    if let icon = UIImage(named: "AppIcon") { result.iconProvider = NSItemProvider(object: icon) }
    return result
  }
}

/// The share action for menus and bars: loads the cover for the preview (briefly), then presents
/// the system sheet from UIKit so it works from inside a menu.
struct ShareButton: View {
  let payload: SharePayload
  var coverURL: URL? = nil
  var title = "分享链接"
  var body: some View {
    Button(title, systemImage: "square.and.arrow.up") {
      Task { @MainActor in
        var shared = payload
        if shared.cover == nil, let image = await SharePresenter.cover(coverURL) {
          shared = SharePayload(kind: payload.kind, title: payload.title, url: payload.url, cover: image)
        }
        SharePresenter.present(shared)
      }
    }
  }
}
