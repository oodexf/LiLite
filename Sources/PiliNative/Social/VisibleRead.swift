import Foundation

enum VisibleRead {
  case found, missing, incomplete

  static func moment(id: String, lookup: (Bool) async throws -> (Int, String?)) async rethrows -> String {
    let (guestCode, guestID) = try await lookup(false)
    if guestCode == 0, guestID == id { return "游客可以查看这条动态" }
    let (ownerCode, ownerID) = try await lookup(true)
    guard ownerCode == 0 else { return "未找到这条动态" }
    return ownerID == id ? "当前账号可见，游客未找到这条动态" : "尚未确认这条动态是否可见"
  }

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
