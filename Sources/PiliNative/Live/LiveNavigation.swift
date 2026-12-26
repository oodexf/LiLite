import Foundation

enum LiveTapPart { case body, nickname, medal, anchor, blank }
enum LiveTapTarget {
  case message(LiveMessageActions)
  case sender(LiveSender)
}
struct LiveMessageActions {
  let line: LiveLine, owner: String?, room: Int64
  let paid: SuperChatMessage?
  let sender: LiveSender?
  var copyText: String { line.text }
  var reply: LiveReplyTarget? { line.reply(room: room, account: owner ?? "") }
  func reportRequest(_ reason: LiveReportReason, in currentRoom: Int64) -> (path: String, fields: [String: String], owner: String)? {
    guard currentRoom == room, line.room == room, let owner, let fields = reportFields(reason) else { return nil }
    let path = paid == nil ? "/xlive/web-ucenter/v1/dMReport/Report" : "/av/v1/SuperChat/report"
    return (path, fields, owner)
  }
  func reportFields(_ reason: LiveReportReason) -> [String: String]? {
    guard let owner, !owner.isEmpty else { return nil }
    if let paid { return paid.reportFields(room: room, label: reason.label) }
    return line.reportFields(room: room, reason: reason)
  }
}
struct LiveSender {
  let room, uid: Int64
  let owner: String?, name: String, medal: String?, isAnchor: Bool
  var mention: String { "@" + name + " " }
  func shieldTarget(in currentRoom: Int64) -> (uid: Int64, owner: String)? {
    guard currentRoom == room, room > 0, uid > 0, let owner, !owner.isEmpty, owner != String(uid) else { return nil }
    return (uid, owner)
  }
  var privateMessageUID: Int64? {
    guard let owner, !owner.isEmpty, owner != String(uid) else { return nil }
    return uid
  }
}
extension LiveLine {
  func tapTarget(_ part: LiveTapPart, room canonical: Int64, anchor: Int64? = nil,
    owner: String?, paid: SuperChatMessage? = nil) -> LiveTapTarget? {
    guard canonical > 0, room == canonical, part != .blank else { return nil }
    if let paid, paid.id != paidID || paid.uid != uid || paid.text != text { return nil }
    let sender = uid.flatMap { id -> LiveSender? in
      guard id > 0 else { return nil }
      return LiveSender(room: canonical, uid: id, owner: owner, name: name.isEmpty ? "UID \(id)" : name,
        medal: medal ?? paid?.medal, isAnchor: anchor == id)
    }
    if part == .body {
      guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
      return .message(.init(line: self, owner: owner, room: canonical, paid: paid, sender: sender))
    }
    guard let sender, part != .nickname || !name.isEmpty, part != .anchor || sender.isAnchor,
      part != .medal || !(sender.medal ?? "").isEmpty else { return nil }
    return .sender(sender)
  }
}

struct LiveSenderCard {
  struct Response: Decodable {
    struct Profile: Decodable {
      struct Level: Decodable { let current_level: Int? }
      let mid: ServiceID, name: String?, face: String?, level_info: Level?
      let fans: ServiceID?, friend: ServiceID?
    }
    let card: Profile, following: Bool?
  }
  let sender: LiveSender, name: String, face: String?, level: Int?
  let followers: Int64?, following: Int64?, followed: Bool?
  init(sender: LiveSender, response: Response) throws {
    let profile = response.card
    guard profile.mid.number == sender.uid else { throw ServiceError("用户信息不匹配") }
    self.sender = sender
    name = profile.name.flatMap { $0.isEmpty ? nil : $0 } ?? sender.name
    face = profile.face
    level = profile.level_info?.current_level
    followers = profile.fans?.number
    following = profile.friend?.number
    followed = sender.owner == nil ? nil : response.following
  }
}

/// Keep the entry order, including a direct-link room with no directory card.
struct LiveRoomNeighbors {
  let owner: String?, mobile: Bool, area: Int?, child: String?, sort: String?
  private(set) var ids: [Int64] = []
  private(set) var nextPage: Int?
  private var seen = Set<Int64>()
  private var cards: [Int64: LiveRoom] = [:]
  struct Destination {
    let room: Int64, card: LiveRoom?
    var cover: String? { [card?.cover, card?.user_cover, card?.system_cover].compactMap { $0 }.first { !$0.isEmpty } }
  }
  init(entry: Int64, owner: String?, mobile: Bool = false, area: Int? = nil, child: String? = nil,
    sort: String? = nil, seed: [LiveRoom] = [], nextPage: Int? = 1) throws {
    guard entry > 0 else { throw ServiceError("直播间无效") }
    self.owner = owner
    self.mobile = mobile
    self.area = area
    self.child = child
    self.sort = sort
    self.nextPage = nextPage.flatMap { (1...10000).contains($0) ? $0 : nil }
    insert(seed)
    if cards[entry] == nil { seen.insert(entry); ids.insert(entry, at: 0) }
  }
  private mutating func insert(_ rows: [LiveRoom]) {
    for row in rows where (row.liveStatus ?? 1) == 1 && (row.viewer == nil || row.viewer == owner) {
      if cards[row.id] == nil {
        if seen.insert(row.id).inserted { ids.append(row.id) }
        cards[row.id] = row
      }
    }
  }
  mutating func append(_ rows: [LiveRoom], page: Int, next: String?) {
    guard page == nextPage else { return }
    insert(rows)
    nextPage = next.flatMap(Int.init).flatMap { $0 > page && $0 <= 10000 ? $0 : nil }
  }
  func adjacent(to current: Int64, step: Int) -> Destination? {
    guard step == 1 || step == -1, let index = ids.firstIndex(of: current),
      ids.indices.contains(index + step) else { return nil }
    let id = ids[index + step]
    return .init(room: id, card: cards[id])
  }
}
