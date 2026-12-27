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
  /// Keep the playing card at the original index, even if it already occurred elsewhere.
  static func restoring<Row>(_ saved: [Row], at index: Int, current: Row, id: KeyPath<Row, String>) -> [Row] {
    var rows = saved
    if let old = rows.firstIndex(where: { $0[keyPath: id] == current[keyPath: id] }) {
      rows.remove(at: old)
    }
    rows.insert(current, at: index)
    return rows
  }
  static func unique<Row>(_ page: [Row], excluding existing: [Row], id: KeyPath<Row, String>) -> [Row] {
    var seen = Set(existing.map { $0[keyPath: id] })
    return page.filter { seen.insert($0[keyPath: id]).inserted }
  }
}
