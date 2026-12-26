import Foundation

enum GuestSpaceDynamics {
  static let path = "/x/polymer/web-dynamic/v1/feed/space"

  static func applies(_ path: String, account: String?) -> Bool {
    path == Self.path && account == ""
  }

  static func fields(_ original: [String: String]) -> [String: String] {
    var result = original
    result["web_location"] = "333.1387"
    result["platform"] = "web"
    result["dm_img_list"] = "[]"
    result["dm_img_inter"] = #"{"ds":[],"wh":[0,0,0],"of":[0,0,0]}"#
    return result
  }

  static func referer(_ fields: [String: String]) -> String? {
    guard let raw = fields["host_mid"], let mid = Int64(raw), mid > 0 else { return nil }
    return "https://space.bilibili.com/\(mid)/dynamic"
  }

  // The guest endpoint can return a successful empty first page for an active creator, and an
  // empty page cannot tell "none" from "guests get none": ask to log in either way.
  // Check raw rows before local filters, and leave an empty final page alone.
  static func validate(_ data: [String: Any], offset: String?) throws {
    if (offset ?? "").isEmpty, (data["items"] as? [Any] ?? []).isEmpty,
      data["has_more"] as? Bool != true {
      throw ServiceError("登录后查看动态")
    }
  }

  static func failure(_ error: ServiceError) -> ServiceError {
    switch error.code {
    case -352, -101: return ServiceError("登录后查看动态", code: error.code)
    default: return error
    }
  }
}
