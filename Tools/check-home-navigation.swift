import Foundation

@main struct CheckHome {
  static func main() throws {
    var layout = try JSONDecoder().decode(NavigationLayout.self, from: Data(#"{"tabs":["mine","home","dynamics"]}"#.utf8))
    precondition(!layout.showASMR && !layout.singleColumn && layout.homeColumns == 0)
    precondition(layout.coverRatio == .standard && layout.adjacent(to: .mine, step: 1) == nil)
    layout.swipeTabs = true
    precondition(layout.adjacent(to: .mine, step: -1) == nil && layout.adjacent(to: .mine, step: 1) == .home)
    layout.tabs = [.dynamics,.home]
    precondition(layout.adjacent(to: .home, step: -1) == .dynamics && layout.adjacent(to: .mine, step: 1) == nil)
    layout.coverRatio = .wide
    layout.showASMR = true
    for n in 2...6 {
      layout.homeColumns = n
      try layout.validate()
      precondition(layout.columnCount(automatic: 2, largeScreen: true) == n)
      precondition(layout.columnCount(automatic: 2, largeScreen: false) == 2)
    }
    layout.singleColumn = true
    precondition(layout.columnCount(automatic: 4, largeScreen: true) == 1)
    let encoded = try JSONEncoder().encode(layout)
    precondition(NavigationLayout.read(encoded) == layout)
    for n in [-1,1,7] { layout.homeColumns = n; precondition((try? layout.validate()) == nil) }
    var q = ASMRQuery()
    precondition(q.accepts(title: "ASMR 夜晚", description: nil))
    precondition(!q.accepts(title: "ASMR 设备评测", description: nil))
    precondition(!q.accepts(title: "比赛回放", description: nil))
    q.length = .from10to30
    precondition(!q.matches(seconds: nil) && !q.matches(seconds: 599) && q.matches(seconds: 600) && !q.matches(seconds: 1800))
    q.trigger = .whisper
    q.keyword = "  夜晚  "
    precondition(q.term == "助眠 耳语 夜晚" && q.accepts(title: "助眠 低语", description: nil))
    precondition(!q.accepts(title: "ASMR 敲击", description: nil))
    precondition(q.accepts(title: "Whisper ASMR", description: nil))
  }
}
