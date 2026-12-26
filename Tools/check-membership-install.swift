import Foundation

@main struct CheckMembershipInstall {
  static func main() throws {
    let decoder = JSONDecoder()
    let row = try decoder.decode(Membership.self, from: Data(#"{"mid":1,"uname":"A","vipStatus":1,"vipType":2,"vipDueDate":1800000000000,"vip_pay_type":1,"vip":{"label":{"text":"年度大会员"}},"wallet":{"bcoin_balance":"12.30"},"money":999}"#.utf8))
    precondition(row.active && row.annual && row.card == "年度大会员" && row.autoRenew == true)
    precondition(row.expires?.timeIntervalSince1970 == 1800000000 && row.bCoins == Decimal(string: "12.30"))
    let nested = try decoder.decode(Membership.self, from: Data(#"{"mid":2,"uname":"B","vip":{"type":1,"status":1,"due_date":1800000000},"money":11}"#.utf8))
    precondition(nested.expires == row.expires && nested.active && nested.bCoins == nil && nested.autoRenew == nil)
    for link in Membership.Page.allCases { precondition(link.url.scheme == "https" && link.url.host!.hasSuffix(".bilibili.com")) }
    let now = Date(timeIntervalSince1970: 1700000000), expiry = now.addingTimeInterval(7 * 86400)
    func profile(_ app: String, _ debug: Bool = true, _ team: Bool = false, _ local: Bool = false) throws -> Data {
      let p: [String: Any] = ["CreationDate": now, "ExpirationDate": expiry, "ProvisionedDevices": ["test"],
        "ProvisionsAllDevices": team, "LocalProvision": local,
        "Entitlements": ["application-identifier": "TEAM." + app, "get-task-allow": debug]]
      let xml = try PropertyListSerialization.data(fromPropertyList: p, format: .xml, options: 0)
      return Data([0,1,2]) + xml + Data([255,254])
    }
    func read(_ bytes: Data) -> InstallationProfile? { InstallationProfile.parse(bytes, bundleID: "test.id") }
    let profiles = try [profile("test.*"), profile("test.id",false), profile("*",false,true), profile("test.id",true,false,true), profile("test.id2")]
    precondition(profiles.map { read($0)?.kind } == [.development,.adHoc,.enterprise,.personal,nil])
    precondition(read(profiles[0])?.expires == expiry && read(profiles[0].prefix(72)) == nil)
    let schedules = InstallationProfile.Frequency.allCases.map { $0.dates(expires: expiry, now: now) }
    precondition(schedules.map(\.count) == [0,1,3,6])
    for dates in schedules { precondition(dates == dates.sorted() && dates.allSatisfy { $0 > now && $0 < expiry }) }
    precondition(InstallationProfile.Frequency.daily.dates(expires: now, now: now).isEmpty)
    let icons = Dictionary(uniqueKeysWithValues: (1...8).map { ("Alternate\($0)", ["CFBundleIconFiles": ["A"]]) })
    let info = ["CFBundleIcons": ["CFBundleAlternateIcons": icons]]
    precondition(AppIconChoice.catalog(info, pad: false).count == 9 && AppIconChoice.catalog([:], pad: true).first?.name == nil)
    let payload = #"[{"tag_name":"v999.0.0","created_at":"2026-01-01T00:00:00Z","assets":[{"name":"good.ipa","browser_download_url":"https://github.com/oodexf/LiLite/releases/download/v999.0.0/good.ipa"},{"name":"bad.ipa","browser_download_url":"https://example.org/bad.ipa"}]}]"#
    let release = try UpstreamRelease.firstStable(in: Data(payload.utf8))!
    precondition(release.packages == ["good.ipa"] && release.installerURL(package: "bad.ipa") == nil)
    precondition(release.installerURL(package: "good.ipa")?.host == "install")
  }
}
