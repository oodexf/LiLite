import AVFoundation
import UIKit

@MainActor protocol AmbientFrameSource {
  func frames() -> AsyncStream<AmbientFrame>
}

extension PlayerModel: AmbientFrameSource {
  func frames() -> AsyncStream<AmbientFrame> {
    AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
      let task = Task { @MainActor [weak self] in
        var attached: AVPlayerItem?
        var output: AVPlayerItemVideoOutput?
        let subscription = UUID()
        let renderer = (self?.engine as? MPVPlayer)?.renderer
        func detach() {
          if let output { attached?.remove(output) }
          attached = nil
          output = nil
        }
        defer {
          detach()
          renderer?.cancelAmbient(subscription)
          continuation.finish()
        }
        while !Task.isCancelled, let engine = self?.engine {
          let active = UIApplication.shared.applicationState == .active
            && !ProcessInfo.processInfo.isLowPowerModeEnabled && engine.timeControlStatus == .playing
          if !active {
            detach()
            renderer?.cancelAmbient(subscription)
          } else if let renderer {
            renderer.requestAmbient(subscription, continuation)
          } else if let player = engine.nativePlayer, let item = player.currentItem {
            if item !== attached {
              detach()
              let tap = AVPlayerItemVideoOutput(outputSettings: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_64RGBAHalf,
                AVVideoAllowWideColorKey: true,
                AVVideoColorPropertiesKey: [AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                  AVVideoTransferFunctionKey: AVVideoTransferFunction_Linear,
                  AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2]
              ])
              item.add(tap)
              attached = item
              output = tap
            }
            let time = player.currentTime()
            if let output {
              let frame = await Task.detached(priority: .utility) { () -> AmbientFrame? in
                guard output.hasNewPixelBuffer(forItemTime: time),
                  let buffer = output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: nil)
                  else { return nil }
                return AmbientPixels.frame(buffer)
              }.value
              if let frame, !Task.isCancelled, item === player.currentItem,
                engine.timeControlStatus == .playing { continuation.yield(frame) }
            }
          } else { detach() }
          do { try await Task.sleep(for: .milliseconds(250)) } catch { break }
        }
      }
      continuation.onTermination = { _ in task.cancel() }
    }
  }
}
