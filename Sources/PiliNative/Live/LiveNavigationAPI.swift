import Foundation

extension BiliAPI {
  func reportLiveMessage(_ message: LiveMessageActions, reason: LiveReportReason, in room: Int64) async throws {
    guard let request = message.reportRequest(reason, in: room) else { throw ServiceError("此留言无法举报") }
    try Task.checkCancellation()
    try await submit(request.path, request.fields, expectedAccount: request.owner, service: .live)
  }

  func shieldLiveSender(_ sender: LiveSender, in room: Int64) async throws {
    guard let target = sender.shieldTarget(in: room) else { throw ServiceError("无法屏蔽该发送者") }
    try Task.checkCancellation()
    try await changeLiveShield(room: room, sender: target.uid, adding: true, owner: target.owner)
  }

  func liveSenderCard(_ sender: LiveSender) async throws -> LiveSenderCard {
    let response = try await read("/x/web-interface/card", ["mid": String(sender.uid), "photo": "false"],
      expectedAccount: sender.owner ?? "", as: LiveSenderCard.Response.self)
    try Task.checkCancellation()
    return try LiveSenderCard(sender: sender, response: response)
  }
}

extension LiveRoomNeighbors {
  /// Use the same account as the directory (main for web areas, recommendation otherwise).
  mutating func loadMore() async throws {
    guard let page = nextPage else { return }
    let result: Page<LiveRoom>
    try Task.checkCancellation()
    if mobile {
      result = try await BiliAPI.shared.mobileLiveRooms(page: page, owner: owner, area: area,
        child: child, sort: sort).page
    } else {
      result = try await BiliAPI.shared.rooms(area: area, child: child, page: page, expectedAccount: owner ?? "")
    }
    try Task.checkCancellation()
    append(result.items, page: page, next: result.next)
  }
}
