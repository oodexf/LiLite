import Foundation
import SwiftProtobuf
import XCTest
@testable import PiliWire

final class QualityTrialTests: XCTestCase {
  func testTrialOnlyOnExplicitRequest() async throws {
    for activate in [false, true] {
      let status = try await QualityTrialGateway.request(aid: 1, cid: 2, bvid: "BV1xx411c7mD", activate: activate) { frame in
        let request = try PiliTrialRequest(serializedBytes: frame.dropFirst(5))
        XCTAssertEqual(request.vod.isNeedTrial, activate)
        XCTAssertEqual(request.vod.cid, 2)
        XCTAssertTrue(request.vod.fourk)
        // PlayViewUniteReply field 7, eligibility, remaining count and duration.
        let data = Data([0x3a, 6, 8, 1, 16, 2, 32, 30])
        return .init(status: 200, contentType: "application/grpc", headers: ["grpc-status":"0"], data: try WireFrame.encode(data))
      }
      XCTAssertEqual(status?.eligible, true)
      XCTAssertEqual(status?.remaining, 2)
      XCTAssertEqual(status?.length, 30)
    }
  }
  func testMissingTrialIsUnknown() async throws {
    let value = try await QualityTrialGateway.request(aid: 1, cid: 2, bvid: "BV1xx411c7mD", activate: false) { _ in
      .init(status: 200, contentType: "application/grpc", headers: ["grpc-status":"0"], data: try WireFrame.encode(Data()))
    }
    XCTAssertNil(value)
  }
}
