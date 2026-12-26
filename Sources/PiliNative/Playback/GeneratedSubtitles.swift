import Foundation

enum SubtitleGenerationProgress: Sendable {
  case downloading(Int64, Int64), preparingModel, recognizing(Double), saving
}

/// Online adapters must be explicitly selected by a caller. No implicit network fallback.
protocol SubtitleTranscriber: Sendable {
  func transcribe(_ file: URL, locale: Locale, limit: Double?,
    progress: @escaping @Sendable (SubtitleGenerationProgress) -> Void) async throws -> [SubtitleCue]
}

struct GeneratedSubtitles: Codable, Sendable {
  let locale: String
  let cues: [SubtitleCue]
  struct Key: Equatable, Sendable {
    let owner: String, cid: Int64, language: String, preview: Bool
    var filename: String {
      let id = (owner + ":" + language).utf8.map { String(format: "%02x", $0) }.joined()
      return "\(cid)-\(preview ? "preview" : "full")-\(id).json"
    }
  }
  var name: String {
    let lang = Locale(identifier: "zh_CN").localizedString(forLanguageCode: Locale(identifier: locale).language.languageCode?.identifier ?? locale) ?? locale
    return lang + " · 本机生成（AI）"
  }
  static func merged(_ words: [SubtitleCue], limit: Double) -> [SubtitleCue] {
    var result = [SubtitleCue]()
    for word in words where word.from >= 0 && word.from < limit && word.to > word.from {
      let end = min(limit, word.to)
      if let last = result.last, word.from >= last.from, word.from - last.to < 0.65,
        end - last.from <= 5, last.content.count + word.content.count <= 30,
        last.content.last.map({ !"。？！.!?".contains($0) }) == true {
        let space = last.content.last?.isASCII == true && word.content.first?.isASCII == true ? " " : ""
        result[result.count - 1] = .init(from: last.from, to: max(last.to,end), content: last.content + space + word.content)
      } else { result.append(.init(from: word.from, to: end, content: word.content)) }
    }
    return result
  }
}

actor GeneratedSubtitleStore {
  static let shared = GeneratedSubtitleStore()
  private let root: URL
  init(root: URL = URL.applicationSupportDirectory.appendingPathComponent("GeneratedSubtitles")) { self.root = root }
  func read(_ key: GeneratedSubtitles.Key) throws -> GeneratedSubtitles {
    let data = try Data(contentsOf: root.appendingPathComponent(key.filename))
    guard data.count <= SubtitleDocument.maxBytes else { throw ServiceError("字幕文件过大") }
    return try JSONDecoder().decode(GeneratedSubtitles.self, from: data)
  }
  func save(_ value: GeneratedSubtitles, key: GeneratedSubtitles.Key) throws {
    let bytes = try JSONEncoder().encode(value)
    guard bytes.count <= SubtitleDocument.maxBytes else { throw ServiceError("字幕文件过大") }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    try Task.checkCancellation()
    try bytes.write(to: root.appendingPathComponent(key.filename), options: [.atomic, .completeFileProtection])
  }
}

enum SubtitleAudioDownload {
  static func write(to file: URL, progress: @escaping @Sendable (SubtitleGenerationProgress) -> Void,
    read: (Int64, Int64) async throws -> (Data, Int64)) async throws {
    try Data().write(to: file)
    let output = try FileHandle(forWritingTo: file)
    defer { try? output.close() }
    var offset: Int64 = 0, total: Int64?, retries = 0
    repeat {
      try Task.checkCancellation()
      let last = offset + min((total ?? Int64.max) - offset, 1024 * 1024) - 1
      let packet: (Data, Int64)
      do { packet = try await read(offset, last) }
      catch let e as URLError where [.networkConnectionLost, .timedOut, .cannotConnectToHost, .notConnectedToInternet].contains(e.code) && retries < 3 {
        retries += 1
        try await Task.sleep(for: .milliseconds(300 * retries))
        continue
      }
      let (bytes, length) = packet
      guard (total == nil || total == length), length > offset,
        bytes.count == min(length, last + 1) - offset else { throw ServiceError("下载的音频分段不完整") }
      try output.write(contentsOf: bytes)
      total = length
      offset += Int64(bytes.count)
      progress(.downloading(offset, length))
    } while total != offset
  }
}
