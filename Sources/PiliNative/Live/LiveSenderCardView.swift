import SwiftUI
import UniformTypeIdentifiers

/// 1.0.79: tapping a sender's name, fan medal or 主播 tag opens this card instead of the message's
/// actions: avatar, level, medal, follower counts, then 主页, 私信, @ and 关注.
struct LiveSenderCardView: View {
  let sender: LiveSender
  /// The room on screen, for 屏蔽 (the sender must have been tapped in it).
  var room: Int64? = nil
  /// The room's shield rules, updated when the sender is shielded.
  var shield: Binding<LiveShield?>? = nil
  /// Puts "@名字 " in the room's composer.
  var mention: ((String) -> Void)? = nil
  @EnvironmentObject private var accounts: AccountContext
  @Environment(\.dismiss) private var systemDismiss
  @Environment(\.roomPanelClose) private var panelClose
  @State private var card: LiveSenderCard?
  @State private var issue: String?
  @State private var confirmShield = false
  @State private var more = false
  @State private var busy = false
  /// 屏蔽 through #89's call: signed in with the account the sender was tapped with, in the same
  /// room, and never oneself.
  private var shieldTarget: (uid: Int64, owner: String)? {
    guard signedIn, shield != nil, let room else { return nil }
    return sender.shieldTarget(in: room)
  }
  private func dismiss() { if let panelClose { panelClose(()) } else { systemDismiss() } }
  private var signedIn: Bool { sender.owner != nil && sender.owner == accounts.state.active }
  var body: some View {
    if panelClose != nil { content } else { PiliNavigationStack { content } }
  }
  private var content: some View {
    ScrollView {
      VStack(spacing: 16) {
        HStack(spacing: 14) {
          ProfileAvatar(url: card?.face.flatMap(httpsURL), size: 64)
          VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
              Text(card?.name ?? sender.name).font(.title3.weight(.semibold)).lineLimit(1)
              if let level = card?.level { UserLevelBadge(level: level, height: 13) }
            }
            HStack(spacing: 6) {
              if sender.isAnchor { LiveTag(text: "主播", color: Color(red: 1, green: 0.42, blue: 0.6)) }
              if let medal = sender.medal { LiveMedal(text: medal) }
            }
          }
          Spacer(minLength: 0)
          if card == nil && issue == nil { ProgressView() }
        }
        HStack(spacing: 0) {
          count("粉丝", card?.followers)
          Divider().frame(height: 28)
          count("关注", card?.following)
        }
        .padding(.vertical, 10)
        .background(Color(uiColor: .secondarySystemGroupedBackground),
          in: RoundedRectangle(cornerRadius: NativeGlass.panelRadius, style: .continuous))
        if let issue { Text(issue).font(.footnote).foregroundStyle(.secondary) }
        HStack(spacing: 10) {
          NavigationLink { DeferredPage { CreatorSpace(mid: sender.uid, name: card?.name ?? sender.name) } } label: {
            action("主页", "person.crop.circle")
          }
          if signedIn, let uid = sender.privateMessageUID {
            NavigationLink {
              DeferredPage {
                ChatHistory(conversation: .init(talker_id: uid, session_type: 1, unread_count: nil, last_msg: nil),
                  name: card?.name ?? sender.name)
              }
            } label: { action("私信", "envelope") }
          }
          if signedIn, let mention, sender.owner != String(sender.uid) {
            Button {
              mention(sender.mention)
              dismiss()
            } label: { action("@TA", "at") }
          }
          // An action sheet rather than a Menu: opening a Menu here brought the software keyboard
          // up and left it there (iPhone 17 simulator, iOS 27.2; the room's own Menu does not).
          Button { more = true } label: { action("更多", "ellipsis") }
            .accessibilityLabel("更多")
            .confirmationDialog(card?.name ?? sender.name, isPresented: $more, titleVisibility: .visible) {
              Button("复制昵称") { copy(card?.name ?? sender.name) }
              Button("复制 UID") { copy(String(sender.uid)) }
              if shieldTarget != nil { Button("屏蔽这位用户", role: .destructive) { confirmShield = true } }
              Button("取消", role: .cancel) {}
            }
        }.buttonStyle(.plain).disabled(busy)
        if signedIn, sender.owner != String(sender.uid) {
          CreatorQuickRelation(mid: sender.uid, knownFollowing: card?.followed == true)
            .frame(maxWidth: .infinity)
        } else if accounts.state.active == nil {
          NavigationLink("登录后可以私信、@ 和关注") { DeferredPage { QRLoginView() } }.font(.footnote)
        }
      }.padding(20)
    }
    .navigationTitle("用户信息").navigationBarTitleDisplayMode(.inline)
    .toolbar { Button("关闭") { dismiss() } }
    .confirmationDialog("屏蔽后将不再显示这位用户的直播弹幕", isPresented: $confirmShield, titleVisibility: .visible) {
      Button("屏蔽这位用户", role: .destructive) { shieldSender() }
      Button("取消", role: .cancel) {}
    }
    .task(id: sender.uid) {
      do { card = try await BiliAPI.shared.liveSenderCard(sender) }
      catch is CancellationError {}
      catch { issue = error.localizedDescription }
    }
  }
  private func copy(_ text: String) {
    UIPasteboard.general.setItems([[UTType.utf8PlainText.identifier: text]], options: [.localOnly: true])
  }
  private func shieldSender() {
    guard !busy, let room, let target = shieldTarget else { return }
    busy = true
    Task {
      defer { busy = false }
      do {
        try await BiliAPI.shared.shieldLiveSender(sender, in: room)
        guard target.owner == accounts.state.active, let shield else { return }
        shield.wrappedValue = (shield.wrappedValue ?? LiveShield(keyword_list: nil, shield_user_list: nil))
          .adding(target.uid, name: card?.name ?? sender.name)
        dismiss()
      } catch { issue = error.localizedDescription }
    }
  }
  private func count(_ title: String, _ n: Int64?) -> some View {
    VStack(spacing: 4) {
      Text(n.map { Int($0).formatted(.number.notation(.compactName)) } ?? "—")
        .font(.headline).monospacedDigit()
      Text(title).font(.caption).foregroundStyle(.secondary)
    }.frame(maxWidth: .infinity)
  }
  private func action(_ title: String, _ symbol: String) -> some View {
    VStack(spacing: 6) {
      Image(systemName: symbol).font(.title3)
      Text(title).font(.caption)
    }
    .frame(maxWidth: .infinity).padding(.vertical, 12)
    .background(Color(uiColor: .secondarySystemGroupedBackground),
      in: RoundedRectangle(cornerRadius: NativeGlass.panelRadius, style: .continuous))
    .contentShape(Rectangle())
  }
}
