import Foundation

/// Local only. Never import endpoints or consent through a settings backup.
struct RegionResolverSettings: Equatable {
  static let key = "play.regionResolver"
  static let warning = "向解析服务器发送登录凭据后，对方可以使用 access_key 以你的身份操作账号。只向你信任的服务器授权。无痕模式不会发送凭据。"
  enum Region: String, Codable, CaseIterable {
    case hk, tw
    var label: String { self == .hk ? "港澳" : "台湾" }
  }
  var enabled = false { didSet { consentOwner = nil } }
  var selected = Region.hk { didSet { consentOwner = nil } }
  var hk = "" { didSet { consentOwner = nil } }
  var tw = "" { didSet { consentOwner = nil } }
  private struct Record: Codable {
    let enabled: Bool, selected: Region, hk: String, tw: String
    let consentOwner: String?
  }
  private(set) var consentOwner: String?
  init() {}
  private static func base(_ value: String) throws -> URLComponents {
    guard value.utf8.count <= 2048, !value.contains("\\"),
      !value.contains(where: { $0.isWhitespace || $0.isNewline }),
      let c = URLComponents(string: value), c.scheme?.lowercased() == "https",
      let host = c.host, !host.isEmpty, c.user == nil, c.password == nil, c.query == nil, c.fragment == nil,
      (1...65535).contains(c.port ?? 443), c.url?.host?.lowercased() == host.lowercased(),
      !c.path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." })
    else { throw ServiceError("请填写有效的 HTTPS 解析服务器地址，不含账号、查询参数或片段") }
    return c
  }
  var endpoint: URL? {
    guard enabled, var c = try? Self.base(selected == .hk ? hk : tw) else { return nil }
    if !c.path.hasSuffix("/") { c.path += "/" }
    c.path += "pgc/player/web/playurl"
    return c.url
  }
  private static let decoded = DecodedSettingCache<Self>()
  static func current(_ d: UserDefaults = .standard) -> Self {
    decoded.value(for: d.data(forKey: key) ?? Data()) { data in
      guard !data.isEmpty, let r = try? JSONDecoder().decode(Record.self, from: data) else { return Self() }
      var s = Self()
      s.enabled = r.enabled
      s.selected = r.selected
      s.hk = r.hk
      s.tw = r.tw
      s.consentOwner = s.endpoint == nil ? nil : r.consentOwner
      return s
    }
  }
  private func write(_ d: UserDefaults, consent: String?) throws {
    for value in [hk, tw] where !value.isEmpty { _ = try Self.base(value) }
    guard !enabled || endpoint != nil else { throw ServiceError("请填写\(selected.label)解析服务器地址") }
    let record = Record(enabled: enabled, selected: selected, hk: hk, tw: tw, consentOwner: consent)
    d.set(try JSONEncoder().encode(record), forKey: Self.key)
  }
  /// Saving settings always revokes consent, including when disabling or changing servers.
  @MainActor func save(_ d: UserDefaults = .standard) throws { try write(d, consent: nil) }

  /// Call only after a separate confirmation showing warning, the endpoint and the video account.
  @MainActor func setCredentialConsent(_ allow: Bool, owner: String, defaults d: UserDefaults = .standard) throws {
    guard self == Self.current(d), !allow || (endpoint != nil && !owner.isEmpty) else {
      throw ServiceError("解析设置或视频账号已变更，请重新确认")
    }
    try write(d, consent: allow ? owner : nil)
  }
}

extension RegionResolverSettings {
  func request(episode: Int64, cid: Int64, quality: Int, language: String?,
    owner: String, privatePlayback: Bool, token: String?) throws -> URLRequest {
    guard let endpoint, var c = URLComponents(url: endpoint, resolvingAgainstBaseURL: false),
      episode > 0, cid > 0, quality > 0 else { throw ServiceError("解析设置无效") }
    var fields = ["ep_id": String(episode), "cid": String(cid), "qn": String(quality),
      "area": selected.rawValue, "fnval": "4048", "fnver": "0", "fourk": "1"]
    if let language, !language.isEmpty { fields["cur_language"] = language }
    if !privatePlayback, !owner.isEmpty, owner == consentOwner, let token, !token.isEmpty {
      fields["access_key"] = token
    }
    c.queryItems = fields.sorted { $0.key < $1.key }.map(URLQueryItem.init)
    c.percentEncodedQuery = c.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
    guard let url = c.url else { throw ServiceError("解析设置无效") }
    var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
    request.httpShouldHandleCookies = false
    return request
  }
}
