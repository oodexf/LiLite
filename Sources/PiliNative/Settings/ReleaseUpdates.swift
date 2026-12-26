import SwiftUI

@MainActor final class ReleaseUpdates: ObservableObject {
  static let shared = ReleaseUpdates()
  static let enabledKey = "updates.automatic"
  @Published private(set) var latest: UpstreamRelease?
  @Published private(set) var checking = false
  @Published private(set) var issue: String?
  @Published var offer: UpstreamRelease?
  private var attempted = false
  private let cache = "updates.lastRelease.oodexf"
  private init() {
    let key = cache
    Task {
      let saved = await Task.detached(priority: .utility) {
        guard let data = UserDefaults.standard.data(forKey: key), data.count <= 512_000 else { return nil as UpstreamRelease? }
        return try? JSONDecoder().decode(UpstreamRelease.self, from: data)
      }.value
      if latest == nil, saved?.eligible == true { latest = saved }
    }
  }
  func check(automatic: Bool) async {
    guard !checking, !automatic || !attempted else { return }
    attempted = true; checking = true; issue = nil
    defer { checking = false }
    do {
      let found = try await Self.fetchRelease(cache: cache)
      try Task.checkCancellation()
      latest = found
      if automatic, found.newer, (UserDefaults.standard.object(forKey: Self.enabledKey) as? Bool ?? true),
        UserDefaults.standard.string(forKey: "updates.oodexf.notified") != found.tag_name {
        offer = found
        UserDefaults.standard.set(found.tag_name, forKey: "updates.oodexf.notified")
      }
    } catch { if !Task.isCancelled { issue = error.localizedDescription } }
  }
  // AsyncBytes iteration can resume thousands of times; none of it belongs on MainActor.
  nonisolated private static func fetchRelease(cache: String) async throws -> UpstreamRelease {
      let endpoint = URL(string: "https://api.github.com/repos/oodexf/LiLite/releases?per_page=10")!
      var req = URLRequest(url: endpoint, timeoutInterval: 15)
      req.setValue("LiLite", forHTTPHeaderField: "User-Agent")
      req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
      let config = URLSessionConfiguration.ephemeral
      config.httpCookieStorage = nil; config.httpShouldSetCookies = false; config.urlCredentialStorage = nil; config.urlCache = nil
      let session = URLSession(configuration: config, delegate: CertificateSessionDelegate(), delegateQueue: nil)
      defer { session.finishTasksAndInvalidate() }
      let (stream, response) = try await session.bytes(for: req)
      guard let http = response as? HTTPURLResponse, http.statusCode == 200, http.url?.host == "api.github.com",
        http.expectedContentLength <= 512_000 else { throw ServiceError("暂时无法检查更新") }
      var bytes = Data()
      for try await byte in stream {
        guard bytes.count < 512_000 else { throw ServiceError("更新信息过长") }
        bytes.append(byte)
      }
      guard let found = try UpstreamRelease.firstStable(in: bytes) else {
        throw ServiceError("暂时还没有发布版本")
      }
      try Task.checkCancellation()
      UserDefaults.standard.set(try JSONEncoder().encode(found), forKey: cache)
      return found
  }
}
struct VersionPanel: View {
  @ObservedObject private var updates = ReleaseUpdates.shared
  @AppStorage(ReleaseUpdates.enabledKey) private var automatic = true
  @State private var installIssue: String?
  var body: some View {
    Form {
      Section {
        LabeledContent("轻哩 LiLite", value: UpstreamRelease.pinned)
      }
      SigningSection()
      Section {
        Toggle("提醒新版本", isOn: $automatic).settingAnchor("VersionPanel/提醒新版本")
        Button { Task { await updates.check(automatic: false) } } label: {
          HStack {
            Text("检查更新")
            Spacer()
            if updates.checking { ProgressView().transition(.opacity) }
          }
        }.settingAnchor("VersionPanel/检查更新").disabled(updates.checking)
      } footer: {
        if let issue = updates.issue { Text(issue) } else { Text("打开后，轻哩发布新版本时会提醒你。") }
      }
      if let release = updates.latest {
        Section(release.newer ? "有新版本" : "最新发布") {
          HStack {
            Text("轻哩 " + release.tag_name).font(.headline)
            Spacer()
            if release.newer {
              Text("新版本").font(.caption.weight(.semibold)).foregroundStyle(.white)
                .padding(.horizontal, 8).padding(.vertical, 3).background(.red, in: Capsule())
            }
          }
          if let notes = release.body, !notes.isEmpty {
            Text(verbatim: notes).font(.footnote).foregroundStyle(.secondary).textSelection(.enabled)
          }
          Link("在 GitHub 查看版本", destination: release.page)
          if release.newer, TrollStoreLink.available {
            ForEach(release.packages, id: \.self) { name in
              Button("用 TrollStore 安装 " + name) {
                installIssue = nil
                Task {
                  do { try await InstallationLinks.openInstaller(release, package: name) }
                  catch { installIssue = error.localizedDescription }
                }
              }
            }
          }
          if let installIssue { Text(installIssue).font(.footnote).foregroundStyle(.red) }
        }
        .transition(.opacity)
      }
      Section {
        Link("查看全部变更", destination: UpstreamRelease.project.appendingPathComponent("commits/main"))
      }
    }
    .animation(.snappy(duration: 0.25), value: updates.checking)
    .navigationTitle("版本与更新")
  }
}
struct UpdatePrompt: ViewModifier {
  @ObservedObject private var updates = ReleaseUpdates.shared
  @AppStorage(ReleaseUpdates.enabledKey) private var enabled = true
  @Environment(\.openURL) private var openURL
  func body(content: Content) -> some View {
    content.task(id: enabled) { if enabled { await updates.check(automatic: true) } }
      .alert("轻哩有新版本", isPresented: Binding(get: { updates.offer != nil }, set: { if !$0 { updates.offer = nil } }), presenting: updates.offer) { item in
        Button("查看版本") { openURL(item.page) }
        Button("关闭自动提醒") { enabled = false }
        Button("稍后", role: .cancel) {}
      } message: { item in Text(item.tag_name + "\n" + String((item.body ?? "").prefix(400))) }
  }
}

/// TrollStore answers the apple-magnifier scheme; only then offer one-tap install.
@MainActor enum TrollStoreLink {
  static var available: Bool { URL(string: "apple-magnifier://").map(UIApplication.shared.canOpenURL) ?? false }
}

/// 签名到期提醒 (1.0.71): only for packages that carry a provisioning profile (AltStore, SideStore,
/// developer builds). TrollStore installs have none and never expire, so the section stays hidden.
private struct SigningSection: View {
  @State private var profile = InstallationProfile.current()
  @State private var frequency = SigningReminder.frequency
  @State private var busy = false
  @State private var issue: String?
  var body: some View {
    if let profile {
      Section {
        LabeledContent("签名类型", value: kind(profile.kind))
        LabeledContent("到期时间") {
          Text(profile.expires.formatted(date: .abbreviated, time: .shortened)).monospacedDigit()
            .foregroundStyle(profile.expires.timeIntervalSinceNow < 3 * 86400 ? .orange : .secondary)
        }
        Picker("到期提醒", selection: Binding(get: { frequency }, set: { change($0) })) {
          Text("关闭").tag(SigningReminder.Frequency.off)
          Text("提前一天提醒一次").tag(SigningReminder.Frequency.once)
          Text("最后三天每天一次").tag(SigningReminder.Frequency.daily)
          Text("最后三天每天两次").tag(SigningReminder.Frequency.twiceDaily)
        }.disabled(busy).settingAnchor("VersionPanel/签名到期提醒")
        ForEach(InstallationLinks.refreshApps, id: \.self) { app in
          Button(app == .altstore ? "打开 AltStore 续签" : "打开 SideStore 续签") {
            Task { do { try await InstallationLinks.open(app) } catch { issue = error.localizedDescription } }
          }
        }
        if let issue { Text(issue).font(.footnote).foregroundStyle(.red) }
      } header: {
        Text("签名")
      } footer: {
        Text("到期时间读自安装包里的描述文件，仅供参考。到期后轻哩会无法打开，请在 AltStore、SideStore 等工具里提前刷新。")
      }
    }
  }
  private func change(_ value: SigningReminder.Frequency) {
    busy = true
    issue = nil
    Task {
      do { try await SigningReminder.set(value) } catch { issue = error.localizedDescription }
      frequency = SigningReminder.frequency
      busy = false
    }
  }
  private func kind(_ k: InstallationProfile.Kind) -> String {
    switch k {
    case .personal: "免费开发者账号（7 天）"
    case .development: "开发者签名"
    case .adHoc: "Ad Hoc"
    case .enterprise: "企业签名"
    case .distribution: "分发签名"
    }
  }
}
