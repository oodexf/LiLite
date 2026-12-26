import CoreVideo
import Foundation

@main struct CheckAmbient {
  static func main() {
    // Exercise the 8-bit drawable fallback as well as linear AVPlayer output.
    var sdr: CVPixelBuffer?
    precondition(CVPixelBufferCreate(nil, 18, 32, kCVPixelFormatType_32BGRA, nil, &sdr) == kCVReturnSuccess)
    let drawable = sdr!
    CVPixelBufferLockBaseAddress(drawable, [])
    memset(CVPixelBufferGetBaseAddress(drawable)!, 255, CVPixelBufferGetDataSize(drawable))
    CVPixelBufferUnlockBaseAddress(drawable, [])
    let white = AmbientPixels.frame(drawable)!
    precondition(!white.extendedRange && white.headroom == 1)
    precondition(white.image.width == 18 && white.image.height == 32)

    for value: Float in [0.5, 1, 3.5] {
      var result: CVPixelBuffer?
      precondition(CVPixelBufferCreate(nil, 64, 36, kCVPixelFormatType_64RGBAHalf,
        nil, &result) == kCVReturnSuccess)
      let buffer = result!
      CVPixelBufferLockBaseAddress(buffer, [])
      for y in 0..<36 {
        let row = CVPixelBufferGetBaseAddress(buffer)!.advanced(by: y * CVPixelBufferGetBytesPerRow(buffer))
          .assumingMemoryBound(to: UInt16.self)
        for x in 0..<256 { row[x] = Float16(x % 4 == 3 ? 1 : value).bitPattern }
      }
      CVPixelBufferUnlockBaseAddress(buffer, [])
      let frame = AmbientPixels.frame(buffer)!
      precondition(frame.image.width == 32 && frame.image.height == 18)
      precondition(frame.extendedRange == (value > 1))
      precondition(abs(frame.headroom - max(1, value)) < 0.01)
      let bytes = frame.image.dataProvider!.data! as Data
      let pixel = bytes.withUnsafeBytes { $0.loadUnaligned(as: Float.self) }
      precondition(abs(pixel - value) < 0.01)
    }
  }
}
