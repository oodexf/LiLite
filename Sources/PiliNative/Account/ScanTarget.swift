import Foundation

extension ScanLogin {
  /// Call only from the confirmation action. Present the official page bound to this owner.
  func confirmationURL() async throws -> URL {
    try await checkedPage(current: AccountJar.shared.current()?.id)
  }
}

enum ScanTarget {
  case login(ScanLogin), link(SharedLink)

  static func resolve(_ text: String) async throws -> Self {
    let raw = text.trimmingCharacters(in: .whitespacesAndNewlines)
    let invalid = ServiceError("暂不支持这个二维码")
    guard raw.utf8.count <= 4096, let url = URL(string: raw), url.user == nil,
      url.password == nil, url.port == nil else { throw invalid }
    if ["passport.bilibili.com", "account.bilibili.com"].contains(url.host?.lowercased()) {
      guard let account = try await AccountJar.shared.current() else { throw ServiceError("请先登录") }
      guard let login = ScanLogin(url: url, owner: account.id, label: account.label) else { throw invalid }
      return .login(login)
    }
    guard let host = url.host?.lowercased(), url.scheme == "bilibili" ||
      (["http", "https"].contains(url.scheme) && (host.hasSuffix(".bilibili.com") ||
        ["bilibili.com", "b23.tv", "bili2233.cn"].contains(host))),
      let candidate = SharedResolver.candidate(raw) else { throw invalid }
    let link = try await candidate.resolve()
    if case .browser = link { throw invalid }
    return .link(link)
  }
}
