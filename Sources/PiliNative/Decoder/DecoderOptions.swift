import AVFoundation
import SwiftUI
import VideoToolbox

enum DecoderOptions {
  static func systemPlays(_ s: DashStream) -> Bool {
    let c = s.codecs
    guard !c.isEmpty,
      c.utf8.allSatisfy({
        (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45
          || $0 == 46
      })
    else { return false }
    return c.lowercased().hasPrefix("avc1")
      || AVURLAsset.isPlayableExtendedMIMEType("video/mp4; codecs=\"" + playlistQuery(c) + "\"")
  }
  /// The MIME query describes standalone movie files, which refuse every `hev1`/`dvhe` string.
  /// These tracks only reach AVPlayer through the local HLS bridge, and HLS accepts parameter
  /// sets carried in the samples (Apple HLS authoring spec, CODECS values). Ask about the
  /// out-of-band entry of the same profile instead, or HEVC never gets the system route.
  static func playlistQuery(_ codecs: String) -> String {
    let lower = codecs.lowercased()
    for (inBand, outOfBand) in [("hev1", "hvc1"), ("dvhe", "dvh1")] where lower.hasPrefix(inBand) {
      return outOfBand + codecs.dropFirst(inBand.count)
    }
    return codecs
  }
  static func routes(_ s: DashStream) -> [NativeVideoRoute] {
    let family = s.codecs.lowercased()
    let codec: CMVideoCodecType?
    if family.hasPrefix("avc1") || family.hasPrefix("avc3") {
      codec = kCMVideoCodecType_H264
    } else if family.hasPrefix("hvc1") || family.hasPrefix("hev1") || family.hasPrefix("dvh1")
      || family.hasPrefix("dvhe")
    {
      codec = kCMVideoCodecType_HEVC
    } else if family.hasPrefix("av01") {
      codec = kCMVideoCodecType_AV1
    } else if family.hasPrefix("vp09") || family.hasPrefix("vp9") {
      codec = kCMVideoCodecType_VP9
    } else {
      codec = nil
    }
    let convertible = codec != nil && !family.hasPrefix("dv") && ![126, 129].contains(s.id)
    return DecoderPreference.routes(
      native: systemPlays(s), hardware: codec.map(VTIsHardwareDecodeSupported) ?? false,
      converts: convertible,
      enabled: UserDefaults.standard.object(forKey: DecoderPreference.enabledKey) as? Bool ?? true,
      settings: UserDefaults.standard.string(forKey: DecoderPreference.listKey) ?? "auto")
  }
}

struct DecoderSettings: View {
  @AppStorage(DecoderPreference.enabledKey) private var hardware = true
  @AppStorage(MPVOutputPolicy.interpolationKey) private var interpolation = false
  @AppStorage(DecoderPreference.listKey) private var raw = "auto"
  private var ordered: [String] {
    (DecoderPreference.choices(raw) ?? ["auto"]).filter(DecoderPreference.local.contains)
  }
  private func write(_ value: [String]) {
    raw = value.isEmpty ? "auto" : value.joined(separator: ",")
  }
  private func label(_ s: String) -> String {
    [
      "auto": "自动", "auto-safe": "优先兼容", "auto-copy": "自动（拷贝）", "videotoolbox": "VideoToolbox 直通",
      "videotoolbox-copy": "VideoToolbox 拷贝", "no": "软件解码",
    ][s] ?? s
  }
  var body: some View {
    List {
      Section {
        SettingToggle(title: "使用硬件解码", symbol: "cpu", color: .blue, isOn: $hardware)
          .settingAnchor("DecoderSettings/使用硬件解码")
      } footer: {
        Text("关闭后全部使用软件解码，耗电更多")
      }
      if hardware {
        Section {
          ForEach(Array(ordered.enumerated()), id: \.element) { index, id in
            HStack(spacing: 12) {
              Text("\(index + 1)").font(.footnote.weight(.bold).monospacedDigit()).foregroundStyle(.white)
                .frame(width: 22, height: 22).iconGradient(.accentColor)
              Text(label(id))
              Spacer()
              Text(id).font(.caption.monospaced()).foregroundStyle(.tertiary)
            }
          }
          .onDelete {
            var v = ordered
            v.remove(atOffsets: $0)
            write(v)
          }
          .onMove {
            var v = ordered
            v.move(fromOffsets: $0, toOffset: $1)
            write(v)
          }
          ForEach(DecoderPreference.local.filter { !ordered.contains($0) }, id: \.self) { id in
            Button {
              write(ordered + [id])
            } label: {
              Label(label(id), systemImage: "plus.circle.fill")
            }
          }
        } header: {
          Text("优先顺序")
        } footer: {
          Text("拖动排序，依次尝试直到成功解码")
        }
        .settingAnchor("DecoderSettings/优先顺序")
      }
      Section {
        SettingToggle(title: "插帧（mpv）", symbol: "film.stack", color: .purple, isOn: $interpolation)
          .settingAnchor("DecoderSettings/插帧")
      } footer: {
        Text("让 24 / 25 / 30 帧的视频在高刷新率屏幕上更顺滑（时间插值，不做运动补偿）。需要 iOS 26 和「显示同步」重采样；HDR、超过 1080P、倍速、画中画、低电量和设备过热时自动停用。")
      }
      Section {
        Button("恢复默认") {
          hardware = true
          raw = "auto"
        }
      }
    }
    .environment(\.editMode, .constant(hardware ? .active : .inactive))
    .navigationTitle("视频解码").navigationBarTitleDisplayMode(.inline)
  }
}
