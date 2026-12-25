import Foundation

@main struct CheckGuestReplies {
  struct Row: Decodable { let rpid: Int64 }
  struct Envelope: Decodable { let data: GuestReplyPage<Row> }
  static func main() throws {
    func decode(_ json: String) throws -> GuestReplyPage<Row> {
      try JSONDecoder().decode(Envelope.self, from: Data(json.utf8)).data
    }
    let empty = try decode(#"{"code":0,"data":{"replies":[],"subject":{"empty_background_text_plain":"期待你的留言，"}}}"#)
    let missing = try decode(#"{"code":0,"data":{"replies":null}}"#)
    let rows = try decode(#"{"data":{"replies":[{"rpid":123}],"cursor":{"is_end":false,"pagination_reply":{"next_offset":"opaque"}}}}"#)
    precondition(empty.needsHotFallback && missing.needsHotFallback)
    precondition(!rows.needsHotFallback && rows.next(after: nil) == "opaque")
    precondition(rows.next(after: "opaque") == nil)
  }
}
