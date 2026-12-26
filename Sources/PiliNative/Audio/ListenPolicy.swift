import Foundation

enum ListenPolicy {
  static func record<T: Identifiable>(_ item: T, in rows: [T]) -> [T] {
    [item] + rows.lazy.filter { $0.id != item.id }.prefix(99)
  }
  static func mayRecord(signedIn: Bool, heartbeat: Bool, offline: Bool, preview: Bool) -> Bool {
    (!signedIn || heartbeat) && !offline && !preview
  }
  static func mayWarm(wifi: Bool, expensive: Bool, constrained: Bool) -> Bool {
    wifi && !expensive && !constrained
  }
  static func neighbors(_ index: Int, count: Int) -> [Int] {
    [index + 1, index - 1].filter { (0..<count).contains($0) }
  }
}
