import SwiftUI
import UIKit

/// 1.0.56: in a portrait room, swiping up opens the next room and swiping down the previous one.
/// The room's page follows the finger and the neighbour's cover comes in behind it; let go far
/// enough and the page slides off, the old room's stream and chat stop as it leaves, and the new
/// room starts. The rooms come from where the room was opened (`LiveRoomTrail`), or from the
/// recommendation feed; `LiveRoomNeighbors` reads on as the end comes near.
@MainActor final class LiveRoomPager: ObservableObject {
  struct Stop: Equatable {
    let id: Int64, title: String, cover: URL?
  }
  /// How far the room's page is moved; negative is up, towards the next room. Its own object:
  /// only the stage watches it, so a drag does not re-render the room.
  final class Motion: ObservableObject {
    @Published fileprivate(set) var offset: CGFloat = 0
  }
  let motion = Motion()
  private var offset: CGFloat {
    get { motion.offset }
    set { motion.offset = newValue }
  }
  @Published private(set) var current: Stop
  @Published private(set) var previous: LiveRoomNeighbors.Destination?
  @Published private(set) var next: LiveRoomNeighbors.Destination?
  /// Reading the directory's next page for a next room.
  @Published private(set) var reading = false
  /// Asks the page to read on again after a failed read, when the end is pulled at.
  @Published private(set) var retry = 0
  private var rooms: LiveRoomNeighbors?
  private var settling = false
  private var generation = 0
  /// The screen's height, safe areas included: how far a page travels to leave.
  var height: CGFloat = 0

  init(id: Int64, title: String, neighbors: LiveRoomNeighbors?) {
    current = .init(id: id, title: title, cover: nil)
    rooms = neighbors
  }

  /// Rooms opened from outside a directory follow the recommendation feed from its first page.
  func prepare(owner: String?, mobile: Bool) async {
    generation &+= 1
    let mark = generation
    if rooms == nil { rooms = try? LiveRoomNeighbors(entry: current.id, owner: owner, mobile: mobile) }
    locate()
    // Keep two rooms ahead; a page of rooms already seen adds none, so try a few pages.
    var pages = 0
    while var list = rooms, list.nextPage != nil, pages < 3, ahead(in: list) < 2 {
      pages += 1
      reading = true
      do { try await list.loadMore() } catch { break }
      guard mark == generation, !Task.isCancelled else { return }
      rooms = list
      locate()
    }
    if mark == generation { reading = false }
  }
  private func ahead(in list: LiveRoomNeighbors) -> Int {
    guard let index = list.ids.firstIndex(of: current.id) else { return 0 }
    return list.ids.count - 1 - index
  }
  private func locate() {
    previous = rooms?.adjacent(to: current.id, step: -1)
    next = rooms?.adjacent(to: current.id, step: 1)
  }
  /// What the strip past the end says while the page is pulled there.
  var endNote: (previous: String, next: String) {
    ("已经是第一个直播间了", reading ? "正在读取更多直播间…" : "没有更多直播间了")
  }

  func drag(_ dy: CGFloat) {
    guard !settling, height > 0 else { return }
    let target = dy < 0 ? next : previous
    // Past either end the page only gives a little.
    offset = target == nil ? dy * 0.3 : max(-height, min(height, dy))
  }
  func release(_ dy: CGFloat, predicted: CGFloat) {
    guard !settling, height > 0 else { return }
    let target = dy < 0 ? next : previous
    let flung = abs(predicted) > height * 0.45 && (predicted < 0) == (dy < 0)
    guard let target, abs(dy) > height * 0.18 || flung else {
      if dy < 0, target == nil, !reading, rooms?.nextPage != nil { retry &+= 1 }
      settle()
      return
    }
    settling = true
    TouchFeedback.light()
    withAnimation(.snappy(duration: 0.28)) {
      offset = dy < 0 ? -height : height
    } completion: { [weak self] in
      self?.arrive(at: target)
    }
  }
  /// The page back in place, as when a drag is given up or the room can no longer be swiped.
  func settle() {
    guard !settling, offset != 0 else { return }
    withAnimation(.snappy(duration: 0.25)) { offset = 0 }
  }
  private func arrive(at target: LiveRoomNeighbors.Destination) {
    var quiet = Transaction()
    quiet.disablesAnimations = true
    withTransaction(quiet) {
      current = .init(id: target.room, title: target.card?.title ?? "直播间 \(target.room)",
        cover: target.cover.flatMap(httpsURL))
      offset = 0
      locate()
    }
    settling = false
  }
}

/// Where a room in a directory was opened from: the rooms the directory has shown so far and how
/// to read on, so the room can swipe through them (`LiveRoomPager`).
@MainActor final class LiveRoomTrail {
  private struct Source { let owner: String?, mobile: Bool, area: Int?, child: String?, sort: String? }
  private var scope: String?
  private var source: Source?
  private var rows: [LiveRoom] = []
  private var nextPage: Int?
  func record(_ page: Page<LiveRoom>, number: Int, scope: String, owner: String?, mobile: Bool,
    area: Int?, child: String?, sort: String?) {
    if number == 1 || scope != self.scope {
      self.scope = scope
      source = .init(owner: owner, mobile: mobile, area: area, child: child, sort: sort)
      rows = []
    }
    rows += page.items
    nextPage = page.next.flatMap(Int.init)
  }
  func neighbors(entry: Int64, scope: String) -> LiveRoomNeighbors? {
    guard scope == self.scope, let source else { return nil }
    return try? LiveRoomNeighbors(entry: entry, owner: source.owner, mobile: source.mobile,
      area: source.area, child: source.child, sort: source.sort, seed: rows, nextPage: nextPage)
  }
}

struct LivePlayer: View {
  @StateObject private var pager: LiveRoomPager
  @EnvironmentObject private var accounts: AccountContext
  @AppStorage("live.directoryMobile") private var mobile = false
  init(id: Int64, title: String, neighbors: LiveRoomNeighbors? = nil) {
    _pager = StateObject(wrappedValue: LiveRoomPager(id: id, title: title, neighbors: neighbors))
  }
  var body: some View {
    let stop = pager.current
    LiveRoomPage(id: stop.id, title: stop.title, cover: stop.cover, pager: pager)
      .id(stop.id)
      .modifier(LiveRoomSwipeStage(pager: pager, motion: pager.motion))
      .task(id: "\(stop.id):\(pager.retry)") {
        // Leave the new room's own requests a head start.
        try? await Task.sleep(for: .milliseconds(600))
        guard !Task.isCancelled else { return }
        await pager.prepare(owner: accounts.state.owner(.role(.recommend)), mobile: mobile)
      }
  }
}

/// Moves the room's page with the finger and lays the neighbouring room (or a note past the end)
/// into the space it leaves. Its own view, so a drag re-renders only this, not the room.
private struct LiveRoomSwipeStage: ViewModifier {
  @ObservedObject var pager: LiveRoomPager
  @ObservedObject var motion: LiveRoomPager.Motion
  func body(content: Content) -> some View {
    let offset = motion.offset
    content
      // The page's status bar and home indicator areas travel with it (they are otherwise painted
      // by what stays behind).
      .background(Color.black.ignoresSafeArea())
      .offset(y: offset)
      .overlay {
        if offset != 0 {
          GeometryReader { g in
            let h = pager.height > 0 ? pager.height : g.size.height
            if offset > 0 {
              edge(pager.previous, note: pager.endNote.previous, offset: offset, height: h, above: true)
            } else {
              edge(pager.next, note: pager.endNote.next, offset: offset, height: h, above: false)
            }
          }
          .ignoresSafeArea()
          .allowsHitTesting(false)
        }
      }
      .background {
        GeometryReader { g in
          Color(white: 0.06).onChange(of: g.size.height, initial: true) { _, h in pager.height = h }
        }
        .ignoresSafeArea()
      }
  }
  @ViewBuilder private func edge(_ room: LiveRoomNeighbors.Destination?, note: String, offset: CGFloat,
    height: CGFloat, above: Bool) -> some View {
    if let room {
      LiveRoomPreview(room: room)
        .frame(height: height)
        .offset(y: above ? offset - height : height + offset)
    } else {
      // The strip the page leaves past the end, its note by the page's edge.
      Text(note).font(.footnote).foregroundStyle(.white.opacity(0.7))
        .padding(above ? .bottom : .top, 10)
        .frame(maxWidth: .infinity)
        .frame(height: abs(offset), alignment: above ? .bottom : .top)
        .background(Color(white: 0.06))
        .frame(maxHeight: .infinity, alignment: above ? .top : .bottom)
    }
  }
}

/// The room coming in: its cover where the picture goes, then its title and anchor, on the cover's
/// blurred backdrop as the room's own page.
private struct LiveRoomPreview: View {
  let room: LiveRoomNeighbors.Destination
  var body: some View {
    let cover = room.cover.flatMap(httpsURL)
    VStack(alignment: .leading, spacing: 10) {
      Color.black.aspectRatio(16 / 9, contentMode: .fit)
        .overlay {
          SiteThumbnail(url: cover) { $0.resizable().scaledToFill() } placeholder: { Color.clear }
        }
        .clipped()
      VStack(alignment: .leading, spacing: 4) {
        Text(room.card?.title ?? "直播间 \(room.room)").font(.headline).lineLimit(2)
        if let name = room.card?.uname, !name.isEmpty {
          Text(name).font(.subheadline).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
        }
      }
      .padding(.horizontal, 16)
      Spacer(minLength: 0)
    }
    .foregroundStyle(.white)
    .padding(.top, WindowMetrics.safeInsets.top)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    .background { LiveRoomBackdrop(url: cover) }
    .clipped()
    .accessibilityElement(children: .combine)
  }
}

/// The vertical pan that swipes between rooms, laid over the picture. A UIKit pan on the page's own
/// view rather than a SwiftUI drag: a room opened from a card goes back by the system's zoom, and
/// only a recognizer can make that pull-down wait (a SwiftUI drag over it does not hold it off).
/// Touches in a list over the picture (a portrait stream's chat) keep scrolling it.
struct LiveRoomSwipeArea: UIViewControllerRepresentable {
  let pager: LiveRoomPager?
  func makeUIViewController(context: Context) -> Probe { Probe() }
  func updateUIViewController(_ probe: Probe, context: Context) {
    probe.pager = pager
    probe.attach()
  }
  static func dismantleUIViewController(_ probe: Probe, coordinator: ()) { probe.detach() }

  final class Probe: UIViewController, UIGestureRecognizerDelegate {
    /// Nil while the room cannot be swiped; a drag under way then goes back.
    var pager: LiveRoomPager? {
      didSet { if pager == nil, let driving { driving.settle(); self.driving = nil } }
    }
    private var pan: UIPanGestureRecognizer?
    private weak var driving: LiveRoomPager?
    private var visible = false
    override func loadView() {
      view = UIView()
      view.isUserInteractionEnabled = false
    }
    override func viewDidAppear(_ animated: Bool) {
      super.viewDidAppear(animated)
      visible = true
      attach()
    }
    override func viewWillDisappear(_ animated: Bool) {
      super.viewWillDisappear(animated)
      visible = false
      detach()
    }
    func attach() {
      guard visible, pan == nil, let host = navigationController?.topViewController?.viewIfLoaded,
        view.isDescendant(of: host) else { return }
      let pan = UIPanGestureRecognizer(target: self, action: #selector(drag(_:)))
      pan.maximumNumberOfTouches = 1
      pan.delegate = self
      host.addGestureRecognizer(pan)
      self.pan = pan
    }
    func detach() {
      driving?.settle()
      driving = nil
      if let pan { pan.view?.removeGestureRecognizer(pan) }
      pan = nil
    }
    @objc private func drag(_ pan: UIPanGestureRecognizer) {
      // In the window: the page moves under the finger, the window does not.
      let dy = pan.translation(in: nil).y
      switch pan.state {
      case .began, .changed:
        if driving == nil { driving = pager }
        driving?.drag(dy)
      case .ended:
        driving?.release(dy, predicted: dy + pan.velocity(in: nil).y * 0.25)
        driving = nil
      default:
        driving?.settle()
        driving = nil
      }
    }
    func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
      guard pager != nil, view.window != nil, view.bounds.contains(touch.location(in: view)) else { return false }
      var hit = touch.view
      while let current = hit, current !== gesture.view {
        if current is UIScrollView { return false }
        hit = current.superview
      }
      return true
    }
    func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
      guard pager != nil, let pan = gesture as? UIPanGestureRecognizer else { return false }
      let v = pan.velocity(in: nil)
      return abs(v.y) > abs(v.x)
    }
    /// The zoom's pull-down, Back and the picture's own taps wait for a vertical swipe to fail.
    func gestureRecognizer(_ gesture: UIGestureRecognizer,
      shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
      !(other.view is UIScrollView)
    }
  }
}
