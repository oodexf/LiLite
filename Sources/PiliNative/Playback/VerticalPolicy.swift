import Foundation

enum VerticalPolicy {
  static func quality(_ ids: [Int]) -> Int? {
    ids.filter { $0 <= 80 }.max() ?? ids.min()
  }
  static func fresh(_ start: Date, now: Date = Date()) -> Bool {
    (0..<300).contains(now.timeIntervalSince(start))
  }
  static func upcoming(after index: Int, count: Int) -> Range<Int> {
    let start = min(index + 1, count)
    return start..<min(count, start + 2)
  }
  static func unique<Row>(_ page: [Row], excluding existing: [Row], id: KeyPath<Row, String>) -> [Row] {
    var seen = Set(existing.map { $0[keyPath: id] })
    return page.filter { seen.insert($0[keyPath: id]).inserted }
  }
}
