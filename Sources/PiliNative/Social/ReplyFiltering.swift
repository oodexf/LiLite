import Foundation

struct ReplyFilterRules: Codable, Equatable {
  static let key = "reply.filters.v1"
  var mentionsOnly = false, goods = false, duplicateIntro = false
  var threshold: Int? = nil
  var pattern = ""
  var lines = 6
  // Optional fields keep pre-#33 backups and saved regular expressions readable.
  enum FishMode: Int, Codable, CaseIterable { case off, authors, summons, strict }
  var fishMode: FishMode?
  var blockedLevels: Set<Int>?
  var usernamePattern: String?
  static func current(_ d: UserDefaults = .standard) -> Self {
    guard let bytes = d.data(forKey: key),
      let rules = try? JSONDecoder().decode(Self.self, from: bytes),
      (try? rules.validate()) != nil
    else { return .init() }
    return rules
  }
  func addingLiteral(_ selection:String)throws->Self{
    guard !selection.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else{throw ServiceError("请先选择要过滤的文字")}
    let literal=NSRegularExpression.escapedPattern(for:selection)
    var copy=self;copy.pattern=pattern.isEmpty ? literal:pattern+"|"+literal;try copy.validate();return copy
  }
  func validate() throws {
    guard threshold.map({ $0 >= 0 }) ?? true, lines >= 0, pattern.utf8.count <= 4096 else {
      throw ServiceError("请检查评论过滤设置")
    }
    guard blockedLevels?.allSatisfy({ (0...5).contains($0) }) != false,
      (usernamePattern?.utf8.count ?? 0) <= 4096 else { throw ServiceError("请检查评论等级或用户名规则") }
    if let usernamePattern, !usernamePattern.isEmpty {
      _ = try NSRegularExpression(pattern: usernamePattern, options: .caseInsensitive)
    }
    if !pattern.isEmpty { _ = try NSRegularExpression(pattern: pattern, options: .caseInsensitive) }
  }
  func save(_ d: UserDefaults = .standard) throws {
    try validate()
    d.set(try JSONEncoder().encode(self), forKey: Self.key)
  }
}

struct ReplyFilter {
  let rules: ReplyFilterRules, blocked: Set<Int64>, intro: String?
  private let regex: NSRegularExpression?, usernameRegex: NSRegularExpression?
  // These names describe a family of accounts, not one fixed UID. Ordinary discussion
  // of the name is left visible unless the comment actually mentions an account.
  private static func fish(_ name: String, strict: Bool) -> Bool {
    let normalized = name.filter { !$0.isWhitespace && !"_-·".contains($0) }
    if normalized.contains("大肥鱼") || normalized.contains("大肥魚")
      || normalized.lowercased().contains("deepseek鲸鱼娘") || normalized.lowercased().contains("claude大小姐在运营") { return true }
    guard strict else { return false }
    return ["肥鱼", "肥魚", "小飞鲸", "小飛鯨", "鲸鱼娘", "鯨魚娘"].contains { normalized.contains($0) }
  }
  init(rules: ReplyFilterRules, blocked: Set<Int64>, intro: String?) {
    self.rules = rules
    self.blocked = blocked
    self.intro = intro?.trimmingCharacters(in: .whitespacesAndNewlines)
    usernameRegex = rules.usernamePattern.flatMap {
      $0.isEmpty ? nil : try? NSRegularExpression(pattern: $0, options: .caseInsensitive)
    }
    regex =
      rules.pattern.isEmpty
      ? nil : try? NSRegularExpression(pattern: rules.pattern, options: .caseInsensitive)
  }
  func hides(
    author: Int64?, body: String, mentions: Set<String>, hasMedia: Bool, hasGoods: Bool,
    nested: Bool, username: String? = nil, level: Int? = nil
  ) -> Bool {
    if let author, blocked.contains(author) { return true }
    if let level, rules.blockedLevels?.contains(level) == true { return true }
    if let username, !username.isEmpty, let usernameRegex,
      usernameRegex.firstMatch(in: username, range: NSRange(username.startIndex..., in: username)) != nil { return true }
    let fishMode = rules.fishMode ?? .off
    if fishMode != .off {
      let strict = fishMode == .strict
      if let username, Self.fish(username, strict: strict) { return true }
      if fishMode != .authors {
        if mentions.contains(where: { Self.fish($0, strict: strict) }) { return true }
        // Some web replies omit at_name_to_mid. Limit matching to the mention token.
        if body.contains("@") || body.contains("＠") {
          for token in body.split(omittingEmptySubsequences: false, whereSeparator: { $0 == "@" || $0 == "＠" }).dropFirst() {
            let name = token.prefix(32).prefix { !$0.isWhitespace && !"，。！？、：:,.!?".contains($0) }
            if Self.fish(String(name), strict: strict) { return true }
          }
        }
      }
    }
    if let limit = rules.threshold, mentions.count >= limit { return true }
    if rules.goods && (hasGoods || body.contains("https://gaoneng.bilibili.com/tetris")) {
      return true
    }
    if rules.duplicateIntro, let intro, !intro.isEmpty,
      body.trimmingCharacters(in: .whitespacesAndNewlines) == intro
    {
      return true
    }
    if let regex, regex.firstMatch(in: body, range: NSRange(body.startIndex..., in: body)) != nil {
      return true
    }
    guard rules.mentionsOnly, !hasMedia, !mentions.isEmpty else { return false }
    var text = body[...]
    if nested {
      guard let colon = text.firstIndex(of: ":") else { return false }
      text = text[text.index(after: colon)...]
    }
    var found = false
    while let first = text.first {
      if first == " " || first == "\n" {
        text = text.dropFirst()
        continue
      }
      guard first == "@" else { return false }
      text = text.dropFirst()
      let name = text.prefix { $0 != " " && $0 != "\n" && $0 != "@" }
      guard !name.isEmpty, mentions.contains(String(name)) else { return false }
      found = true
      text = text[name.endIndex...]
    }
    return found
  }
}
