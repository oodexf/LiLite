import AVFoundation
import Speech

struct LocalSpeech: SubtitleTranscriber {
  typealias Progress = @Sendable (SubtitleGenerationProgress) -> Void
  func transcribe(_ file: URL, locale: Locale, limit: Double?, progress: @escaping Progress) async throws -> [SubtitleCue] {
    let asset = AVURLAsset(url: file)
    let duration = try await asset.load(.duration).seconds
    let end = min(duration, limit ?? duration)
    guard end.isFinite, end > 0 else { throw ServiceError("无法读取音轨时长") }
    progress(.preparingModel)
    if #available(iOS 26, macOS 26, *), SpeechTranscriber.isAvailable,
      let language = await SpeechTranscriber.supportedLocale(equivalentTo: locale) {
      let module = SpeechTranscriber(locale: language, preset: .transcription)
      if let request = try await AssetInventory.assetInstallationRequest(supporting: [module]) {
        try await request.downloadAndInstall()
      }
      try Task.checkCancellation()
      let audio = try await Self.clip(asset, from: 0, to: end)
      defer { try? FileManager.default.removeItem(at: audio) }
      let analyzer = SpeechAnalyzer(modules: [module])
      return try await withTaskCancellationHandler {
        var cues = [SubtitleCue]()
        let input = try AVAudioFile(forReading: audio)
        try await analyzer.start(inputAudioFile: input, finishAfterFile: true)
        for try await result in module.results where result.isFinal {
          try Task.checkCancellation()
          let range = result.range
          cues.append(.init(from: range.start.seconds, to: range.end.seconds, content: String(result.text.characters)))
          progress(.recognizing(min(1,range.end.seconds / end)))
        }
        try Task.checkCancellation()
        return GeneratedSubtitles.merged(cues, limit: end)
      } onCancel: { Task { await analyzer.cancelAndFinishNow() } }
    }
    guard let recognizer = SFSpeechRecognizer(locale: locale), recognizer.supportsOnDeviceRecognition else {
      throw ServiceError("此设备不支持该语言的本机识别")
    }
    let status = await withCheckedContinuation { c in SFSpeechRecognizer.requestAuthorization { c.resume(returning: $0) } }
    guard status == .authorized else { throw ServiceError("请在系统设置中允许语音识别") }
    var cues = [SubtitleCue](), start = 0.0
    while start < end {
      try Task.checkCancellation()
      let stop = min(start + 48, end)
      let audio = try await Self.clip(asset, from: start, to: stop)
      defer { try? FileManager.default.removeItem(at: audio) }
      let request = SFSpeechURLRecognitionRequest(url: audio)
      request.requiresOnDeviceRecognition = true
      request.shouldReportPartialResults = false
      let results = AsyncThrowingStream<[SubtitleCue], Error> { continuation in
        let offset = start
        let task = recognizer.recognitionTask(with: request) { value, error in
          if let value, value.isFinal {
            continuation.yield(value.bestTranscription.segments.map {
              .init(from: offset + $0.timestamp, to: offset + $0.timestamp + $0.duration, content: $0.substring)
            })
            continuation.finish()
          } else if let error {
            let e = error as NSError
            if e.domain == "kAFAssistantErrorDomain" && e.code == 1110 { continuation.finish() }
            else { continuation.finish(throwing: error) }
          }
        }
        continuation.onTermination = { _ in task.cancel() }
      }
      for try await rows in results { cues += rows }
      try Task.checkCancellation()
      start = stop
      progress(.recognizing(start / end))
    }
    return GeneratedSubtitles.merged(cues, limit: end)
  }

  static func clip(_ asset: AVAsset, from: Double, to: Double) async throws -> URL {
    guard let export = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A)
    else { throw ServiceError("无法转换当前音轨") }
    let file = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".m4a")
    export.outputURL = file
    export.outputFileType = .m4a
    export.timeRange = CMTimeRange(start: CMTime(seconds: from, preferredTimescale: 600),
      end: CMTime(seconds: to, preferredTimescale: 600))
    await withTaskCancellationHandler {
      await withCheckedContinuation { c in
        export.exportAsynchronously { c.resume() }
        if Task.isCancelled { export.cancelExport() }
      }
    } onCancel: { export.cancelExport() }
    guard !Task.isCancelled, export.status == .completed else {
      try? FileManager.default.removeItem(at: file)
      try Task.checkCancellation()
      throw export.error ?? ServiceError("音轨转换失败")
    }
    return file
  }
}
