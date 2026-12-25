import Foundation

@main struct CheckVideoDimensions {
  static func main() async throws {
    let input = #"[{"cid":1,"dimension":{"width":720,"height":1280}},{"cid":2,"dimension":{"width":720,"height":720}}]"#
    let pages = try JSONDecoder().decode([VideoDimensions.Page].self, from: Data(input.utf8))
    precondition(VideoDimensions.find(in: pages, cid: nil)?.vertical == true)
    precondition(VideoDimensions.find(in: pages, cid: 2)?.vertical == false)
    precondition(VideoDimensions.find(in: pages, cid: 3) == nil)
    func check(_ json: String, _ expected: Bool?) throws {
      let size = try JSONDecoder().decode(VideoDimensions.self, from: Data(json.utf8))
      precondition(size.vertical == expected)
    }
    try check(#"{"width":0,"height":720}"#, nil)
    try check(#"{"width":1280,"height":720}"#, false)
    try check(#"{"width":1280,"height":720,"rotate":1}"#, true)
    try check(#"{"width":720,"height":1280,"rotate":1}"#, false)
    try check(#"{"width":720,"height":720,"rotate":1}"#, false)
    try check(#"{"width":"bad","height":720,"rotate":false}"#, nil)
    try check(#"{"width":480,"height":720,"rotate":"bad"}"#, true)
    try check("false", nil)
    let counter = Counter()
    let cache = FeedDimensions()
    await withTaskGroup(of: Void.self) { group in
      for i in 0..<24 {
        group.addTask {
          let cid: Int64? = i % 4 == 0 ? nil : Int64(i % 4)
          _ = await cache.lookup(bvid: cid == nil ? "first" : String(i), cid: cid) {
            await counter.fetch()
            return pages
          }
        }
      }
    }
    await counter.verify()
  }
}

private actor Counter {
  var active = 0, peak = 0, calls = 0
  func fetch() async {
    calls += 1
    active += 1
    peak = max(active, peak)
    try? await Task.sleep(for: .milliseconds(20))
    active -= 1
  }
  func verify() { precondition(peak == 2 && calls == 4) }
}
