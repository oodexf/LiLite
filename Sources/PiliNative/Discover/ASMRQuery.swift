import Foundation

struct ASMRQuery: Equatable, Sendable {
  enum Trigger: String, CaseIterable, Sendable {
    case all = "全部", sleep = "助眠", whisper = "耳语", tapping = "敲击", ear = "采耳"
    case brushing = "刷麦", ambient = "环境音", roleplay = "角色扮演"
    var words: [String] {
      switch self {
      case .all: return []
      case .sleep: return ["助眠", "哄睡", "催眠", "入睡", "sleep"]
      case .whisper: return ["耳语", "低语", "轻语", "悄悄话", "whisper"]
      case .tapping: return ["敲击", "敲打", "轻敲", "tapping"]
      case .ear: return ["采耳", "掏耳", "耳かき", "ear cleaning"]
      case .brushing: return ["刷麦", "刷子", "刷耳", "brushing"]
      case .ambient: return ["环境音", "白噪音", "雨声", "自然声", "ambient"]
      case .roleplay: return ["角色扮演", "情景模拟", "助眠剧场", "roleplay"]
      }
    }
  }
  enum Sort: String, CaseIterable, Sendable {
    case relevance = "totalrank", newest = "pubdate", plays = "click", saves = "stow"
  }
  enum Length: Int, CaseIterable, Sendable { case any, under10, from10to30, from30to60, over60 }
  var trigger = Trigger.all, keyword = "", sort = Sort.relevance, length = Length.any
  var term: String {
    ["助眠", trigger == .all || trigger == .sleep ? "" : trigger.rawValue, keyword.trimmingCharacters(in: .whitespacesAndNewlines)]
      .filter { !$0.isEmpty }.joined(separator: " ")
  }
  func matches(seconds: Int?) -> Bool {
    if length == .any { return true }
    guard let seconds, seconds > 0 else { return false }
    switch length {
    case .any: return true
    case .under10: return seconds < 600
    case .from10to30: return (600..<1800).contains(seconds)
    case .from30to60: return (1800..<3600).contains(seconds)
    case .over60: return seconds >= 3600
    }
  }
  func accepts(title: String, description: String?) -> Bool {
    let label = title.lowercased()
    guard !["助眠教程", "如何制作", "设备评测", "助眠挑战", "反助眠", "助眠骗局", "助眠药", "助眠产品"].contains(where: label.contains) else { return false }
    let text = label + " " + (description ?? "").prefix(512).lowercased()
    let markers = ["asmr", "触发音", "无人声", "音声", "颅内按摩", "声控助眠"]
      + [Trigger.sleep, .ear, .brushing, .ambient].flatMap(\.words)
    guard markers.contains(where: text.contains) else { return false }
    return trigger == .all || trigger.words.contains(where: text.contains)
  }
}
