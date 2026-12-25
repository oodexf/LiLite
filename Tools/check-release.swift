import Foundation

@main struct CheckRelease {
  static func main() throws {
    let data = Data(#"""
      [
        {"tag_name":"mac-v1.0.2","created_at":"2099-01-01T00:00:00Z"},
        {"tag_name":"v3.0.0","created_at":"2026-01-01T00:00:00Z","prerelease":true},
        {"tag_name":"2.1.0","created_at":"2026-01-01T00:00:00Z","draft":true},
        {"tag_name":"v1.0.80","created_at":"2026-01-01T00:00:00Z"},
        {"tag_name":"1.0.79","created_at":"2026-01-01T00:00:00Z"}
      ]
      """#.utf8)
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    let rows = try decoder.decode([UpstreamRelease].self, from: data)
    let selected = try UpstreamRelease.firstStable(in: data)
    precondition(selected?.tag_name == "v1.0.80")
    precondition(rows.prefix(3).allSatisfy { !$0.newer(than: "1.0.26") })
    precondition(rows[3].newer(than: "1.0.9") && !rows[3].newer(than: "1.0.80"))
    precondition(rows[4].eligible && !rows[4].newer(than: "invalid"))
    let empty = try UpstreamRelease.firstStable(in: Data("[]".utf8))
    precondition(empty == nil)
  }
}
