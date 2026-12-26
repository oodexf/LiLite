import Foundation

@main struct CheckVOD {
  static func main() async throws {
    let edge = URL(string: "https://cn-sh-edge-01.bilivideo.com/upgcxcode/a.m4s?x=1%2B2")!
    let backup = URL(string: "https://cn-hk-eq-bcache-01.bilivideo.com/upgcxcode/a.m4s?x=1%2B2")!
    for input in [edge, backup] {
      precondition(VODLine.ali.candidate([input])?.host == VODLine.ali.host)
      precondition(VODLine.customCandidate("https://CDN.example.org/", input: [input])?.absoluteString == "https://cdn.example.org/upgcxcode/a.m4s?x=1%2B2")
    }
    for host in ["http://x.org", "user" + "@" + "x.org", "x.org/a", "a..b.org", "127.0.0.1", "x.org:80", "bad.local"] {
      precondition(VODLine.customHost(host) == nil)
    }
    let name = UUID().uuidString
    let d = UserDefaults(suiteName: name)!
    defer { d.removePersistentDomain(forName: name) }
    d.set("custom.example.org", forKey: VODLine.customKey)
    d.set(true, forKey: VODLine.audioKey)
    d.set("audio.example.org", forKey: VODLine.customAudioKey)
    precondition(VODLine.current([edge], defaults: d).last == edge)
    precondition(VODLine.current([edge], audio: true, defaults: d).first?.host == "audio.example.org")
    precondition(VODLine.customCandidate("cdn.example.org", input: [URL(string: edge.absoluteString + "&token=secret")!]) == nil)
    precondition(VODAcceleration.workers(-1, cores: 1) == 4 && VODAcceleration.workers(-1, cores: 24) == 16)
    precondition(VODAcceleration.workers(0) == 0 && VODAcceleration.workers(5) == 0)
    let urls = [edge, backup]
    precondition(VODAcceleration.nodes([edge, edge, URL(fileURLWithPath: "/a"), backup]) == urls)
    for code in [403, 412, 429, 503] {
      do {
        let result = try await VODAcceleration(setting: 4).read(0, 200000, urls: urls) { _, _, _ in
          throw RangeHTTPStatus(code: code)
        }
        precondition(result == nil && (code == 403 || code == 503))
      } catch let status as RangeHTTPStatus {
        precondition(status.code == code && (code == 412 || code == 429))
      }
    }
    for n in [4, 8, 16] {
      let loader = VODAcceleration(setting: n)
      let result = try await loader.read(17, 1048592, urls: urls) { url, a, b in
        let index = Int(a - 17) / (1048576 / n)
        precondition(url == urls[index % 2])
        if index == 0 { try await Task.sleep(for: .milliseconds(5)) }
        return (Data(repeating: UInt8(index), count: Int(b - a + 1)), 2000000)
      }
      precondition(result?.count == 1048576)
      for i in 0..<n { precondition(result?[i * (1048576 / n)] == UInt8(i)) }
      let invalid = try await loader.read(0, 200000, urls: urls) { _, a, b in
        (Data(count: Int(b - a + 1)), a == 0 ? 300000 : 300001)
      }
      precondition(invalid == nil)
      let disabled = try await loader.read(0, 200000, urls: urls) { _, _, _ in fatalError() }
      precondition(disabled == nil)
    }
  }
}
