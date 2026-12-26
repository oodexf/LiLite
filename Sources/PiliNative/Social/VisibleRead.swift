import Foundation

enum VisibleRead {
  case found, missing, incomplete

  /// A repeated, malformed or silently truncated page cannot prove absence.
  static func page(_ ids: [Int64], count: Int64?, seen: inout Set<Int64>) -> Self? {
    guard !ids.isEmpty, ids.allSatisfy({ $0 > 0 }) else { return .incomplete }
    let previous = seen.count
    seen.formUnion(ids)
    guard seen.count > previous else { return .incomplete }
    if let count {
      guard count >= seen.count else { return .incomplete }
      if count == seen.count { return .missing }
    }
    return nil
  }
}
