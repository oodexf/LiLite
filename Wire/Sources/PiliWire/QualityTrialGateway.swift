import Foundation
import SwiftProtobuf

public enum QualityTrialGateway {
  public static let path = "/bilibili.app.playerunite.v1.Player/PlayViewUnite"
  public struct Status: Sendable {
    public let eligible: Bool
    public let remaining, start, length, qualityType: Int32
  }
  public static func request(aid: Int64, cid: Int64, bvid: String, activate: Bool,
    exchange: @Sendable (Data) async throws -> GatewayReply) async throws -> Status? {
    guard aid > 0, cid > 0 else { throw WireError.invalid("无效的视频编号") }
    var request = PiliTrialRequest()
    request.bvid = bvid
    request.vod.aid = aid
    request.vod.cid = cid
    request.vod.qn = 129
    request.vod.fnval = 4048
    request.vod.fourk = true
    request.vod.forceHost = 2
    request.vod.isNeedTrial = activate
    let frame = try WireFrame.encode(request.serializedData())
    let reply = try PiliTrialReply(serializedBytes: WireFrame.decode(try await exchange(frame)))
    guard reply.hasQnTrialInfo else { return nil }
    let info = reply.qnTrialInfo
    return Status(eligible: info.trialAble, remaining: info.remainingTimes, start: info.start,
      length: info.timeLength, qualityType: info.trialQualityType)
  }
}
