import Foundation
import AVFoundation

@main struct CheckLocalSubtitles {
  static func main() async throws {
    let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = GeneratedSubtitleStore(root: root)
    let key = GeneratedSubtitles.Key(owner: "10", cid: 11, language: "zh", preview: true)
    let words = GeneratedSubtitles.merged([.init(from: 0, to: 1, content: "你"),
      .init(from: 1.1, to: 2, content: "好"), .init(from: 3, to: 4, content: "试"),
      .init(from: 4, to: 5, content: "看")], limit: 3.5)
    precondition(words.count == 2 && words[0].content == "你好" && words[1].to == 3.5)
    try await store.save(.init(locale: "zh-CN", cues: words), key: key)
    let restored = try await store.read(key)
    precondition(restored.cues == words && restored.name.contains("本机生成"))
    for other in [GeneratedSubtitles.Key(owner: "11", cid: 11, language: "zh", preview: true),
      .init(owner: "10", cid: 11, language: "zh", preview: false), .init(owner: "10", cid: 11, language: "en", preview: true)] {
      let miss = try? await store.read(other)
      precondition(miss == nil)
    }
    let file = root.appendingPathComponent("audio.m4a")
    let size = 1024 * 1024
    var starts = [Int64]()
    try await SubtitleAudioDownload.write(to: file, progress: { _ in }) { a, b in
      starts.append(a)
      if starts.count == 2 { throw URLError(.networkConnectionLost) }
      return (Data(repeating: a == 0 ? 1 : 2, count: a == 0 ? size : 9), Int64(size+9))
    }
    let data = try Data(contentsOf: file)
    precondition(starts == [0,1048576,1048576] && data.count == size+9 && data.last == 2)
    var attempts = 0
    do {
      try await SubtitleAudioDownload.write(to: file, progress: { _ in }) { _,_ in
        attempts += 1
        throw URLError(.timedOut)
      }
      fatalError()
    } catch { precondition(attempts == 4) }
    if let path = CommandLine.arguments.dropFirst().first {
      let clip = try await LocalSpeech.clip(AVURLAsset(url: URL(fileURLWithPath: path)), from: 0.1, to: 0.6)
      defer { try? FileManager.default.removeItem(at: clip) }
      let seconds = try await AVURLAsset(url: clip).load(.duration).seconds
      precondition(abs(seconds - 0.5) < 0.1)
    }
  }
}
