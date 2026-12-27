import SwiftUI

/// 播放器按钮 (#26, closed-source 1.0.62 / 1.0.75): for the portrait player and both fullscreen
/// orientations, which buttons show and in what order; fullscreen can also put 点赞 / 投币 / 收藏 in
/// the top right corner. Saved as PlayerButtonLayout (`player.buttons`) on every change.
struct PlayerButtonSettings: View {
  typealias Layout = PlayerButtonLayout
  typealias Button = PlayerButtonLayout.Button
  @AppStorage(PlayerButtonLayout.key) private var data = Data()
  @State private var surface = PlayerButtonLayout.Surface.portrait
  @State private var issue: String?
  @AppStorage("theater.lockButton") private var lockButton = true
  @AppStorage("theater.captureButton") private var captureButton = true
  @AppStorage("theater.actionBar") private var actions = true
  private var layout: Layout { Layout.decode(data) }
  private var regions: [Button.Region] {
    surface.fullscreen ? [.leading, .trailing, .header, .edge] : [.leading, .trailing]
  }

  var body: some View {
    List {
      Section {
        Picker("位置", selection: $surface) {
          ForEach(PlayerButtonLayout.Surface.editable, id: \.self) { Text($0.title).tag($0) }
        }
        .pickerStyle(.segmented).labelsHidden()
        .settingAnchor("PlayerButtonSettings/按钮位置")
      } footer: {
        Text(surface.note + "按钮显示在各自的位置，顺序在同一位置内生效。")
      }
      ForEach(regions, id: \.self) { region in
        let items = layout.shown(surface, region)
        if !items.isEmpty {
          Section(regionTitle(region)) {
            ForEach(items) { row($0) }
              .onMove { move(region, $0, $1) }
              .onDelete { offsets in hide(offsets.map { items[$0] }) }
          }
        }
      }
      if surface.fullscreen {
        Section {
          ForEach(layout[surface].topRight) { row($0) }
            .onMove { from, to in
              var l = layout
              l[surface].topRight.move(fromOffsets: from, toOffset: to)
              save(l)
            }
            .onDelete { offsets in hide(offsets.map { layout[surface].topRight[$0] }) }
          if layout[surface].topRight.isEmpty {
            Text("没有按钮").foregroundStyle(.secondary).deleteDisabled(true).moveDisabled(true)
          }
        } header: {
          Text("右上角")
        } footer: {
          Text("点赞、投币和收藏可以放在底栏，也可以放在全屏的右上角。")
        }
      }
      let hidden = surface.candidates.filter { !layout[surface].buttons.contains($0) && !layout[surface].topRight.contains($0) }
      if !hidden.isEmpty {
        Section("未显示") {
          ForEach(hidden) { b in addRow(b) }
            .deleteDisabled(true).moveDisabled(true)
        }
      }
      Section {
        SwiftUI.Button("恢复默认", role: .destructive) {
          var l = layout
          l[surface] = Layout()[surface]
          save(l)
        }
        .disabled(layout[surface] == Layout()[surface])
        .deleteDisabled(true).moveDisabled(true)
        .settingAnchor("PlayerButtonSettings/恢复默认")
      } footer: {
        if let note { Text(note) }
      }
    }
    .environment(\.editMode, .constant(.active))
    .navigationTitle("播放器按钮")
    .navigationBarTitleDisplayMode(.inline)
    .alert("播放器按钮", isPresented: Binding(get: { issue != nil }, set: { if !$0 { issue = nil } })) {
      SwiftUI.Button("好") {}
    } message: { Text(issue ?? "") }
  }

  private func regionTitle(_ region: Button.Region) -> String {
    switch region {
    case .leading: surface.fullscreen ? "底栏左侧" : "进度条左侧"
    case .trailing: surface.fullscreen ? "底栏右侧" : "进度条右侧"
    case .header: "顶栏右侧"
    case .edge: "画面左侧"
    }
  }
  /// The fullscreen switches elsewhere in 播放器 still apply.
  private var note: String? {
    guard surface.fullscreen else { return nil }
    var off: [String] = []
    if !lockButton { off.append("「全屏显示锁定按钮」") }
    if !captureButton { off.append("「全屏显示截图按钮」") }
    if !actions { off.append("「全屏显示点赞、投币和收藏」") }
    let fixed = "发弹幕和画面比例固定在顶栏的更多前面。"
    return off.isEmpty ? fixed : fixed + off.joined(separator: "、") + "已关闭，对应按钮不会显示。"
  }

  private func row(_ b: Button) -> some View {
    Label(b.title, systemImage: b.symbol)
      .accessibilityLabel(b.title)
  }
  @ViewBuilder private func addRow(_ b: Button) -> some View {
    let label = HStack(spacing: 12) {
      Image(systemName: "plus.circle.fill").foregroundStyle(.green).font(.title3)
      Label(b.title, systemImage: b.symbol).foregroundStyle(Color.primary)
      Spacer(minLength: 0)
    }
    .contentShape(Rectangle())
    if surface.fullscreen && b.cornerCapable {
      Menu {
        SwiftUI.Button("加到底栏", systemImage: "rectangle.bottomhalf.inset.filled") { add(b, corner: false) }
        SwiftUI.Button("加到右上角", systemImage: "rectangle.inset.topright.filled") { add(b, corner: true) }
      } label: { label }
      .accessibilityLabel("添加" + b.title)
    } else {
      SwiftUI.Button { add(b, corner: false) } label: { label }
        .accessibilityLabel("添加" + b.title)
    }
  }

  // MARK: Changes

  private func save(_ l: Layout) {
    do {
      try l.save()
      TouchFeedback.light()
    } catch { issue = error.localizedDescription }
  }
  /// Reorders within one place; the other places keep their positions in the stored list.
  private func move(_ region: Button.Region, _ from: IndexSet, _ to: Int) {
    var l = layout
    var items = l.shown(surface, region)
    items.move(fromOffsets: from, toOffset: to)
    var next = items.makeIterator()
    l[surface].buttons = l[surface].buttons.map {
      $0.region(fullscreen: surface.fullscreen) == region ? next.next() ?? $0 : $0
    }
    save(l)
  }
  private func hide(_ buttons: [Button]) {
    var l = layout
    l[surface].buttons.removeAll { buttons.contains($0) }
    l[surface].topRight.removeAll { buttons.contains($0) }
    save(l)
  }
  private func add(_ b: Button, corner: Bool) {
    var l = layout
    l[surface].buttons.removeAll { $0 == b }
    l[surface].topRight.removeAll { $0 == b }
    if corner { l[surface].topRight.append(b) } else { l[surface].buttons.append(b) }
    save(l)
  }
}
