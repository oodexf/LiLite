import Foundation

struct ScanLogin {
  enum Device { case web, tvOrTablet }
  let device: Device
  let owner: String, label: String
  private let page: URL
  private let expires = Date().addingTimeInterval(180)

  init?(url: URL, owner: String, label: String) {
    guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
      parts.scheme == "https", let host = parts.host,
      parts.port == nil, parts.user == nil, parts.password == nil, parts.fragment == nil else { return nil }
    let key: String
    switch (host, parts.percentEncodedPath) {
    case ("account.bilibili.com", "/h5/account-h5/auth/scan-web"),
      ("passport.bilibili.com", "/h5-app/passport/login/scan"): key = "qrcode_key"; device = .web
    case ("passport.bilibili.com", "/x/passport-tv-login/h5/qrcode/auth"): key = "auth_code"; device = .tvOrTablet
    default: return nil
    }
    let values = parts.queryItems?.filter { $0.name == key } ?? []
    guard values.count == 1, let value = values.first?.value, value.utf8.count == 32,
      value.utf8.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }) else { return nil }
    // Never pass a redirect or a caller-supplied app identity through to the confirmation page.
    let app = parts.queryItems?.filter { $0.name == "mobi_app" && ["android_hd", "android", "iphone", "ipad"].contains($0.value) } ?? []
    parts.queryItems = values + (device == .tvOrTablet && app.count == 1 ? app : [])
    guard let page = parts.url else { return nil }
    self.page = page
    self.owner = owner
    self.label = label
  }
  func checkedPage(current: String?, now: Date = Date()) throws -> URL {
    guard current == owner, !owner.isEmpty else { throw ServiceError("账号已切换，请重新扫码") }
    guard now < expires else { throw ServiceError("二维码已过期，请重新扫码") }
    return page
  }
}
