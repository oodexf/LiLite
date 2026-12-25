import Foundation

struct GuestReplyPage<Row: Decodable>: Decodable {
  struct Cursor: Decodable {
    struct Pagination: Decodable { let next_offset: String? }
    let is_end: Bool?
    let pagination_reply: Pagination?
  }
  struct Count: Decodable { let count: Int? }
  struct Top: Decodable { let upper: Row? }
  let replies: [Row]?, top: Top?, root: Row?
  let cursor: Cursor?
  let page: Count?

  var needsHotFallback: Bool { replies?.isEmpty != false }
  func next(after previous: String?) -> String? {
    guard cursor?.is_end != true, let value = cursor?.pagination_reply?.next_offset,
      !value.isEmpty, value != previous else { return nil }
    return value
  }
}
