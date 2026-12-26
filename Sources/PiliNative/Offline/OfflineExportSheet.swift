import Photos
import SwiftUI

/// 无损导出 (1.0.72): rewraps a cached video as MP4 or MOV without re-encoding, with progress
/// and cancel, then saves it to Photos, to Files or anywhere through the share sheet. The
/// temporary file goes when the sheet does.
struct OfflineExportSheet: View {
  let video: OfflineVideo
  let format: OfflineExportFormat
  @Environment(\.dismiss) private var dismiss
  @State private var progress = 0.0
  @State private var output: URL?
  @State private var issue: String?
  @State private var note: String?
  @State private var moving = false
  @State private var saving = false
  var body: some View {
    PiliNavigationStack {
      VStack(spacing: 20) {
        Image(systemName: output == nil ? "shippingbox" : "checkmark.circle.fill")
          .font(.system(size: 44)).foregroundStyle(output == nil ? Color.secondary : Color.green)
          .contentTransition(.symbolEffect(.replace))
        Text(video.title).font(.headline).multilineTextAlignment(.center).lineLimit(2)
        if let issue {
          Text(issue).font(.subheadline).foregroundStyle(.red).multilineTextAlignment(.center)
        } else if let output {
          VStack(spacing: 10) {
            Button { Task { await saveToPhotos(output) } } label: {
              Label("存到相册", systemImage: "photo.on.rectangle").frame(maxWidth: .infinity)
            }.piliGlassButton(prominent: true).disabled(saving)
            Button { moving = true } label: {
              Label("存到「文件」", systemImage: "folder").frame(maxWidth: .infinity)
            }.piliGlassButton()
            ShareLink(item: output) {
              Label("分享", systemImage: "square.and.arrow.up").frame(maxWidth: .infinity)
            }.piliGlassButton()
          }
          if let note { Text(note).font(.footnote).foregroundStyle(.secondary) }
        } else {
          ProgressView(value: progress)
          Text("正在无损导出为 \(format.rawValue.uppercased())… \(Int((progress * 100).rounded()))%")
            .font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
          Text("只更换封装，不重新编码，画质和原缓存一致。").font(.footnote).foregroundStyle(.tertiary)
        }
      }
      .padding(24)
      .frame(maxHeight: .infinity, alignment: .top)
      .navigationTitle("无损导出").navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button(output == nil && issue == nil ? "取消" : "完成") { dismiss() }
        }
      }
    }
    .presentationDetents([.medium])
    .interactiveDismissDisabled(output == nil && issue == nil)
    // Cancelling the task (closing the sheet) stops the export and removes its output.
    .task {
      do {
        output = try await Downloads.shared.export(video, format: format) { progress = $0 }
      } catch is CancellationError {
      } catch {
        issue = error.localizedDescription
      }
    }
    .fileMover(isPresented: $moving, file: output) { result in
      switch result {
      case .success: note = "已存到「文件」"; output = nil; dismiss()
      case .failure(let error): note = error.localizedDescription
      }
    }
    .onDisappear { if let output { try? FileManager.default.removeItem(at: output) } }
  }
  private func saveToPhotos(_ url: URL) async {
    saving = true
    defer { saving = false }
    let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
    guard status == .authorized || status == .limited else { note = "没有相册写入权限，可在系统设置里打开"; return }
    do {
      try await PHPhotoLibrary.shared().performChanges {
        PHAssetCreationRequest.forAsset().addResource(with: .video, fileURL: url, options: nil)
      }
      note = "已存到相册"
    } catch { note = error.localizedDescription }
  }
}

/// 「已下载 / 总大小 · 速度」 under a transfer's progress (1.0.78); paused, without the speed.
struct OfflineTransferLine: View {
  let video: OfflineVideo
  var paused = false
  var body: some View {
    if let d = Downloads.shared.progress.details[video.id] {
      let size = ByteCountFormatter.string(fromByteCount: d.downloaded, countStyle: .file)
        + (d.total.map { " / " + ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "")
      let speed = !paused && d.bytesPerSecond > 0
        ? " · " + ByteCountFormatter.string(fromByteCount: Int64(d.bytesPerSecond), countStyle: .file) + "/s" : ""
      Text(size + speed).font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
    }
  }
}
