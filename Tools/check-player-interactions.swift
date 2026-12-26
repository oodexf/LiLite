import Foundation

@main struct CheckPlayerInteractions {
  static func main() throws {
    func next(_ mode: VideoRepeat, _ cid: Int64, queue: PlayerNext.Queue = .absent) -> PlayerNext {
      PlayerNext.archive(mode: mode, bvid: "a", cid: cid, parts: [3, 2, 1], collection: ["a", "b"],
        queue: queue, related: ["a", "c"])
    }
    precondition(next(.pause, 3) == .end && next(.one, 3) == .restart)
    precondition(next(.related, 3, queue: .item("q")) == .part(2))
    precondition(next(.order, 1) == .collection("b"))
    precondition(next(.order, 1, queue: .item("q")) == .queue("q"))
    precondition(next(.order, 1, queue: .exhausted) == .end)
    precondition(next(.related, 1, queue: .exhausted) == .related("c"))
    precondition(next(.cycle, 1, queue: .restart) == .part(3))
    precondition(PlayerNext.archive(mode: .cycle, bvid: "a", cid: 2, parts: [1,2], collection: []) == .part(1))
    precondition(PlayerNext.episode(mode: .related, current: 1, playable: [1,3]) == .episode(3))
    precondition(PlayerNext.episode(mode: .order, current: 1, playable: [1,3], queue: .exhausted) == .end)
    precondition(PlayerNext.episode(mode: .cycle, current: 3, playable: [1,3]) == .episode(1))
    precondition(PlayerNext.episode(2).countdownSeconds == 10 && PlayerNext.restart.countdownSeconds == nil)
    var window = MediaPageWindow<String>(identify: { $0 }, playable: { $0 != "skip" })
    window.put(1, ["a", "skip"], hasNext: true)
    let row = window.slots(1)[0]
    guard case .fetch(2) = window.step(from: row, forward: true) else { fatalError() }
    window.put(2, ["a", "b"], hasNext: false)
    guard case .found(let b) = window.step(from: row, forward: true), b.item == "b" else { fatalError() }
    window.reversed = true
    guard case .found(let a) = window.step(from: b, forward: true), a.item == "a" else { fatalError() }

    let data = Data(#"{"view_points":[{"from":10,"imgUrl":"//example.org/a"},{"from":0,"to":5},{"from":10},{"from":-1},{"from":"bad"}]}"#.utf8)
    let rows = try JSONDecoder().decode(VideoPositions.self, from: data).chapters
    func chapter(_ seconds: Double) -> VideoPositions.Chapter? {
      VideoPositions.Chapter.current(in: rows, at: seconds, duration: 20)
    }
    precondition(rows.count == 2 && chapter(0)?.from == 0 && chapter(5) == nil)
    precondition(chapter(10)?.imgUrl != nil && chapter(20) == nil && chapter(.nan) == nil)
    let name = UUID().uuidString
    guard let d = UserDefaults(suiteName: name) else { fatalError() }
    defer { d.removePersistentDomain(forName: name) }
    precondition(VideoRepeat.current(d) == .related)
    d.set(0, forKey: VideoRepeat.key)
    precondition(VideoRepeat.current(d) == .pause)
    precondition(PlayerHold.speed(vertical: false, defaults: d) == 3 && PlayerHold.speed(vertical: true, defaults: d) == 2)
    d.set(1.5, forKey: PlayerHold.lockKey)
    precondition(PlayerHold.lock(d) == .off)
    d.set(2, forKey: PlayerHold.lockKey)
    precondition(PlayerHold.lock(d) == .dragToBottom)
    var layout = PlayerButtonLayout()
    layout[.portraitFull].topRight = [.like, .coin, .favorite]
    layout[.verticalFeed].buttons = [.sponsorMark, .play]
    try layout.save(d)
    precondition(PlayerButtonLayout.current(d) == layout)
    layout.portraitFull.buttons.append(.coin)
    precondition((try? layout.save(d)) == nil)
    layout = PlayerButtonLayout()
    layout.portrait.topRight = [.like]
    precondition((try? layout.validate()) == nil)
    layout.portrait.topRight = []
    layout.landscapeFull.topRight = [.play]
    precondition((try? layout.validate()) == nil)
    d.set(Data("{}".utf8), forKey: PlayerButtonLayout.key)
    precondition(PlayerButtonLayout.current(d) == PlayerButtonLayout())
  }
}
