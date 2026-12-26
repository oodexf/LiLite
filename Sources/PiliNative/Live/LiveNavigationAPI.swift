import Foundation

extension BiliAPI {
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
