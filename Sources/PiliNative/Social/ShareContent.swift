import Foundation

enum ShareContent {
  static func message(title: String, url: URL, activity: String) -> String? {
    let id = activity.lowercased()
    guard ["com.tencent.xin", "com.tencent.wechat", "com.tencent.mqq", "com.tencent.qq"].contains(where: {
      id == $0 || id.hasPrefix($0 + ".")
    }) else { return nil }
    let text = title.trimmingCharacters(in: .whitespacesAndNewlines)
    return text.isEmpty ? url.absoluteString : "【" + text + "】" + url.absoluteString
  }

  static func resolve(_ original: URL, status: Int, data: Data) -> URL {
    struct Reply: Decodable {
      struct Link: Decodable { let content: String }
      let code: Int, data: Link?
    }
    guard status == 200, data.count < 65536,
      let reply = try? JSONDecoder().decode(Reply.self, from: data), reply.code == 0,
      let content = reply.data?.content, let link = URL(string: content),
      link.scheme == "https", link.host == "b23.tv", link.user == nil, link.password == nil,
      link.port == nil, link.path.count > 1 else { return original }
    return link
  }
}
