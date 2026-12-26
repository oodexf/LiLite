import SwiftUI

/// 番剧港澳台解锁 (#36). Off by default, no built-in servers, and the login credential only goes to
/// the chosen server after its own confirmation that names the server and the account.
struct RegionUnlockSettings: View {
  @EnvironmentObject private var accounts: AccountContext
  @State private var draft = RegionResolverSettings.current()
  @State private var saved = RegionResolverSettings.current()
  @State private var issue: String?
  @State private var confirming = false
  private var owner: String { accounts.state.owner(.role(.video)) ?? "" }
  private var ownerLabel: String {
    accounts.state.accounts.first { $0.id == owner }?.label ?? (owner.isEmpty ? "未登录" : "UID " + owner)
  }
  private var incognito: Bool { !owner.isEmpty && accounts.state.owner(.role(.heartbeat)) == nil }
  private var dirty: Bool { draft.enabled != saved.enabled || draft.selected != saved.selected
    || draft.hk != saved.hk || draft.tw != saved.tw }
  var body: some View {
    Form {
      Section {
        Toggle("番剧地区解锁", isOn: $draft.enabled).settingAnchor("RegionUnlockSettings/番剧地区解锁")
        if draft.enabled {
          Picker("使用的地区", selection: $draft.selected) {
            ForEach(RegionResolverSettings.Region.allCases, id: \.self) { Text($0.label).tag($0) }
          }
        }
      } footer: {
        Text("只有官方提示「所在地区暂不支持播放」的番剧才会改由你填写的解析服务器获取播放地址，其他番剧和视频照常走官方。轻哩不提供也不内置任何解析服务器。")
      }
      Section {
        field("港澳", text: $draft.hk)
        field("台湾", text: $draft.tw)
      } header: {
        Text("解析服务器")
      } footer: {
        Text(verbatim: "填写 HTTPS 地址，例如 https://example.com 或带路径前缀的地址，不含账号、查询参数。修改并保存后，之前的凭据授权会被撤销。")
      }
      Section {
        Button("保存") { save() }.disabled(!dirty)
        if let issue { Text(issue).font(.footnote).foregroundStyle(.red) }
      }
      if saved.enabled, let endpoint = saved.endpoint {
        Section {
          LabeledContent("服务器", value: endpoint.host() ?? endpoint.absoluteString)
          LabeledContent("视频账号", value: ownerLabel)
          if saved.consentOwner != nil && saved.consentOwner == owner {
            Label("已授权向这台服务器发送当前账号的 access_key", systemImage: "key.fill").foregroundStyle(.orange)
            Button("撤销授权", role: .destructive) { consent(false) }
          } else {
            Button("授权发送登录凭据…") { confirming = true }
              .disabled(owner.isEmpty || dirty)
          }
        } header: {
          Text("登录凭据")
        } footer: {
          Text("默认不发送任何登录信息，只能获取对方允许访客播放的内容；大会员番剧通常需要授权。"
            + (incognito ? "现在处于无痕模式，即使授权也不会发送。" : "")
            + "只发送 access_key，不发送 Cookie。")
        }
      }
    }
    .navigationTitle("番剧地区解锁").navigationBarTitleDisplayMode(.inline)
    .alert("向解析服务器发送登录凭据？", isPresented: $confirming) {
      Button("授权", role: .destructive) { consent(true) }
      Button("取消", role: .cancel) {}
    } message: {
      Text(RegionResolverSettings.warning + "\n\n服务器：" + (saved.endpoint?.host() ?? "") + "\n账号：" + ownerLabel)
    }
    .onChange(of: owner) { _, _ in saved = .current(); draft = saved }
  }
  private func field(_ label: String, text: Binding<String>) -> some View {
    LabeledContent(label) {
      TextField("https://", text: text).multilineTextAlignment(.trailing)
        .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
    }
  }
  private func save() {
    issue = nil
    do {
      try draft.save()
      saved = .current()
      draft = saved
    } catch { issue = error.localizedDescription }
  }
  private func consent(_ allow: Bool) {
    issue = nil
    do {
      try saved.setCredentialConsent(allow, owner: owner)
      saved = .current()
      draft = saved
    } catch { issue = error.localizedDescription }
  }
}
