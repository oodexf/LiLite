import Foundation

@main struct CheckVertical {
  static func main() {
    let fresh = VerticalPolicy.unique(["B", "A", "B", "D", "C"], excluding: ["A", "D"], id: \.self)
    precondition(fresh == ["B", "C"])
    precondition(VerticalPolicy.unique(["A", "A"], excluding: [], id: \.self) == ["A"])
    let saved = ["A", "B", "C"]
    func restore(_ value: String, at index: Int = 1) -> [String] {
      VerticalPolicy.restoring(saved, at: index, current: value, id: \.self)
    }
    precondition(restore("B") == saved)
    precondition(restore("D") == ["A", "D", "B", "C"])
    precondition(restore("A") == ["B", "A", "C"])
    precondition(restore("C") == ["A", "C", "B"])
    precondition(restore("A", at: 2) == ["B", "C", "A"])
    let now = Date()
    precondition(VerticalPolicy.fresh(now, now: now.addingTimeInterval(299)))
    precondition(!VerticalPolicy.fresh(now, now: now.addingTimeInterval(300)))
    precondition(!VerticalPolicy.fresh(now, now: now.addingTimeInterval(-1)))
    precondition(VerticalPolicy.quality([120, 64, 80]) == 80)
    precondition(VerticalPolicy.quality([32, 64]) == 64)
    precondition(VerticalPolicy.quality([]) == nil)
    precondition(VerticalPolicy.upcoming(after: 1, count: 6) == 2..<4)
    precondition(VerticalPolicy.upcoming(after: 1, count: 3) == 2..<3)
    precondition(VerticalPolicy.upcoming(after: 1, count: 2).isEmpty)
    precondition(VideoRepeat.order.after(1, in: [0, 1]) == nil)
    precondition(VideoRepeat.cycle.after(1, in: [0, 1]) == 0)
  }
}
