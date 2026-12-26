import Foundation

struct UpstreamRelease: Codable, Identifiable {
  let tag_name: String, created_at: Date, body: String?, draft: Bool?, prerelease: Bool?
  var id: String { tag_name }
  struct Asset: Codable { let name: String, browser_download_url: String }
  var assets: [Asset]? = nil
  var packages: [String] {
    guard eligible else { return [] }
    return (assets ?? []).compactMap { asset in
      let name = asset.name
      guard name.lowercased().hasSuffix(".ipa"), (5...180).contains(name.utf8.count),
        name.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || [45,46,95].contains($0) }),
        asset.browser_download_url == Self.project.absoluteString + "/releases/download/" + tag_name + "/" + name
      else { return nil }
      return name
    }
  }
  func installerURL(package: String) -> URL? {
    guard newer, packages.contains(package) else { return nil }
    let download = Self.project.absoluteString + "/releases/download/" + tag_name + "/" + package
    var parts = URLComponents()
    parts.scheme = "apple-magnifier"
    parts.host = "install"
    parts.queryItems = [.init(name: "url", value: download)]
    return parts.url
  }
  /// This app's own repository (轻哩 LiLite): source, releases and issue reports.
  static let lilite = URL(string: "https://github.com/oodexf/LiLite")!
  static let project = lilite
  /// The installed version; a release tagged above it is offered as an update.
  static let pinned = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
  var page: URL { Self.project.appendingPathComponent("releases/tag").appendingPathComponent(tag_name) }
  private static func parts(_ tag: String) -> [Int]? {
    guard tag.utf8.count <= 100 else { return nil }
    let number = tag.hasPrefix("v") ? tag.dropFirst() : tag[...]
    let fields = number.split(separator: ".", omittingEmptySubsequences: false)
    guard (2...3).contains(fields.count), fields.allSatisfy({
      !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) } && Int($0) != nil
    }) else { return nil }
    return fields.compactMap { Int($0) }
  }
  var eligible: Bool { draft != true && prerelease != true && Self.parts(tag_name) != nil }
  var newer: Bool { newer(than: Self.pinned) }
  func newer(than installed: String) -> Bool {
    guard eligible, let lhs = Self.parts(tag_name), let rhs = Self.parts(installed) else { return false }
    return (rhs + [0]).prefix(3).lexicographicallyPrecedes((lhs + [0]).prefix(3))
  }
  static func firstStable(in data: Data) throws -> Self? {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    return try decoder.decode([Self].self, from: data).first(where: { $0.eligible })
  }
}
