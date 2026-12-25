import UIKit
import os.signpost

/// The second display tick gives the first frame a chance to commit. This is a
/// scheduling proxy. Instruments must still correlate the actual tap and response.
@MainActor final class ForegroundTrace: NSObject {
  static let shared = ForegroundTrace()
  private let log = OSLog(subsystem: Bundle.main.bundleIdentifier ?? "LiLite", category: .pointsOfInterest)
  private var interval: OSSignpostID?
  private var display: CADisplayLink?
  private var firstTick = false

  func install() {
    let center = NotificationCenter.default
    center.addObserver(self, selector: #selector(begin), name: UIApplication.willEnterForegroundNotification, object: nil)
    center.addObserver(self, selector: #selector(active), name: UIApplication.didBecomeActiveNotification, object: nil)
    center.addObserver(self, selector: #selector(cancel), name: UIApplication.didEnterBackgroundNotification, object: nil)
  }
  @objc private func begin() {
    cancel()
    let id = OSSignpostID(log: log)
    interval = id
    os_signpost(.begin, log: log, name: "ForegroundToFrame", signpostID: id)
  }
  @objc private func active() {
    if interval == nil { begin() }
    guard display == nil else { return }
    firstTick = false
    let link = CADisplayLink(target: self, selector: #selector(tick))
    display = link
    link.add(to: .main, forMode: .common)
  }
  @objc private func tick() {
    guard firstTick else { firstTick = true; return }
    finish(cancelled: false)
  }
  @objc private func cancel() { finish(cancelled: true) }
  private func finish(cancelled: Bool) {
    display?.invalidate()
    display = nil
    guard let id = interval else { return }
    interval = nil
    os_signpost(.end, log: log, name: "ForegroundToFrame", signpostID: id, "cancelled=%d", cancelled ? 1 : 0)
  }
  func measureRenderer(_ work: () -> Void) {
    let id = OSSignpostID(log: log)
    os_signpost(.begin, log: log, name: "MPVResumeRenderer", signpostID: id)
    work()
    os_signpost(.end, log: log, name: "MPVResumeRenderer", signpostID: id)
  }
}
