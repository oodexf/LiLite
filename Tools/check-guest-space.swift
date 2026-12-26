import Foundation

@main struct CheckGuestSpace {
  static func main() throws {
    let path = "/x/polymer/web-dynamic/v1/feed/space"
    precondition(GuestSpaceDynamics.applies(path, account: ""))
    precondition(!GuestSpaceDynamics.applies(path, account: "123"))
    precondition(!GuestSpaceDynamics.applies(path, account: nil))
    precondition(!GuestSpaceDynamics.applies(path + "/search", account: ""))
    precondition(!GuestSpaceDynamics.applies("/x/polymer/web-dynamic/v1/feed/all", account: ""))
    for cursor in ["", "opaque+/="] {
      let fields = ["host_mid": "946974", "offset": cursor, "type": "all", "features": "itemOpusStyle",
        "timezone_offset": "-480", "q": "测试"]
      let signed = WebQuery.signed(GuestSpaceDynamics.fields(fields), mix: "test") { bytes in
        let canonical = String(decoding: bytes, as: UTF8.self)
        precondition(canonical.contains("host_mid=946974&offset="))
        precondition(canonical.contains("web_location=333.1387&wts="))
        precondition(cursor.isEmpty || canonical.contains("offset=opaque%2B%2F%3D&"))
        return "digest"
      }
      precondition(signed["dm_img_list"] == "[]" && signed["dm_img_inter"] != nil && signed["platform"] == "web")
      precondition(fields.allSatisfy { signed[$0.key] == $0.value })
      precondition(signed["w_rid"] == "digest" && signed["wts"] != nil)
      precondition(GuestSpaceDynamics.referer(signed) == "https://space.bilibili.com/946974/dynamic")
    }
    precondition(GuestSpaceDynamics.referer(["host_mid": "1/other"]) == nil)
    let empty: [String: Any] = ["items": [], "has_more": false]
    do {
      try GuestSpaceDynamics.validate(empty, offset: nil)
      preconditionFailure("missing guest hint")
    } catch let error as ServiceError { precondition(error.message.contains("登录")) }
    try GuestSpaceDynamics.validate(empty, offset: "next")
    try GuestSpaceDynamics.validate(["items": [["id_str": "1"]]], offset: nil)
    try GuestSpaceDynamics.validate(["items": [], "has_more": true], offset: nil)
    for code in [-352, -101, -404] {
      let error = GuestSpaceDynamics.failure(ServiceError("原始错误", code: code))
      precondition(error.code == code && error.message == (code == -404 ? "原始错误" : "登录后查看动态"))
    }
  }
}
