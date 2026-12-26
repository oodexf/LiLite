import CoreImage
import CoreVideo
import Foundation

struct AmbientFrame: Sendable {
  let image: CGImage
  let extendedRange: Bool
  let headroom: Float
}

/// Keep transfer conversion and scaling in extended linear light. Read back only
/// the tiny result, so the peak and the delivered pixels describe the same frame.
enum AmbientPixels {
  static let linear = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!
  private static let context = CIContext(options: [.workingColorSpace: linear,
    .workingFormat: CIFormat.RGBAh, .cacheIntermediates: false])

  static func frame(_ buffer: CVPixelBuffer) -> AmbientFrame? {
    let half = CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_64RGBAHalf
    let source = half ? CIImage(cvPixelBuffer: buffer, options: [.colorSpace: linear])
      : CIImage(cvPixelBuffer: buffer)
    let size = source.extent.size
    guard size.width > 0, size.height > 0 else { return nil }
    let scale = min(1, 32 / max(size.width, size.height))
    let w = max(1, Int((size.width * scale).rounded()))
    let h = max(1, Int((size.height * scale).rounded()))
    let small = source.clampedToExtent().transformed(by: CGAffineTransform(
      scaleX: CGFloat(w) / size.width, y: CGFloat(h) / size.height))
    let rect = CGRect(x: 0, y: 0, width: w, height: h)
    let stride = w * 4 * MemoryLayout<Float>.size
    var rgba = [Float](repeating: 0, count: w * h * 4)
    rgba.withUnsafeMutableBytes { bytes in
      context.render(small, toBitmap: bytes.baseAddress!, rowBytes: stride, bounds: rect,
        format: .RGBAf, colorSpace: linear)
    }
    guard rgba.allSatisfy({ $0.isFinite }) else { return nil }
    let peak = max(1, rgba.max() ?? 1)
    let data = rgba.withUnsafeBytes { Data($0) }
    let flags = CGBitmapInfo.floatComponents.union(.byteOrder32Little)
      .union(CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue))
    guard let provider = CGDataProvider(data: data as CFData),
      let image = CGImage(width: w, height: h, bitsPerComponent: 32, bitsPerPixel: 128,
        bytesPerRow: stride, space: linear, bitmapInfo: flags, provider: provider,
        decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { return nil }
    return AmbientFrame(image: image, extendedRange: peak > 1.001, headroom: peak)
  }
}
