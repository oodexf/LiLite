import Foundation

// Stand-ins for unrelated app types when compiling OfflineVideo and OfflineIndexStore alone.
struct AudioMeasurements: Codable {}
struct EpisodeClip: Codable {}
struct ServiceError: Error { init(_ message: String) {} }
enum LegacyMediaComponents { static func ordered(_ parts: [String]) -> Bool { false } }

@main struct CheckOfflineAudio {
  static func main() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: root) }
    let index = root.appendingPathComponent("index.json")
    let legacy = #"[{"bvid":"BV1xx411c7mD","cid":9,"title":"test","part":"P1","cacheOwner":"123","scoped":true,"phase":"saved","added":0}]"#
    try Data(legacy.utf8).write(to: index)
    let video = try OfflineIndexStore.load(index).rows[0]
    precondition(!video.isAudioOnly && video.id == "BV1xx411c7mD-9~u123")
    var audio = video
    audio.audioOnly = true
    precondition(audio.id == video.id + "~a" && audio.components == ["audio"])
    precondition(!audio.matchesOwner("456") && audio.matchesOwner("123"))
    try OfflineIndexStore.save([video, audio], index)
    let saved = try OfflineIndexStore.load(index)
    precondition(saved.rows.map(\.id) == [video.id, audio.id])
    try Data("broken".utf8).write(to: index)
    let backup = try OfflineIndexStore.load(index)
    precondition(backup.recovered && backup.rows.map(\.id) == [video.id, audio.id])
  }
}
