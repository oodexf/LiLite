import Foundation

@main struct CheckReplyRules {
  static func main() async throws {
    var calls: [Bool] = []
    let privateMoment = await VisibleRead.moment(id: "42") { owner in
      calls.append(owner)
      return (0, owner ? "42" : nil)
    }
    precondition(calls == [false, true] && privateMoment == "当前账号可见，游客未找到这条动态")
    let unknown = await VisibleRead.moment(id: "42") { _ in (0, "43") }
    precondition(unknown == "尚未确认这条动态是否可见")
    let visible = await VisibleRead.moment(id: "42") { owner in
      precondition(!owner)
      return (0, "42")
    }
    precondition(visible == "游客可以查看这条动态")
    let old = #"{"mentionsOnly":false,"goods":false,"duplicateIntro":false,"pattern":"旧规则","lines":6}"#
    var rules = try JSONDecoder().decode(ReplyFilterRules.self, from: Data(old.utf8))
    func hidden(_ name: String, _ body: String, level: Int? = nil, mentions: Set<String> = [], id: Int64 = 1) -> Bool {
      ReplyFilter(rules: rules, blocked: [2], intro: nil).hides(author: id, body: body, mentions: mentions,
        hasMedia: false, hasGoods: false, nested: false, username: name, level: level)
    }
    precondition(!hidden("大肥鱼", "@大肥鱼") && hidden("用户", "旧规则") && hidden("用户", "", id: 2))
    rules.blockedLevels = [0, 3, 5]
    rules.usernamePattern = "^ad[0-9]+$"
    precondition(hidden("AD123", "") && !hidden("普通", "AD123"))
    precondition(hidden("a", "", level: 0) && hidden("a", "", level: 5))
    precondition(!hidden("a", "", level: 6) && !hidden("a", ""))
    rules.fishMode = .authors
    precondition(hidden("蓝色大肥鱼", "") && !hidden("普通", "@大肥鱼"))
    rules.fishMode = .summons
    precondition(hidden("普通", "召唤", mentions: ["DeepSeek鲸鱼娘在运营"]))
    precondition(hidden("普通", "回复 ＠大肥魚：你好") && !hidden("普通", "说说大肥鱼"))
    precondition(!hidden("小飞鲸", ""))
    rules.fishMode = .strict
    precondition(hidden("小飞鲸", "") && hidden("普通", "@鲸鱼娘 你好"))
    let decoded = try JSONDecoder().decode(ReplyFilterRules.self, from: JSONEncoder().encode(rules))
    precondition(decoded == rules)
    rules.blockedLevels = [6]
    precondition((try? rules.validate()) == nil)
    rules.blockedLevels = nil
    rules.usernamePattern = "["
    precondition((try? rules.validate()) == nil)
    var seen = Set<Int64>()
    precondition(VisibleRead.page([], count: 0, seen: &seen) == .incomplete)
    precondition(VisibleRead.page([1, 2], count: 3, seen: &seen) == nil)
    precondition(VisibleRead.page([1, 2], count: 3, seen: &seen) == .incomplete)
    precondition(VisibleRead.page([2, 3], count: 3, seen: &seen) == .missing)
    precondition(MobileDeviceID.forRead(host: "api.bilibili.com", path: "/x/v2/reply/wbi/main"))
    precondition(!MobileDeviceID.forRead(host: "other.example.org", path: "/x/v2/reply/wbi/main"))
  }
}
