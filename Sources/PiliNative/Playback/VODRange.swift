import AVFoundation

extension VODAcceleration {
  static var enabled: Bool { workers(UserDefaults.standard.integer(forKey: key)) > 0 }
  static var airPlay: Bool {
    AVAudioSession.sharedInstance().currentRoute.outputs.contains { $0.portType == .airPlay }
  }
  func video(_ start: Int64, _ end: Int64, urls: [URL], reference: URL,
    total: Int64? = nil, transport: RangeTransport) async throws -> Data? {
    guard Self.enabled, !Self.airPlay else { return nil }
    return try await read(start, end, urls: urls, total: total) { url, a, b in
      var r = URLRequest(url: url, timeoutInterval: 6)
      r.httpShouldHandleCookies = false
      MediaClientIdentity.expected(for: url).apply(to: &r, reference: reference)
      r.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
      r.setValue("bytes=\(a)-\(b)", forHTTPHeaderField: "Range")
      let result = try await transport.response(r, limit: Int(b - a + 1))
      return (result.data, result.total)
    }
  }
}
