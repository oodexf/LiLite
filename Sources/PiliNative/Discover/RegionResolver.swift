import Foundation

private final class ResolverRedirects: NSObject, URLSessionTaskDelegate {
  func urlSession(_ session: URLSession, task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
    completionHandler: @escaping (URLRequest?) -> Void) {
    completionHandler(nil)
  }
}

extension AccountJar {
  func resolveRegion(_ settings: RegionResolverSettings, episode: Int64, cid: Int64,
    quality: Int, language: String?, owner: String) async throws -> EpisodePlayPayload.Info {
    do {
      var token: String?
      let before = try presentedState()
      guard (before.owner(.role(.video)) ?? "") == owner else { throw CancellationError() }
      if !owner.isEmpty, settings.consentOwner == owner, before.owner(.role(.heartbeat)) != nil {
        let identity = try await current(.role(.video), credentials: .mobile)
        guard identity?.id == owner else { throw CancellationError() }
        token = identity?.mobileToken
      }
      let state = try presentedState()
      guard (state.owner(.role(.video)) ?? "") == owner, settings == .current(), !Task.isCancelled else {
        throw CancellationError()
      }
      // Isolated from web cookies, imported trust anchors, app auth headers and request logging.
      let config = URLSessionConfiguration.ephemeral
      config.httpCookieStorage = nil
      config.httpShouldSetCookies = false
      config.urlCredentialStorage = nil
      config.urlCache = nil
      config.timeoutIntervalForResource = 25
      let client = URLSession(configuration: config, delegate: ResolverRedirects(), delegateQueue: nil)
      defer { client.invalidateAndCancel() }
      let request = try settings.request(episode: episode, cid: cid, quality: quality, language: language,
        owner: owner, privatePlayback: state.owner(.role(.heartbeat)) == nil, token: token)
      let (bytes, response) = try await client.bytes(for: request)
      let limit = 4 * 1024 * 1024
      guard (response as? HTTPURLResponse)?.statusCode == 200, response.expectedContentLength <= limit else {
        throw URLError(.badServerResponse)
      }
      var body = Data()
      for try await byte in bytes {
        guard body.count < limit else { throw URLError(.badServerResponse) }
        body.append(byte)
      }
      try Task.checkCancellation()
      guard settings == .current(), (try presentedState().owner(.role(.video)) ?? "") == owner else {
        throw CancellationError()
      }
      return try RegionResolverPolicy.validated(body, episode: episode, cid: cid)
    } catch is CancellationError { throw CancellationError() }
    catch {
      try Task.checkCancellation()
      // A transport error may contain a URL with access_key. Never propagate it or remote text.
      throw ServiceError("\(settings.selected.label)解析服务器请求失败或返回了无效播放地址")
    }
  }
}
