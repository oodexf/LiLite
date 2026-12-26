import Foundation

// LiveVariants dependency. These checks do not resolve playback URLs.
func httpsURL(_ raw: String) -> URL? { URL(string: raw) }

@main struct CheckLiveNavigation {
  static func main() throws {
    let line = LiveLine(name: "甲", text: "你好", uid: 3, room: 10, sourceID: "42", timestamp: "1",
      signature: "test", dmType: 1, medal: "粉丝 5")
    precondition(line.tapTarget(.blank, room: 10, owner: nil) == nil)
    precondition(line.tapTarget(.body, room: 11, owner: "5") == nil)
    precondition(line.tapTarget(.anchor, room: 10, anchor: 4, owner: nil) == nil)
    guard case .message(let guest) = line.tapTarget(.body, room: 10, owner: nil),
      case .message(let body) = line.tapTarget(.body, room: 10, owner: "5"),
      case .sender(let sender) = line.tapTarget(.medal, room: 10, anchor: 3, owner: "5"),
      case .sender(let me) = line.tapTarget(.nickname, room: 10, owner: "3") else { fatalError() }
    precondition(guest.copyText == line.text && guest.reply == nil && guest.reportFields(.other) == nil)
    precondition(body.reply?.fields(room: 10, account: "6") == nil && body.reportFields(.other)?["id_str"] == "42")
    precondition(sender.isAnchor && sender.mention == "@甲 " && sender.privateMessageUID == 3 && me.privateMessageUID == nil)
    precondition(body.sender?.shieldTarget(in: 10)?.uid == 3 && body.sender?.shieldTarget(in: 10)?.owner == "5")
    precondition(sender.shieldTarget(in: 11) == nil && me.shieldTarget(in: 10) == nil)
    precondition(guest.sender?.shieldTarget(in: 10) == nil && guest.reportRequest(.other, in: 10) == nil)
    precondition(body.reportRequest(.other, in: 11) == nil)
    precondition(body.reportRequest(.other, in: 10)?.path == "/xlive/web-ucenter/v1/dMReport/Report")
    let decoder = JSONDecoder()
    let paid = try decoder.decode(SuperChatMessage.self, from: Data(#"{"id":12,"uid":3,"price":30,"start_time":100,"end_time":160,"message":"你好","ts":100,"token":"test"}"#.utf8))
    precondition(line.tapTarget(.body, room: 10, owner: "5", paid: paid) == nil)
    var highlight = line
    highlight.paidID = paid.id
    guard case .message(let sc) = highlight.tapTarget(.body, room: 10, owner: "5", paid: paid) else { fatalError() }
    precondition(sc.reportRequest(.other, in: 10)?.path == "/av/v1/SuperChat/report")
    precondition(sc.reply == nil && sc.reportFields(.other)?["id_str"] == "12")
    let data = Data(#"{"card":{"mid":"3","fans":123,"friend":"7","level_info":{"current_level":5}},"following":true}"#.utf8)
    let profile = try decoder.decode(LiveSenderCard.Response.self, from: data)
    let card = try LiveSenderCard(sender: sender, response: profile)
    precondition(card.followers == 123 && card.following == 7 && card.level == 5 && card.followed == true)
    var rows = try decoder.decode([LiveRoom].self, from: Data(#"[{"roomid":1},{"roomid":2},{"roomid":3,"live_status":"0"},{"roomid":4,"user_cover":"cover"},{"roomid":5}]"#.utf8))
    rows[4].viewer = "other"
    var rooms = try LiveRoomNeighbors(entry: 2, owner: nil, seed: Array(rows.prefix(2)), nextPage: 2)
    rooms.append(rows, page: 1, next: nil)
    precondition(rooms.ids == [1,2] && rooms.nextPage == 2)
    rooms.append(rows, page: 2, next: "2")
    precondition(rooms.ids == [1,2,4] && rooms.nextPage == nil)
    precondition(rooms.adjacent(to: 2, step: 1)?.cover == "cover" && rooms.adjacent(to: 2, step: -1)?.room == 1)
    precondition(rooms.adjacent(to: 4, step: 1) == nil && rooms.adjacent(to: 1, step: -1) == nil)
    var direct = try LiveRoomNeighbors(entry: 4, owner: nil)
    direct.append(rows, page: 1, next: nil)
    precondition(direct.ids == [4,1,2] && direct.adjacent(to: 1, step: -1)?.cover == "cover")
  }
}
