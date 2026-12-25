import SwiftUI

/// What one of the three positions under a dynamic card shows (2.0.1: 动态卡片底部的三个按钮可以自定义).
enum DynamicAction: String, CaseIterable, Identifiable {
  case forward, comment, like, share, copyLink, none
  var id: Self { self }
  var label: String {
    switch self {
    case .forward: "转发"
    case .comment: "评论"
    case .like: "点赞"
    case .share: "分享"
    case .copyLink: "复制链接"
    case .none: "不显示"
    }
  }
  var symbol: String {
    switch self {
    case .forward: "arrowshape.turn.up.right"
    case .comment: "bubble.left"
    case .like: "hand.thumbsup"
    case .share: "square.and.arrow.up"
    case .copyLink: "link"
    case .none: "nosign"
    }
  }
}

/// The three positions, stored as `forward,comment,like` under `social.actionSlots`.
enum DynamicActionSlots {
  static let key = "social.actionSlots"
  static let fallback: [DynamicAction] = [.forward, .comment, .like]
  static let fallbackRaw = encode(fallback)
  static let positions = ["左", "中", "右"]

  static func encode(_ actions: [DynamicAction]) -> String { actions.map(\.rawValue).joined(separator: ",") }
  static func valid(_ raw: String) -> Bool {
    let parts = raw.split(separator: ",", omittingEmptySubsequences: false)
    return parts.count == positions.count && parts.allSatisfy { DynamicAction(rawValue: String($0)) != nil }
  }
  /// Anything malformed falls back to the default so the bar never loses a button by accident.
  static func decode(_ raw: String) -> [DynamicAction] {
    guard valid(raw) else { return fallback }
    return raw.split(separator: ",").compactMap { DynamicAction(rawValue: String($0)) }
  }
  /// Choosing an action another position already shows swaps the two, so nothing appears twice.
  static func assign(_ action: DynamicAction, at index: Int, in raw: String) -> String {
    var slots = decode(raw)
    guard slots.indices.contains(index) else { return raw }
    if action != .none, let other = slots.firstIndex(of: action), other != index {
      slots[other] = slots[index]
    }
    slots[index] = action
    return encode(slots)
  }
  /// The detail page's bar keeps 分享 after the first position unless it is already one of the three,
  /// which is the original forward / share / comment / like with the default slots.
  static func detail(_ slots: [DynamicAction]) -> [DynamicAction] {
    slots.contains(.share) ? slots : Array(slots.prefix(1)) + [.share] + Array(slots.dropFirst())
  }
}

/// One button's face, shared by the real bar and the settings preview.
struct DynamicActionFace: View {
  let symbol: String
  let label: String
  var body: some View {
    HStack(spacing: 5) {
      Image(systemName: symbol).font(.system(size: 15, weight: .medium))
      Text(label).font(.footnote).monospacedDigit().lineLimit(1)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .contentShape(Rectangle())
  }
}

/// 设置 › 动态 › 动态卡片按钮.
struct DynamicActionSlotsPanel: View {
  @AppStorage(DynamicActionSlots.key) private var raw = DynamicActionSlots.fallbackRaw
  var body: some View {
    let slots = DynamicActionSlots.decode(raw)
    Form {
      Section {
        preview(slots)
      } header: {
        Text("预览")
      }
      Section {
        ForEach(slots.indices, id: \.self) { index in
          Picker(selection: Binding(get: { slots[index] }, set: { raw = DynamicActionSlots.assign($0, at: index, in: raw) })) {
            ForEach(DynamicAction.allCases) { Label($0.label, systemImage: $0.symbol).tag($0) }
          } label: {
            Text(DynamicActionSlots.positions[index])
          }
        }
      } footer: {
        Text("动态详情页的底栏也按这里显示。没有选「分享」时，详情页会在第一个按钮后面加上分享。")
      }
      Section {
        Button("恢复默认") { raw = DynamicActionSlots.fallbackRaw }
          .disabled(DynamicActionSlots.encode(slots) == DynamicActionSlots.fallbackRaw)
      }
    }
    .navigationTitle("动态卡片按钮")
  }

  private func preview(_ slots: [DynamicAction]) -> some View {
    HStack(spacing: 0) {
      ForEach(Array(slots.enumerated()), id: \.offset) { _, action in
        if action == .none {
          Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
          DynamicActionFace(symbol: action.symbol, label: action.label)
        }
      }
    }
    .foregroundStyle(.secondary)
    .frame(height: 42)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("预览：" + slots.map(\.label).joined(separator: "、"))
  }
}
