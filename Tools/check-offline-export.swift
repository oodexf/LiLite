import AVFoundation

@main struct CheckOfflineExport {
  @MainActor static func main() async throws {
    let input = URL(fileURLWithPath: CommandLine.arguments[1])
    let asset = try await OfflineExport.asset([("video", input)])
    let source = try await asset.loadTracks(withMediaType: .video).first!
    let codec = try await source.load(.formatDescriptions).first!.mediaSubType
    for format in [OfflineExportFormat.mp4, .mov] {
      let output = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension(format.rawValue)
      defer { try? FileManager.default.removeItem(at: output) }
      try await OfflineExport.write(asset, to: output, format: format) { value in precondition((0...1).contains(value)) }
      let track = try await AVURLAsset(url: output).loadTracks(withMediaType: .video).first!
      let result = try await track.load(.formatDescriptions).first!.mediaSubType
      precondition(codec == result)
      print(format, codec)
    }
  }
}
