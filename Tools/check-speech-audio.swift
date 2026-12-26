import Foundation

struct AudioMeasurements: Codable {}
func httpsURL(_ raw: String) -> URL? {
  guard let url = URL(string: raw), url.scheme == "https", url.host != nil else { return nil }
  return url
}

@main struct CheckSpeechAudio {
  static func main() throws {
    func track(_ id: Int, _ rate: Int, _ codec: String, _ path: String) -> [String: Any] {
      ["id": id, "bandwidth": rate, "codecs": codec, "baseUrl": path.isEmpty ? "" : "https://cdn.example.org/" + path,
       "SegmentBase": ["Initialization": "0-9", "indexRange": "10-19"]]
    }
    let current = track(30250, 600000, "ec-3", "dolby")
    func formats(_ audio: [[String: Any]]) throws -> DashFormats {
      let bytes = try JSONSerialization.data(withJSONObject: ["video": [], "audio": audio, "dolby": ["audio": [current]]])
      return try JSONDecoder().decode(DashFormats.self, from: bytes).withLanguages(nil, "zh")
    }
    let invalid = [track(1, 0, "mp4a.40.2", "unknown"), track(2, 1, "flac", "lossless"), track(3, 10, "mp4a.40.2", "")]
    let d = try formats(invalid + [track(30216, 120000, "mp4a.40.2", "high"), track(30232, 64000, "MP4A.40.5", "low")])
    let playing = d.audio!.last!
    precondition(d.speechURL(language: "zh", playing: playing)?.lastPathComponent == "low")
    precondition(d.speechURL(language: "en", playing: playing) == nil)
    let fallback = try formats(invalid)
    precondition(fallback.speechURL(language: "zh", playing: playing)?.lastPathComponent == "dolby")
  }
}
