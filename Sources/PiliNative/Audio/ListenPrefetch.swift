import Foundation
import Network

/// The byte prefix is tied to the exact URL and the authorization of its rendition.
struct ListenPrefix {
  let url: URL, packet: RangeTransport.Response

  static func fetch(_ source: ListenMedia, speculative: Bool) async throws -> Self? {
    guard source.legacy == nil, let url = source.urls.first, !url.isFileURL else { return nil }
    try await source.authorize()
    let index = source.stream.flatMap { ByteSpan($0.SegmentBase.indexRange) }
    let limit = max(64 * 1024, min(256 * 1024, Int(index?.upper ?? 0)) + 1)
    var request = URLRequest(url: url)
    request.timeoutInterval = speculative ? 6 : 3
    if speculative {
      request.allowsCellularAccess = false
      request.allowsExpensiveNetworkAccess = false
      request.allowsConstrainedNetworkAccess = false
    }
    MediaClientIdentity.expected(for: url).apply(to: &request, reference: source.reference)
    request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
    request.setValue("bytes=0-\(limit - 1)", forHTTPHeaderField: "Range")
    let transport = RangeTransport()
    defer { transport.close() }
    let packet = try await transport.response(request, limit: limit, acceptsShortResource: true)
    try Task.checkCancellation()
    try await source.authorize()
    return Self(url: url, packet: packet)
  }
}

@MainActor final class ListenPrefetch {
  private struct Entry {
    let source: ListenMedia, prefix: ListenPrefix, date: Date, owner: String?, videoOwner: String?
  }
  private var entries: [String: Entry] = [:]
  private var task: Task<Void, Never>?
  private var permitted: Bool {
    let path = MediaNetwork.shared.monitor.currentPath
    return path.status == .satisfied && ListenPolicy.mayWarm(wifi: path.usesInterfaceType(.wifi),
      expensive: path.isExpensive, constrained: path.isConstrained)
  }
  func clear() {
    task?.cancel()
    task = nil
    entries.removeAll()
  }
  func take(_ track: ListenTrack, owner: String?, videoOwner: String?) -> (ListenMedia, ListenPrefix)? {
    guard let hit = entries.removeValue(forKey: track.id), hit.owner == owner, hit.videoOwner == videoOwner,
      permitted, (0..<120).contains(Date().timeIntervalSince(hit.date)) else { return nil }
    return (hit.source, hit.prefix)
  }
  func warm(_ tracks: [ListenTrack], owner: String?) {
    clear()
    guard permitted, !tracks.isEmpty else { return }
    task = Task { [weak self] in
      for t in tracks {
        do {
          guard self?.permitted == true, !Task.isCancelled else { return }
          let state = try await AccountJar.shared.presentedState()
          guard state.active == owner else { return }
          let video = state.owner(.role(.video))
          let source = try await BiliAPI.shared.listeningMedia(t, owner: owner, videoOwner: video)
          guard self?.permitted == true, !Task.isCancelled, !source.preview,
            let prefix = try await ListenPrefix.fetch(source, speculative: true), !Task.isCancelled else { continue }
          self?.entries[t.id] = Entry(source: source, prefix: prefix, date: Date(), owner: owner, videoOwner: video)
        } catch { continue }
      }
    }
  }
}
