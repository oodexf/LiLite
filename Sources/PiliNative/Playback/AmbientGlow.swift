import Combine
import CoreImage
import SwiftUI

/// 环境光 (#9): a soft light taken from the picture, shown around the inline player. Frames come
/// from `PlayerModel.frames()` (about 4 a second, at most 32 px on the long side), are blurred at
/// that size and only then scaled up, so each frame costs next to nothing to draw. HDR frames
/// keep their extended range and are drawn with `allowedDynamicRange(.high)`, so the highlights
/// stay brighter than SDR white beside an HDR picture (2.0.1: 保留高光).
@MainActor final class AmbientGlow: ObservableObject {
  static let key = "player.ambient"
  struct Light: Equatable {
    let image: CGImage
    let extendedRange: Bool
    let serial: Int
    static func == (a: Light, b: Light) -> Bool { a.serial == b.serial }
  }
  @Published private(set) var light: Light?
  private var serial = 0
  private var feed: Task<Void, Never>?

  /// Follow `source` while `wanted`; otherwise stop taking frames and let the light fade out.
  func follow(_ source: some AmbientFrameSource, wanted: Bool) {
    feed?.cancel()
    feed = nil
    guard wanted else {
      withAnimation(.easeOut(duration: 0.5)) { light = nil }
      return
    }
    let stream = source.frames()
    feed = Task { [weak self] in
      for await frame in stream {
        guard !Task.isCancelled else { break }
        let blurred = await Task.detached(priority: .utility) { AmbientGlow.soften(frame) }.value
        guard let self, !Task.isCancelled, let blurred else { continue }
        self.serial += 1
        let next = Light(image: blurred, extendedRange: frame.extendedRange, serial: self.serial)
        withAnimation(.easeInOut(duration: 0.5)) { self.light = next }
      }
    }
  }
  func stop() {
    feed?.cancel()
    feed = nil
    light = nil
  }

  nonisolated private static let context = CIContext(options: [
    .workingColorSpace: AmbientPixels.linear, .workingFormat: CIFormat.RGBAh, .cacheIntermediates: false,
  ])
  /// Blur at the frame's own size (a few pixels there is a wide glow on screen), in extended
  /// linear light so HDR highlights survive.
  nonisolated static func soften(_ frame: AmbientFrame) -> CGImage? {
    let source = CIImage(cgImage: frame.image)
    let extent = source.extent
    guard extent.width > 0, extent.height > 0 else { return nil }
    let radius = max(extent.width, extent.height) / 10
    let blurred = source.clampedToExtent().applyingGaussianBlur(sigma: radius).cropped(to: extent)
    return context.createCGImage(blurred, from: extent, format: .RGBAh, colorSpace: AmbientPixels.linear)
  }
}

/// Whether the page should show 环境光 now: the setting is on and Low Power Mode is off.
@MainActor final class AmbientAllowance: ObservableObject {
  @Published private(set) var lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
  private var observer: AnyCancellable?
  init() {
    observer = NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)
      .receive(on: DispatchQueue.main)
      .sink { [weak self] _ in self?.lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled }
  }
}

/// The light itself: the blurred picture stretched over the area it is given.
struct AmbientLightLayer: View {
  let light: AmbientGlow.Light?
  @Environment(\.colorScheme) private var scheme
  var body: some View {
    ZStack {
      if let light {
        Image(decorative: light.image, scale: 1)
          .resizable()
          .interpolation(.high)
          .allowedDynamicRange(light.extendedRange ? .high : .standard)
          .id(light.serial)
          .transition(.opacity)
      }
    }
    .opacity(0.6)
    .allowsHitTesting(false)
    .accessibilityHidden(true)
  }
}

struct AmbientSettingsRow: View {
  @AppStorage(AmbientGlow.key) private var enabled = true
  var body: some View {
    SettingToggle(title: "环境光", symbol: "sun.haze.fill", color: .yellow, isOn: $enabled)
      .settingAnchor("ViewportSettings/环境光")
  }
}

/// The inline player's size, and whether it sits beside the panels (iPad, landscape).
struct AmbientBox: Equatable {
  var width: CGFloat = 1, height: CGFloat = 1, side = false
}

/// The light under the player: the picture's bottom edge mirrored downwards, fading out over
/// `reach` points into the page background. Dark mode only: over a white page a dark picture
/// only greys the comments (as YouTube keeps its ambient mode to the dark theme).
struct AmbientReflection: View {
  let light: AmbientGlow.Light?
  let pictureHeight: CGFloat
  var reach: CGFloat = 200
  @Environment(\.colorScheme) private var scheme
  var body: some View {
    if light != nil, scheme == .dark {
      AmbientLightLayer(light: light)
        .frame(height: max(1, pictureHeight))
        .scaleEffect(x: 1, y: -1)
        .frame(height: reach, alignment: .top)
        .clipped()
        .mask(LinearGradient(stops: [
          .init(color: .black, location: 0), .init(color: .black.opacity(0.5), location: 0.35),
          .init(color: .clear, location: 1),
        ], startPoint: .top, endPoint: .bottom))
    }
  }
}
