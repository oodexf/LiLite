import Foundation

@main struct CheckIntegration {
  static func main() throws {
    let key = String(repeating: "a", count: 32)
    let web = "https://account.bilibili.com/h5/account-h5/auth/scan-web?qrcode_key=" + key
    func scan(_ raw: String) -> ScanLogin? { ScanLogin(url: URL(string: raw)!, owner: "1", label: "test") }
    let tv = "https://passport.bilibili.com/x/passport-tv-login/h5/qrcode/auth?auth_code=" + key + "&mobi_app=android_hd"
    let tvURL = try scan(tv)?.checkedPage(current: "1")
    precondition(tvURL?.absoluteString == tv && scan(tv)?.device == .tvOrTablet)
    let approved = scan(web + "&callback=https://example.com")!
    let url = try approved.checkedPage(current: "1")
    precondition(url.absoluteString == web && scan(web) != nil)
    precondition((try? approved.checkedPage(current: "2")) == nil)
    precondition((try? approved.checkedPage(current: "1", now: .distantFuture)) == nil)
    for bad in [web + "&qrcode_key=" + key, web + "#x", web + "%20", web.replacingOccurrences(of: "https:", with: "http:"),
      web.replacingOccurrences(of: ".com", with: ".com.external.org")] { precondition(scan(bad) == nil) }
    let bv = "BV17x411w7KC"
    let movie = PlaybackHandoff.video(bv, 123).url(9.8)!
    precondition(SharedLink.parse(movie.absoluteString) == .positioned(.archivePart(.video(bv,nil),123),9))
    precondition(SharedLink.parse(PlaybackHandoff.episode(123).url(.nan)!.absoluteString) == .positioned(.episode(123),0))
    precondition(SharedLink.parse(PlaybackHandoff.live(123).url(18)!.absoluteString) == .room(123))
    precondition(PlaybackHandoff.video("bad", 1).url(10) == nil)
    precondition(UnreadTotals.messages(31, ["follow_unread": 2], ["reply": 3]) == 5)
  }
}
