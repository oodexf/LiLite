import AVFoundation
import CoreImage
import PhotosUI
import SwiftUI
import Vision

/// 扫一扫 (1.0.62): scan a login code for a TV, tablet or web page, or a bilibili link.
/// Camera, a picture from Photos, and the torch. A login code shows who would approve it first;
/// only 确认 opens the official confirmation page, which shows the site's own remote-login warning.
struct ScanView: View {
  @Environment(\.openURL) private var openURL
  @State private var scanning = true
  @State private var torch = false
  @State private var busy = false
  @State private var issue: String?
  @State private var cameraDenied = false
  @State private var picked: PhotosPickerItem?
  @State private var login: ScanLogin?
  @State private var link: SharedLink?
  @State private var confirmed: URL?
  var body: some View {
    ZStack {
      Color.black.ignoresSafeArea()
      if cameraDenied {
        ContentUnavailableView {
          Label("无法使用相机", systemImage: "camera.fill")
        } description: {
          Text("请在系统设置里允许轻哩使用相机，或者从相册选一张二维码图片。")
        } actions: {
          Button("打开设置") { if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) } }
        }.foregroundStyle(.white)
      } else {
        QRCameraView(active: scanning && login == nil, torch: torch,
          found: { text in Task { await handle(text) } },
          denied: { cameraDenied = true })
          .ignoresSafeArea()
        RoundedRectangle(cornerRadius: 24, style: .continuous)
          .strokeBorder(.white.opacity(0.85), lineWidth: 3)
          .frame(width: 240, height: 240)
          .allowsHitTesting(false)
      }
      VStack {
        Spacer()
        if busy { ProgressView().tint(.white).padding(.bottom, 12) }
        if let issue {
          VStack(spacing: 10) {
            Text(issue).font(.subheadline).foregroundStyle(.white).multilineTextAlignment(.center)
            Button("重新扫描") { self.issue = nil; scanning = true }.piliGlassButton()
          }
          .padding(16).background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
          .padding(.bottom, 12)
        } else {
          Text("将二维码放入框内").font(.footnote).foregroundStyle(.white.opacity(0.85)).padding(.bottom, 12)
        }
        HStack(spacing: 40) {
          PhotosPicker(selection: $picked, matching: .images) {
            control("photo.on.rectangle", "相册")
          }
          Button { torch.toggle() } label: {
            control(torch ? "flashlight.on.fill" : "flashlight.off.fill", "手电筒")
          }.disabled(cameraDenied)
        }
        .padding(.bottom, 30)
      }
    }
    .navigationTitle("扫一扫").navigationBarTitleDisplayMode(.inline)
    .toolbarColorScheme(.dark, for: .navigationBar)
    .onChange(of: picked) { _, item in
      guard let item else { return }
      picked = nil
      Task { await read(item) }
    }
    .sheet(item: $login) { request in
      ScanLoginConfirm(request: request) { url in
        login = nil
        confirmed = url
      } cancel: {
        login = nil
        scanning = true
      }
    }
    .navigationDestination(item: $link) { LinkDestination(item: $0) }
    .navigationDestination(item: $confirmed) { SitePage(url: $0) }
    .onDisappear { torch = false }
  }
  private func control(_ symbol: String, _ title: String) -> some View {
    VStack(spacing: 6) {
      Image(systemName: symbol).font(.title2).frame(width: 56, height: 56)
        .background(.white.opacity(0.18), in: Circle())
      Text(title).font(.caption)
    }.foregroundStyle(.white)
  }
  @MainActor private func handle(_ text: String) async {
    guard scanning, !busy else { return }
    scanning = false
    busy = true
    defer { busy = false }
    do {
      switch try await ScanTarget.resolve(text) {
      case .login(let request): TouchFeedback.light(); login = request
      case .link(let target): TouchFeedback.light(); link = target
      }
    } catch {
      issue = error.localizedDescription
    }
  }
  @MainActor private func read(_ item: PhotosPickerItem) async {
    issue = nil
    busy = true
    let data = try? await item.loadTransferable(type: Data.self)
    busy = false
    guard let data, let image = UIImage(data: data)?.cgImage else { issue = "无法读取这张图片"; return }
    let found = await Task.detached(priority: .userInitiated) { () -> String? in
      let request = VNDetectBarcodesRequest()
      request.symbologies = [.qr]
      try? VNImageRequestHandler(cgImage: image).perform([request])
      if let text = request.results?.first?.payloadStringValue { return text }
      // Vision can fail without a neural engine (the simulator, some older devices).
      let detector = CIDetector(ofType: CIDetectorTypeQRCode, context: nil,
        options: [CIDetectorAccuracy: CIDetectorAccuracyHigh])
      return detector?.features(in: CIImage(cgImage: image))
        .compactMap { ($0 as? CIQRCodeFeature)?.messageString }.first
    }.value
    guard let found else { issue = "图片里没有找到二维码"; return }
    scanning = true
    await handle(found)
  }
}

extension ScanLogin: Identifiable {
  var id: String { owner + ":" + label + ":" + String(describing: device) }
}

/// Who would approve the login, and where; 确认 checks the account again and opens the official page.
private struct ScanLoginConfirm: View {
  let request: ScanLogin
  let confirm: (URL) -> Void
  let cancel: () -> Void
  @State private var issue: String?
  @State private var busy = false
  var body: some View {
    VStack(spacing: 18) {
      Image(systemName: request.device == .web ? "desktopcomputer" : "tv")
        .font(.system(size: 48)).foregroundStyle(.tint).padding(.top, 28)
      Text(request.device == .web ? "登录电脑网页版" : "登录电视或平板").font(.title3.weight(.semibold))
      VStack(spacing: 4) {
        Text("将使用当前账号").font(.subheadline).foregroundStyle(.secondary)
        Text(request.label).font(.headline)
      }
      Label("请确认是你本人在另一台设备上发起的登录。如果二维码来自他人或陌生网页，确认后对方会得到你的账号。",
        systemImage: "exclamationmark.shield")
        .font(.footnote).foregroundStyle(.orange)
        .fixedSize(horizontal: false, vertical: true)
        .padding(12).background(.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
      if let issue { Text(issue).font(.footnote).foregroundStyle(.red) }
      Spacer(minLength: 0)
      VStack(spacing: 10) {
        Button {
          busy = true
          Task {
            defer { busy = false }
            do { confirm(try await request.confirmationURL()) } catch { issue = error.localizedDescription }
          }
        } label: {
          Text("下一步：在官方页面确认").frame(maxWidth: .infinity)
        }.piliGlassButton(prominent: true).disabled(busy)
        Button("取消", role: .cancel, action: cancel).piliGlassButton()
      }
      Text("下一步会打开哔哩哔哩的官方确认页，异地登录提示和最终的「确认登录」都在那一页。")
        .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
    }
    .padding(.horizontal, 24).padding(.bottom, 20)
    .presentationDetents([.large])
    .interactiveDismissDisabled(busy)
  }
}

/// The camera feed, reporting each QR payload once while active.
private struct QRCameraView: UIViewRepresentable {
  let active: Bool
  let torch: Bool
  let found: (String) -> Void
  let denied: () -> Void
  func makeCoordinator() -> Coordinator { Coordinator() }
  func makeUIView(context: Context) -> Preview {
    let view = Preview()
    context.coordinator.attach(view, found: found, denied: denied)
    return view
  }
  func updateUIView(_ view: Preview, context: Context) {
    context.coordinator.found = found
    context.coordinator.set(active: active, torch: torch)
  }
  static func dismantleUIView(_ view: Preview, coordinator: Coordinator) { coordinator.stop() }

  final class Preview: UIView {
    override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
    var preview: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
  }
  final class Coordinator: NSObject, AVCaptureMetadataOutputObjectsDelegate, @unchecked Sendable {
    private let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "pilinative.scan")
    private var device: AVCaptureDevice?
    private var active = true, torch = false
    private var last: String?
    var found: ((String) -> Void)?
    func attach(_ view: Preview, found: @escaping (String) -> Void, denied: @escaping () -> Void) {
      self.found = found
      view.preview.session = session
      view.preview.videoGravity = .resizeAspectFill
      Task { @MainActor in
        let allowed: Bool
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: allowed = true
        case .notDetermined: allowed = await AVCaptureDevice.requestAccess(for: .video)
        default: allowed = false
        }
        guard allowed else { denied(); return }
        queue.async { self.configure() }
      }
    }
    private func configure() {
      guard let camera = AVCaptureDevice.default(for: .video),
        let input = try? AVCaptureDeviceInput(device: camera), session.canAddInput(input) else { return }
      device = camera
      session.beginConfiguration()
      session.addInput(input)
      let output = AVCaptureMetadataOutput()
      if session.canAddOutput(output) {
        session.addOutput(output)
        output.setMetadataObjectsDelegate(self, queue: .main)
        output.metadataObjectTypes = output.availableMetadataObjectTypes.contains(.qr) ? [.qr] : []
      }
      session.commitConfiguration()
      session.startRunning()
      applyTorch()
    }
    func set(active: Bool, torch: Bool) {
      if active && !self.active { last = nil }
      self.active = active
      if torch != self.torch { self.torch = torch; queue.async { self.applyTorch() } }
    }
    private func applyTorch() {
      guard let device, device.hasTorch, (try? device.lockForConfiguration()) != nil else { return }
      device.torchMode = torch ? .on : .off
      device.unlockForConfiguration()
    }
    func stop() {
      torch = false
      queue.async { self.applyTorch(); self.session.stopRunning() }
    }
    func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput objects: [AVMetadataObject],
      from connection: AVCaptureConnection) {
      guard active, let code = objects.compactMap({ $0 as? AVMetadataMachineReadableCodeObject }).first?.stringValue,
        code != last else { return }
      last = code
      found?(code)
    }
  }
}
