import AVFoundation

enum OfflineExportFormat: String, Identifiable { case mp4, mov; var id: String { rawValue } }

enum OfflineExport {
  /// Separate DASH files share a timeline. Legacy movie parts follow one another.
  static func asset(_ parts: [(String, URL)]) async throws -> AVAsset {
    if parts.count == 1, parts[0].0 == "movie" { return AVURLAsset(url: parts[0].1) }
    let composition = AVMutableComposition()
    var video: AVMutableCompositionTrack?, audio: AVMutableCompositionTrack?
    var cursor = CMTime.zero
    for (part, url) in parts {
      try Task.checkCancellation()
      let source = AVURLAsset(url: url)
      let legacy = LegacyMediaComponents.isPart(part)
      var duration = CMTime.zero
      for kind in [AVMediaType.video, .audio] where legacy || (kind == .video ? part == "video" : part == "audio") {
        guard let input = try await source.loadTracks(withMediaType: kind).first else {
          if legacy && kind == .audio { continue }
          throw ServiceError("缓存缺少音视频轨道")
        }
        let existing = kind == .video ? video : audio
        guard let track = existing ?? composition.addMutableTrack(withMediaType: kind,
          preferredTrackID: kCMPersistentTrackID_Invalid) else { throw ServiceError("无法创建导出轨道") }
        let range = try await input.load(.timeRange)
        try track.insertTimeRange(range, of: input, at: cursor)
        if kind == .video {
          if video == nil { track.preferredTransform = try await input.load(.preferredTransform) }
          video = track
        } else { audio = track }
        duration = CMTimeMaximum(duration, range.duration)
      }
      if legacy { cursor = CMTimeAdd(cursor, duration) }
    }
    guard video != nil else { throw ServiceError("缓存中没有视频轨道") }
    return composition
  }

  @MainActor static func write(_ asset: AVAsset, to url: URL, format: OfflineExportFormat,
    progress: @escaping @MainActor (Double) -> Void) async throws {
    let type: AVFileType = format == .mp4 ? .mp4 : .mov
    guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetPassthrough),
      session.supportedFileTypes.contains(type) else { throw ServiceError("当前格式无法无损封装，请尝试另一种容器") }
    session.outputURL = url
    session.outputFileType = type
    let monitor = Task { @MainActor in
      while !Task.isCancelled {
        progress(min(0.99, Double(session.progress)))
        do { try await Task.sleep(for: .milliseconds(200)) } catch { break }
      }
    }
    defer { monitor.cancel() }
    try Task.checkCancellation()
    await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        session.exportAsynchronously { continuation.resume() }
        if Task.isCancelled { session.cancelExport() }
      }
    } onCancel: { session.cancelExport() }
    try Task.checkCancellation()
    guard session.status == .completed else { throw session.error ?? ServiceError("无损导出失败") }
  }
}
