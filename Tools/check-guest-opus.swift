import Foundation

@main struct CheckGuestOpus {
  static func main() throws {
    typealias Map = [String: Any]
    let first = GuestSpaceOpus(cursor: nil)!
    precondition(first.page == 1 && first.offset.isEmpty)
    precondition(GuestSpaceOpus(cursor: "feed-offset") == nil)
    precondition(GuestSpaceOpus(cursor: "guest-opus:1:opaque") == nil)
    precondition(GuestSpaceOpus(cursor: "guest-opus:2:") == nil)
    let payload: Map = ["items": [
      ["opus_id": "1271245104890249267", "content": "测试图文", "author": NSNull(),
        "cover": ["url": "https://i0.hdslb.com/a.png"], "stat": ["like": "8244"]],
      ["opus_id": "1271245104890249267"], ["opus_id": "bad"], ["opus_id": "0"],
      ["opus_id": "2", "author": ["name": "作者"], "content": "文字"]
    ] as [Map], "offset": "opaque:token+/=", "has_more": true]
    let cards = GuestSpaceOpus.cards(payload, mid: 946974)
    precondition(cards.count == 2 && cards[0]["id_str"] as? String == "1271245104890249267")
    let modules = cards[0]["modules"] as! Map
    let author = modules["module_author"] as! Map
    precondition(author["mid"] as? Int64 == 946974)
    let dynamic = modules["module_dynamic"] as! Map
    let major = dynamic["major"] as! Map
    let opus = major["opus"] as! Map
    precondition((opus["summary"] as? Map)?["text"] as? String == "测试图文")
    precondition((opus["pics"] as? [Map])?.first?["url"] as? String == "https://i0.hdslb.com/a.png")
    let enriched = GuestSpaceOpus.cards(payload, mid: 946974, name: "作者", face: "https://i0.hdslb.com/b.png")
    let profile = (enriched[0]["modules"] as! Map)["module_author"] as! Map
    precondition(profile["name"] as? String == "作者" && profile["face"] as? String == "https://i0.hdslb.com/b.png")
    let second = GuestSpaceOpus(cursor: first.next(payload))!
    precondition(second.fields(mid: 946974) == ["host_mid": "946974", "page": "2", "offset": "opaque:token+/=",
      "type": "all", "web_location": "333.1387"])
    precondition(second.next(payload) == nil)
    precondition(second.next(["has_more": false, "offset": "last"]) == nil)
    precondition(second.next(["has_more": true, "offset": ""]) == nil)
    precondition(GuestSpaceOpus.cards([:], mid: 1).isEmpty)
  }
}
