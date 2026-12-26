import Foundation

extension BiliAPI {
  func membership(expectedAccount uid: String) async throws -> Membership {
    guard !uid.isEmpty else { throw ServiceError("请先登录") }
    let result = try await read("/x/web-interface/nav", [:], expectedAccount: uid, as: Membership.self)
    guard String(result.mid) == uid, try await AccountJar.shared.localOwner() == uid else {
      throw ServiceError("账号已切换，请重新打开会员页")
    }
    return result
  }
}
