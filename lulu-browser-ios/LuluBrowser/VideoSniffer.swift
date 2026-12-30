import SwiftUI
import AVKit
import Photos

struct FoundVideo: Identifiable { var id = UUID(); var url: String; var kind: String; var playing: Bool = false }

enum VideoSniffer {
    static let js = """
    (function(){
      if (window.__luluSniff) return; window.__luluSniff = true;
      const seen = new Set();
      const re = /\\.(mp4|m3u8|webm|mov|m4v|flv)(\\?|#|$)/i;
      function report(u, playing){
        try{
          if(!u || typeof u !== 'string') return;
          const abs = new URL(u, location.href).href;
          if(!re.test(abs)) return;
          const key = abs + (playing ? '|p' : '');
          if(seen.has(key)) return; seen.add(key);
          const kind = (abs.match(re)||[])[1].toLowerCase();
          window.webkit.messageHandlers.gm.postMessage({type:'video', url:abs, kind:kind, playing:!!playing});
        }catch(e){}
      }
      function scan(){
        document.querySelectorAll('video').forEach(el=>{
          const playing = !el.paused && !el.ended && el.readyState > 2;
          report(el.currentSrc || el.src, playing);
          el.querySelectorAll('source').forEach(s=>report(s.src, playing));
        });
        performance.getEntriesByType('resource').forEach(r=>report(r.name, false));
      }
      const of = window.fetch;
      window.fetch = function(...a){ try{ report(typeof a[0]==='string'?a[0]:(a[0]&&a[0].url), false); }catch(e){} return of.apply(this,a); };
      const oo = XMLHttpRequest.prototype.open;
      XMLHttpRequest.prototype.open = function(m,u,...r){ report(u, false); return oo.call(this,m,u,...r); };
      new MutationObserver(scan).observe(document.documentElement,{childList:true,subtree:true,attributes:true,attributeFilter:['src']});
      document.addEventListener('play', scan, true);
      setInterval(scan, 2000); scan();
    })();
    """
}

struct VideosSheet: View {
    @EnvironmentObject var store: Store
    @State var playing: FoundVideo?
    @State var message = ""
    @State var progress: Double = -1
    var body: some View {
        NavigationView {
            List {
                Section {
                    Toggle(isOn: $store.sniffEnabled) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("视频嗅探").font(.headline)
                            Text(store.sniffEnabled ? "已开启，正在嗅探当前页视频" : "默认关，打开才开始嗅探")
                                .font(.caption).foregroundColor(.secondary)
                        }
                    }
                    .onChange(of: store.sniffEnabled) { on in
                        if on { if let u = store.activeURL { store.load(u) } }
                        else { store.videos = [] }
                    }
                }
                if store.sniffEnabled && store.videos.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "film.stack").font(.largeTitle).foregroundColor(.orange)
                        Text("还没嗅探到视频").font(.headline)
                        Text("播放当前页视频后链接会出现在这里。下载保存相册需点按钮，不会自动下载。")
                            .font(.caption).foregroundColor(.secondary).multilineTextAlignment(.center)
                    }.frame(maxWidth: .infinity).padding(.vertical, 24)
                }
                ForEach(store.videos) { v in
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 6) {
                            Text(v.kind.uppercased()).font(.caption.bold()).foregroundColor(.white)
                                .padding(.horizontal, 8).padding(.vertical, 3)
                                .background(Theme.accent).clipShape(Capsule())
                            if v.playing {
                                Text("正在播放").font(.caption.bold()).foregroundColor(.white)
                                    .padding(.horizontal, 8).padding(.vertical, 3)
                                    .background(Color.green).clipShape(Capsule())
                            }
                            Text(v.url).font(.caption).lineLimit(2)
                        }
                        HStack(spacing: 14) {
                            Button { playing = v } label: { Label("播放", systemImage: "play.circle.fill") }
                            Button { UIPasteboard.general.string = v.url; message = "链接已复制" } label: { Label("复制", systemImage: "doc.on.doc") }
                            Button { Task { await downloadToAlbum(v) } } label: { Label("下载到相册", systemImage: "arrow.down.circle.fill") }
                        }.font(.subheadline.bold())
                    }.padding(.vertical, 4)
                }
                if progress >= 0 {
                    VStack(alignment: .leading, spacing: 6) {
                        ProgressView(value: progress).tint(.orange)
                        Text("下载中 \(Int(progress * 100))%").font(.caption).foregroundColor(.secondary)
                    }
                }
                if !message.isEmpty { Text(message).font(.caption).foregroundColor(.orange) }
            }
            .navigationTitle("视频嗅探（\(store.videos.count)）")
            .toolbar { Button("清空") { store.videos = [] } }
            .sheet(item: $playing) { v in
                if let u = URL(string: v.url) { PlayerSheet(url: u) }
            }
        }
    }
    func downloadToAlbum(_ v: FoundVideo) async {
        guard let u = URL(string: v.url) else { return }
        if v.kind == "m3u8" {
            message = "这是 m3u8 流媒体，暂不能直接存相册，可复制链接用下载工具合并，或先播放观看。"
            return
        }
        message = "下载中…"; progress = 0
        do {
            let tmp = try await Downloader.shared.download(u) { p in
                Task { @MainActor in progress = p }
            }
            let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            var name = u.lastPathComponent
            if name.isEmpty || !name.contains(".") { name = "lulu-video.\(v.kind)" }
            let dest = docs.appendingPathComponent(name)
            try? FileManager.default.removeItem(at: dest)
            try FileManager.default.moveItem(at: tmp, to: dest)
            let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
            guard status == .authorized || status == .limited else {
                message = "相册权限没开，视频已保存到文件：\(name)"; progress = -1; return
            }
            try await PHPhotoLibrary.shared().performChanges {
                PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: dest)
            }
            message = "已保存到相册 ✅"
        } catch {
            message = "保存失败：\(error.localizedDescription)"
        }
        progress = -1
    }
}

final class Downloader: NSObject, URLSessionDownloadDelegate {
    static let shared = Downloader()
    private var cont: CheckedContinuation<URL, Error>?
    private var onProgress: ((Double) -> Void)?
    func download(_ url: URL, progress: @escaping (Double) -> Void) async throws -> URL {
        onProgress = progress
        return try await withCheckedThrowingContinuation { c in
            cont = c
            let session = URLSession(configuration: .default, delegate: self, delegateQueue: nil)
            session.downloadTask(with: url).resume()
        }
    }
    func urlSession(_ s: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData written: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite expected: Int64) {
        if expected > 0 { onProgress?(Double(totalBytesWritten) / Double(expected)) }
    }
    func urlSession(_ s: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        let dest = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        do { try FileManager.default.copyItem(at: location, to: dest); cont?.resume(returning: dest) }
        catch { cont?.resume(throwing: error) }
        cont = nil
    }
    func urlSession(_ s: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error { cont?.resume(throwing: error); cont = nil }
    }
}

struct NativePlayerView: UIViewControllerRepresentable {
    var url: URL
    var rate: Float = 1.0
    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let vc = AVPlayerViewController()
        let player = AVPlayer(url: url)
        player.allowsExternalPlayback = true
        vc.player = player
        vc.allowsPictureInPicturePlayback = true
        vc.canStartPictureInPictureAutomaticallyFromInline = true
        vc.showsPlaybackControls = true
        player.play()
        return vc
    }
    func updateUIViewController(_ vc: AVPlayerViewController, context: Context) { vc.player?.rate = rate }
}

struct PlayerSheet: View {
    var url: URL
    @State var rate: Float = 1.0
    var body: some View {
        VStack(spacing: 0) {
            NativePlayerView(url: url, rate: rate).ignoresSafeArea(edges: .top)
            HStack(spacing: 10) {
                Text("倍速").font(.caption).foregroundColor(.secondary)
                ForEach([Float(0.5), 1.0, 1.25, 1.5, 2.0], id: \.self) { r in
                    Button("\(r == 1.0 ? "1" : String(format: "%g", r))x") { rate = r }
                        .font(.caption.bold())
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .background(rate == r ? Theme.accent : Color(.secondarySystemBackground))
                        .foregroundColor(rate == r ? .white : .primary)
                        .clipShape(Capsule())
                }
                Spacer()
                Label("画中画 / AirPlay 在播放器控件里", systemImage: "pip.enter")
                    .font(.caption2).foregroundColor(.secondary)
            }.padding(12)
        }
    }
}
