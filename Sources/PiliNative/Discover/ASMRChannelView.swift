import SwiftUI

/// 助眠 home channel (1.0.80): ASMR videos by trigger, sorted and filtered by length, played as a
/// continuous 听视频 list. Unrelated results are dropped by `ASMRQuery.accepts`.
struct ASMRChannelView: View {
  @EnvironmentObject private var accounts: AccountContext
  @State private var query = ASMRQuery()
  @State private var draft = ""
  @State private var videos: [Video] = []
  @State private var next: Int? = 1
  @State private var loading = false
  @State private var issue: String?
  @State private var listening = false
  @State private var generation = 0
  private var owner: String? { accounts.state.owner(.role(.recommend)) }
  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 12) {
        controls
        CatalogGrid(home: true, gap: HomeCardStyle.gap, rowSpacing: CGFloat(HomeCardStyle.gap)) {
          ForEach(videos) { v in
            Button { play(from: v.bvid) } label: { HomeVideoCard(video: v) }
              .buttonStyle(.plain)
              .onAppear { if v.id == videos.last?.id { Task { await load(reset: false) } } }
          }
        }
        footer
      }
      .padding(.horizontal, HomeCardStyle.gap).padding(.top, 4).padding(.bottom, 96)
    }
    .piliRefreshable { await load(reset: true) }
    .task(id: query) { await load(reset: true) }
    .piliSheet(isPresented: $listening) {
      PiliNavigationStack { ListenView().toolbar { Button("完成") { listening = false } } }
    }
  }
  private var controls: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(spacing: 10) {
        Button { play(from: nil) } label: { Label("全部收听", systemImage: "headphones") }
          .piliGlassButton(prominent: true).disabled(videos.isEmpty)
        Button { play(from: nil, shuffle: true) } label: { Label("随机", systemImage: "shuffle") }
          .piliGlassButton().disabled(videos.isEmpty)
        SleepTimerButton().labelStyle(.iconOnly)
        Spacer(minLength: 0)
        Menu {
          Picker("排序", selection: $query.sort) {
            Text("综合").tag(ASMRQuery.Sort.relevance)
            Text("最新").tag(ASMRQuery.Sort.newest)
            Text("播放最多").tag(ASMRQuery.Sort.plays)
            Text("收藏最多").tag(ASMRQuery.Sort.saves)
          }
          Picker("时长", selection: $query.length) {
            Text("全部时长").tag(ASMRQuery.Length.any)
            Text("10 分钟以下").tag(ASMRQuery.Length.under10)
            Text("10–30 分钟").tag(ASMRQuery.Length.from10to30)
            Text("30–60 分钟").tag(ASMRQuery.Length.from30to60)
            Text("60 分钟以上").tag(ASMRQuery.Length.over60)
          }
        } label: {
          Image(systemName: "line.3.horizontal.decrease.circle").font(.title3)
        }.accessibilityLabel("排序与时长")
      }
      ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: 8) {
          ForEach(ASMRQuery.Trigger.allCases, id: \.self) { t in
            let on = query.trigger == t
            Button { query.trigger = t } label: {
              Text(t.rawValue).font(.subheadline.weight(on ? .semibold : .regular))
                .padding(.horizontal, 12).padding(.vertical, 6)
                .foregroundStyle(on ? Color.white : Color.primary)
                .background(on ? Color.accentColor : Color(uiColor: .tertiarySystemFill), in: Capsule())
            }.buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
          }
        }
      }
      HStack {
        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
        TextField("在助眠频道里搜索", text: $draft).submitLabel(.search)
          .onSubmit { query.keyword = draft }
        if !query.keyword.isEmpty {
          Button { draft = ""; query.keyword = "" } label: { Image(systemName: "xmark.circle.fill") }
            .foregroundStyle(.secondary).accessibilityLabel("清除搜索")
        }
      }
      .padding(.horizontal, 12).padding(.vertical, 8)
      .background(Color(uiColor: .tertiarySystemFill), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
  }
  @ViewBuilder private var footer: some View {
    HStack {
      Spacer()
      if loading { ProgressView() }
      else if let issue {
        VStack(spacing: 8) {
          Text(issue).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
          Button("重试") { Task { await load(reset: videos.isEmpty) } }
        }
      } else if videos.isEmpty { Text("没有找到符合条件的视频").font(.footnote).foregroundStyle(.secondary) }
      else if next == nil { Text("没有更多了").font(.footnote).foregroundStyle(.tertiary) }
      Spacer()
    }.padding(.vertical, 16)
  }
  private func play(from bvid: String?, shuffle: Bool = false) {
    guard !videos.isEmpty else { return }
    ListenQueue.shared.playASMR(videos, from: shuffle ? nil : bvid, shuffle: shuffle)
    listening = true
  }
  private func load(reset: Bool) async {
    if reset {
      generation += 1
      videos = []
      next = 1
      issue = nil
    }
    guard let page = next, !loading || reset else { return }
    let stamp = generation
    loading = true
    defer { if stamp == generation { loading = false } }
    do {
      let result = try await BiliAPI.shared.asmr(query, page: page, owner: owner,
        excluding: Set(videos.map(\.bvid)))
      guard stamp == generation else { return }
      videos += result.items
      next = result.next.flatMap(Int.init)
      issue = nil
    } catch is CancellationError {
    } catch {
      guard stamp == generation else { return }
      issue = error.localizedDescription
    }
  }
}
