import SwiftUI

struct VODLineSettings: View {
  var sample: [URL] = []
  var reference: URL? = nil
  var sampleOwner: String? = nil
  @EnvironmentObject private var accounts: AccountContext
  @AppStorage(VODLine.key) private var selected = VODLine.backupUrl.rawValue
  @AppStorage(VODLine.audioKey) private var independent = false
  @AppStorage(VODLine.testKey) private var testing = true
  @AppStorage(VODAcceleration.key) private var acceleration = 0
  @AppStorage(VODLine.customKey) private var customHost = ""
  @AppStorage(VODLine.customAudioKey) private var customAudioHost = ""
  @State private var run = 0
  @State private var states: [VODLine: Result] = [:]
  /// Custom hosts are keyed by their normalized name, so a field edit that keeps the host keeps its result.
  @State private var custom: [String: Result] = [:]
  @State private var measured: [URL: Result] = [:]
  @State private var probe: Probe?
  @State private var issue: String?
  @State private var busy = false
  private struct Probe {
    let urls: [URL], reference: URL, viewer: String
  }
  private enum Result {
    case checking, unavailable, failed
    case measured(Double)
    var settled: Bool {
      if case .checking = self { return false }
      return true
    }
    var text: String {
      switch self {
      case .checking: return "测速中"
      case .unavailable: return "样片不提供"
      case .failed: return "未连通"
      case .measured(let bps):
        return ByteCountFormatter.string(fromByteCount: Int64(bps), countStyle: .decimal) + "/秒"
      }
    }
  }
  private var fastest: VODLine? {
    VODLine.allCases.compactMap { line -> (VODLine, Double)? in
      guard case .measured(let n) = states[line] else { return nil }
      return (line, n)
    }.max { $0.1 < $1.1 }?.0
  }
  private var peak: Double {
    (Array(states.values) + Array(custom.values)).compactMap {
      if case .measured(let n) = $0 { n } else { nil }
    }.max() ?? 0
  }
  /// Hosts the player would actually use: the audio field only counts with independent audio lines.
  private var customTargets: [String] {
    var seen = Set<String>()
    return ([customHost] + (independent ? [customAudioHost] : []))
      .compactMap(VODLine.customHost).filter { seen.insert($0).inserted }
  }
  var body: some View {
    Form {
      Section {
        SettingToggle(title: "音频单独选线", symbol: "waveform", color: .orange, isOn: $independent)
          .settingAnchor("VODLineSettings/音频单独选线")
        SettingToggle(title: "进入时测速", symbol: "speedometer", color: .green, isOn: $testing)
          .settingAnchor("VODLineSettings/进入时测速")
        if testing {
          Button {
            run = busy ? -1 : max(1, run + 1)
          } label: {
            HStack {
              Text(busy ? "停止测速" : "重新测速")
              if busy { Spacer(); ProgressView() }
            }
          }
          if !busy, let fastest {
            Button("选择最快：\(fastest.label)") { selected = fastest.rawValue }
              .settingAnchor("VODLineSettings/选择最快")
          }
        }
      } footer: {
        if testing, let issue { Text(issue).foregroundStyle(.red) }
        else { Text("音频单独选线时优先使用服务提供的地址。测速每条线路最多读取 256 KB") }
      }
      Section {
        Picker(selection: $acceleration) {
          Text("关闭").tag(0)
          Text("自动").tag(-1)
          Text("4 线程").tag(4)
          Text("8 线程").tag(8)
          Text("16 线程").tag(16)
        } label: {
          Label("多线程加速", systemImage: "bolt.horizontal")
        }.settingAnchor("VODLineSettings/多线程加速")
      } footer: {
        Text("在线点播时把每段视频分块，从多个节点同时下载再拼起来，适合单个节点慢的网络。「自动」按处理器核心数用 4–16 个线程。直播、投屏、离线缓存、仅音频和 AirPlay 时不启用；出错会自动回到普通下载。")
      }
      Section {
        hostField("视频", text: $customHost)
          .settingAnchor("VODLineSettings/自定义线路")
        if independent { hostField("音频", text: $customAudioHost) }
      } header: {
        Text("自定义线路")
      } footer: {
        Text("填一个 HTTPS 域名（例如 upos-sz-mirrorali.bilivideo.com），会排在优先线路前面，连不上时回到原来的线路。注意：带签名的媒体地址会发给这个域名，只填你信任的 CDN。")
      }
      Section("优先线路") {
        ForEach(VODLine.allCases) { line in
          Button {
            selected = line.rawValue
          } label: {
            HStack(spacing: 12) {
              VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                  Text(line.label).foregroundStyle(.primary)
                  if line == fastest {
                    Text("最快").font(.caption2.weight(.semibold)).foregroundStyle(.green)
                      .padding(.horizontal, 6).padding(.vertical, 1.5)
                      .background(.green.opacity(0.14), in: Capsule())
                  }
                }
                if testing, let result = states[line] { speed(result) }
              }
              Spacer()
              if selected == line.rawValue {
                Image(systemName: "checkmark").font(.body.weight(.semibold)).foregroundStyle(.tint)
                  .accessibilityLabel("已选")
              }
            }
          }
        }
      }.settingAnchor("VODLineSettings/优先线路")
    }.navigationTitle("视频线路").navigationBarTitleDisplayMode(.inline)
      .onChange(of: testing) { _, enabled in if enabled { run = 0 } }
      .task(id: "\(testing):\(run):\(accounts.state.owner(.role(.video)) ?? "")") {
        busy = false
        guard testing, run >= 0 else { return }
        await measure()
      }
      // A host typed after the full run is measured on its own once typing pauses.
      .task(id: "\(testing):\(customTargets.joined(separator: ","))") {
        guard testing else { return }
        try? await Task.sleep(for: .milliseconds(800))
        while busy, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(200)) }
        guard !Task.isCancelled, let probe else { return }
        let transport = RangeTransport()
        defer { transport.close() }
        do { try await measureCustom(probe, via: transport) } catch {}
      }
  }
  private func speed(_ result: Result) -> some View {
    HStack(spacing: 8) {
      if case .measured(let n) = result, peak > 0 {
        Capsule().fill(Color.accentColor.gradient)
          .frame(width: max(6, 90 * n / peak), height: 4)
      }
      Text(result.text).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
    }
  }
  /// A host field that says at once whether the value can be used.
  private func hostField(_ title: String, text: Binding<String>) -> some View {
    let value = text.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines)
    let valid = value.isEmpty || VODLine.customHost(value) != nil
    return VStack(alignment: .leading, spacing: 4) {
      LabeledContent(title) {
        TextField("不使用", text: text)
          .multilineTextAlignment(.trailing).keyboardType(.URL)
          .textInputAutocapitalization(.never).autocorrectionDisabled()
      }
      if !valid { Text("不是有效的 HTTPS 域名，不会使用").font(.caption).foregroundStyle(.red) }
      if testing, let host = VODLine.customHost(value), let result = custom[host] { speed(result) }
    }
  }
  private func authorize(_ viewer: String) async throws {
    try Task.checkCancellation()
    guard try await AccountJar.shared.current(.role(.video))?.id ?? "" == viewer else {
      throw ServiceError("取流账号已切换")
    }
  }
  /// Speed of one sample URL, shared by every row that resolves to it.
  @MainActor private func sample(_ url: URL, _ probe: Probe, via transport: RangeTransport) async throws -> Result {
    if let previous = measured[url], previous.settled { return previous }
    let result: Result
    do {
      let measurement = try await VODSpeedProbe.sample(url, reference: probe.reference, via: transport)
      result = .measured(measurement.bytesPerSecond)
    } catch {
      try Task.checkCancellation()
      result = .failed
    }
    try await authorize(probe.viewer)
    measured[url] = result
    return result
  }
  /// Custom hosts reuse the sample's signed path, exactly as playback would send it.
  @MainActor private func measureCustom(_ probe: Probe, via transport: RangeTransport) async throws {
    for host in customTargets where custom[host]?.settled != true {
      try await authorize(probe.viewer)
      guard let url = VODLine.customCandidate(host, input: probe.urls) else {
        custom[host] = .unavailable
        continue
      }
      custom[host] = .checking
      do { custom[host] = try await sample(url, probe, via: transport) } catch {
        if custom[host]?.settled == false { custom[host] = nil }
        throw error
      }
    }
  }
  @MainActor private func measure() async {
    busy = true
    issue = nil
    states = [:]
    custom = [:]
    measured = [:]
    probe = nil
    defer { if !Task.isCancelled { busy = false } }
    let transport = RangeTransport()
    defer { transport.close() }
    do {
      let viewer = try await AccountJar.shared.current(.role(.video))?.id ?? ""
      let urls: [URL]
      let ref: URL
      if !sample.isEmpty, let reference {
        guard sampleOwner == viewer else { throw ServiceError("取流账号已切换，请重新选择视频") }
        urls = sample
        ref = reference
      } else {
        let dash = try await BiliAPI.shared.formats("BV1fK4y1t7hj", cid: 196_018_899, expectedAccount: viewer)
        guard let stream = dash.video.first else { throw ServiceError("没有可用的测速样片") }
        urls = stream.originals
        ref = URL(string: "https://www.bilibili.com/video/BV1fK4y1t7hj/")!
      }
      let current = Probe(urls: urls, reference: ref, viewer: viewer)
      probe = current
      for line in VODLine.allCases {
        try await authorize(viewer)
        guard let url = line.candidate(urls) else {
          states[line] = .unavailable
          continue
        }
        states[line] = .checking
        states[line] = try await sample(url, current, via: transport)
      }
      try await measureCustom(current, via: transport)
    } catch {
      if !Task.isCancelled { issue = error.localizedDescription }
    }
  }
}

struct PlayerLineButton: View {
  @ObservedObject var model: PlayerModel
  @State private var show = false
  @State private var initial: Preferences?
  /// What a playing bridge fixed when it opened. Turning acceleration off already applies on the
  /// next read; turning it on or changing the thread count needs a new bridge.
  private struct Preferences: Equatable {
    var line: String, independent: Bool, video: String?, audio: String?, workers: Int
    static var current: Self {
      let d = UserDefaults.standard
      let independent = d.bool(forKey: VODLine.audioKey)
      return Self(
        line: d.string(forKey: VODLine.key) ?? VODLine.backupUrl.rawValue, independent: independent,
        video: d.string(forKey: VODLine.customKey).flatMap(VODLine.customHost),
        audio: independent ? d.string(forKey: VODLine.customAudioKey).flatMap(VODLine.customHost) : nil,
        workers: VODAcceleration.workers(d.integer(forKey: VODAcceleration.key)))
    }
    func needsReload(from old: Self) -> Bool {
      var routes = self, before = old
      routes.workers = 0
      before.workers = 0
      return routes != before || (workers != old.workers && workers > 0)
    }
  }
  var body: some View {
    Button {
      initial = .current
      show = true
    } label: {
      Label("视频线路", systemImage: "point.3.connected.trianglepath.dotted")
    }.labelStyle(.iconOnly)
      .piliSheet(
        isPresented: $show,
        onDismiss: {
          if let initial, Preferences.current.needsReload(from: initial) { Task { await model.reloadLine() } }
        }
      ) {
        PiliNavigationStack {
          VODLineSettings(sample: model.lineSample, reference: model.lineReference, sampleOwner: model.lineSampleOwner)
            .toolbar { Button("完成") { show = false } }
        }
      }
  }
}
