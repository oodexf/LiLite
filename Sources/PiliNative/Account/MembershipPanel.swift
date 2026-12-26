import SwiftUI

/// 大会员与钱包 (1.0.66): membership status and B coins for the active account.
/// Buying, renewing, cancelling and topping up all happen on bilibili's own pages.
struct MembershipPanel: View {
  let uid: String
  @AppStorage(VipExperience.autoKey) private var autoExperience = true
  @State private var info: Membership?
  @State private var issue: String?
  @State private var page: URL?
  var body: some View {
    Form {
      Section {
        HStack(spacing: 14) {
          Image(systemName: "crown.fill").font(.title).foregroundStyle(info?.active == true ? .pink : .secondary)
            .frame(width: 52, height: 52)
            .background((info?.active == true ? Color.pink : Color.gray).opacity(0.14), in: Circle())
          VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.headline)
            if let detail { Text(detail).font(.subheadline).foregroundStyle(.secondary).monospacedDigit() }
          }
          Spacer(minLength: 0)
          if info == nil && issue == nil { ProgressView() }
        }.padding(.vertical, 4)
        if let info, info.active, let renew = info.autoRenew {
          LabeledContent("连续包月", value: renew ? "已开启" : "未开启")
        }
        LabeledContent("B 币余额") {
          Text(info?.bCoins.map { $0.formatted(.number.precision(.fractionLength(0...2))) } ?? "—").monospacedDigit()
        }
      } footer: {
        if let issue { Text(issue).foregroundStyle(.red) }
      }
      Section {
        row(info?.active == true ? "续费大会员" : "开通大会员", "crown", .pink, .subscribe)
        if info?.autoRenew == true { row("管理连续包月", "arrow.triangle.2.circlepath", .orange, .manageRenewal) }
        row("B 币钱包", "creditcard", .blue, .wallet)
      } footer: {
        Text("开通、续费、取消连续包月和充值都在哔哩哔哩官方页面完成，轻哩不经手付款。")
      }
      Section {
        SettingToggle(title: "自动领取大会员每日经验", symbol: "sparkles", color: .yellow, isOn: $autoExperience)
      } footer: {
        Text("大会员每天打开轻哩时自动领取一次 10 点经验。")
      }
    }
    .navigationTitle("大会员与钱包").navigationBarTitleDisplayMode(.inline)
    .navigationDestination(item: $page) { SitePage(url: $0) }
    .task(id: uid) { await load() }
    .piliRefreshable { await load() }
  }
  private var title: String {
    guard let info else { return issue == nil ? "正在读取" : "大会员" }
    guard info.active else { return "未开通大会员" }
    return info.card?.isEmpty == false ? info.card! : (info.annual ? "年度大会员" : "大会员")
  }
  private var detail: String? {
    guard let info, info.active, let expires = info.expires else { return nil }
    let days = Calendar.current.dateComponents([.day], from: Calendar.current.startOfDay(for: .now),
      to: Calendar.current.startOfDay(for: expires)).day ?? 0
    return expires.formatted(date: .long, time: .omitted) + " 到期" + (days >= 0 && days <= 30 ? "（还剩 \(days) 天）" : "")
  }
  private func row(_ title: String, _ symbol: String, _ color: Color, _ target: Membership.Page) -> some View {
    Button { page = target.url } label: {
      HStack {
        SettingsRowLabel(title: title, symbol: symbol, color: color)
        Spacer()
        Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
      }.contentShape(Rectangle())
    }.buttonStyle(.plain)
  }
  private func load() async {
    issue = nil
    do { info = try await BiliAPI.shared.membership(expectedAccount: uid) }
    catch is CancellationError {}
    catch { issue = error.localizedDescription }
  }
}
