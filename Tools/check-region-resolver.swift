import Foundation

// Standalone dependency of DashStream and LegacyDURLBody. Policy checks raw URLs before playback.
func httpsURL(_ raw: String) -> URL? { URL(string: raw) }

@main struct CheckRegionResolver {
  @MainActor static func main() throws {
    typealias Settings = RegionResolverSettings
    typealias Policy = RegionResolverPolicy
    let suite = UUID().uuidString
    guard let d = UserDefaults(suiteName: suite) else { fatalError() }
    defer { d.removePersistentDomain(forName: suite) }
    var s = Settings.current(d)
    precondition(!s.enabled && s.endpoint == nil && s.hk.isEmpty && s.tw.isEmpty && s.consentOwner == nil)
    s.enabled = true
    for bad in ["", "http://example.org", "https://a@b.org", "https://a.org/?key=x", "https://a.org/#x", "https://a.org:0", "https://a.org/../x"] {
      s.hk = bad
      precondition((try? s.save(d)) == nil)
    }
    s.hk = "https://example.org/prefix/"
    s.tw = "https://tw.example.org"
    try s.save(d)
    let sample = UUID().uuidString + "+&="
    func key(_ settings: Settings, owner: String = "7", anonymous: Bool = false) throws -> String? {
      let req = try settings.request(episode: 12, cid: 34, quality: 80, language: "zh", owner: owner,
        privatePlayback: anonymous, token: sample)
      precondition(!req.httpShouldHandleCookies && req.value(forHTTPHeaderField: "Cookie") == nil)
      guard let url = req.url, let c = URLComponents(url: url, resolvingAgainstBaseURL: false) else { fatalError() }
      let fields = Dictionary(uniqueKeysWithValues: (c.queryItems ?? []).map { ($0.name, $0.value ?? "") })
      precondition(fields["area"] == settings.selected.rawValue && fields["ep_id"] == "12" && fields["cid"] == "34")
      precondition(Set(fields.keys).isSubset(of: ["area","ep_id","cid","qn","fnval","fnver","fourk","cur_language","access_key"]))
      return fields["access_key"]
    }
    let initial = try key(s)
    precondition(initial == nil && s.endpoint?.path == "/prefix/pgc/player/web/playurl")
    try s.setCredentialConsent(true, owner: "7", defaults: d)
    s = .current(d)
    let results = try [key(s), key(s, owner: "8"), key(s, anonymous: true), key(s, owner: "")]
    precondition(results == [sample, nil, nil, nil])
    precondition(Settings.current(d) == s)
    let saved = d.data(forKey: Settings.key)
    d.set(Data("bad".utf8), forKey: Settings.key)
    precondition(Settings.current(d) == Settings())
    d.set(saved, forKey: Settings.key)
    precondition(Settings.current(d) == s)
    d.removeObject(forKey: Settings.key)
    precondition(Settings.current(d) == Settings())
    d.set(saved, forKey: Settings.key)
    let stale = s
    s.selected = .tw
    try s.save(d)
    precondition(Settings.current(d).consentOwner == nil && s.endpoint?.host == "tw.example.org")
    precondition((try? stale.setCredentialConsent(true, owner: "7", defaults: d)) == nil)
    let catalog = #"{"title":"series","user_status":{"area_limit":1},"episodes":[{"id":1,"cid":2},{"id":2,"cid":3,"playable":false},{"id":3,"cid":4,"is_preview":1}]}"#
    var series = try JSONDecoder().decode(SeasonInfo.self, from: Data(catalog.utf8))
    precondition(series.catalogGroups(resolver: s)[0].queue.isEmpty)
    series.permitsRegionLookup = true
    precondition(series.catalogGroups(resolver: Settings())[0].queue.isEmpty)
    let queue = series.catalogGroups(resolver: s)[0].queue
    precondition(queue.count == 1 && queue[0].areaLimited && !queue[0].allowCacheEntry)
    func denied(_ json: String) -> Bool { Policy.areaDenied(Data(json.utf8)) }
    precondition(denied(#"{"code":-10403,"message":"抱歉您所在地区不可观看！"}"#))
    precondition(denied(#"{"code":0,"data":{"not_playable_reason":{"message":"所在地区暂不支持播放"}}}"#))
    for json in [#"{"code":-10403,"message":"平台限制"}"#, #"{"code":0,"data":{"dash":{},"area_limit":1}}"#,
      #"{"code":0,"data":{"not_playable_reason":{"message":"会员所在地区不可观看"}}}"#, "{}", "bad"] {
      precondition(!denied(json))
    }
    func dash(_ audio: String, drm: Int = 0) -> Bool {
      let stream = #"{"id":80,"bandwidth":128000,"codecs":"avc1","base_url":"https://v.bilivideo.com/v","segment_base":{"initialization":"0-5","index_range":"6-9"}}"#
      let sound = stream.replacingOccurrences(of: "https://v.bilivideo.com/v", with: audio)
      let raw = #"{"code":0,"data":{"is_drm":\#(drm),"dash":{"video":[\#(stream)],"audio":[\#(sound)]}}}"#
      return (try? Policy.validated(Data(raw.utf8), episode: 12, cid: 34)) != nil
    }
    precondition(dash("https://v.bilivideo.com/a") && !dash("https://other.example.org/a"))
    precondition(!dash("https://v.bilivideo.com/a", drm: 1))
    func accepts(_ url: String, cid: Int64 = 34) -> Bool {
      let raw = #"{"code":0,"result":{"ep_id":12,"cid":34,"durl":[{"url":"https://v.bilivideo.com/v","backup_url":["\#(url)"]}]}}"#
      return (try? Policy.validated(Data(raw.utf8), episode: 12, cid: cid)) != nil
    }
    precondition(accepts("https://v.bilivideo.cn/a") && !accepts("https://v.bilivideo.cn/a", cid: 1))
    for bad in ["http://v.bilivideo.com/a", "https://v.bilivideo.com.evil.org/a", "https://evilbilivideo.com/a",
      "https://evil.org@v.bilivideo.com/a", "https://v.bilivideo.com:81/a", "https://v.bilivideo.com/a?access_key=x"] {
      precondition(!accepts(bad))
    }
  }
}
