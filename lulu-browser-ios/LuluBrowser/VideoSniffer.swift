import SwiftUI
import AVKit
import Photos
import CommonCrypto

struct FoundVideo: Identifiable { var id = UUID(); var url: String; var kind: String; var playing: Bool = false }

enum VideoSniffer {
    static let js = """
    (function(){
      if (window.__luluSniff) return; window.__luluSniff = true;
      const seen = new Set();
      const re = /\\.(mp4|m3u8|ts|webm|mov|m4v|flv)(\\?|#|$)/i;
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
    @State var progressLabel = ""
    @State var dlTask: Task<Void, Never>?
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
Button { dlTask = Task { await downloadToAlbum(v) } } label: { Label("下载到相册", systemImage: "arrow.down.circle.fill") }
                                .disabled(progress >= 0)
                        }.font(.subheadline.bold())
                    }.padding(.vertical, 4)
                }
                if progress >= 0 {
                    VStack(alignment: .leading, spacing: 6) {
ProgressView(value: progress).tint(.orange)
                        HStack {
                            Text(progressLabel.isEmpty ? "下载中 \(Int(progress * 100))%" : progressLabel)
                                .font(.caption).foregroundColor(.secondary)
                            Spacer()
                            Button("取消") { dlTask?.cancel() }.font(.caption.bold())
                        }
                    }
                }
                if !message.isEmpty {
                    Text(message).font(.caption).foregroundColor(.orange)
                        .transition(.opacity.combined(with: .offset(y: -4)))
                }
            }
            .navigationTitle("视频嗅探（\(store.videos.count)）")
            .animation(.orangeSpring, value: store.sniffEnabled)
            .animation(.orangeSpring, value: store.videos.map(\.id))
            .animation(.orangeSpring, value: progress >= 0)
            .animation(.orangeSpring, value: message)
            .toolbar { Button("清空") { store.videos = [] } }
            .sheet(item: $playing) { v in
                if let u = URL(string: v.url) {
                    PlayerSheet(url: u).softAppear().presentationDragIndicator(.visible)
                }
            }
        }
    }
    @MainActor func downloadToAlbum(_ v: FoundVideo) async {
        guard let u = URL(string: v.url) else { return }
        message = "下载中…"; progress = 0; progressLabel = ""
        do {
            var dest: URL
            var note = ""
            var albumEligible = true
            if v.kind == "m3u8" {
                let progressB = $progress, labelB = $progressLabel
                let r = try await HLSDownloader.download(u, referer: store.activeURL?.absoluteString) { p, label in
                    progressB.wrappedValue = p; labelB.wrappedValue = label
                }
                dest = r.url; note = r.note
            } else {
                let progressB = $progress
                let tmp = try await Downloader.shared.download(u) { p in
                    progressB.wrappedValue = p
                }
                let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
                var name = u.lastPathComponent
                if name.isEmpty || !name.contains(".") { name = "lulu-video.\(v.kind)" }
                dest = docs.appendingPathComponent(name)
                try? FileManager.default.removeItem(at: dest)
                try FileManager.default.moveItem(at: tmp, to: dest)
                // 直链 ts（或伪装成 mp4 的 ts）先转 mp4 再存相册，失败明示原因
                if v.kind == "ts" || TSRemuxer.isTSFile(dest) {
                    progressLabel = "ts 转 mp4 中…"
                    let mp4 = docs.appendingPathComponent(
                        dest.deletingPathExtension().lastPathComponent + "-converted.mp4")
                    let progressB = $progress, labelB = $progressLabel
                    let (ok, why) = await TSRemuxer.convert(inputs: [dest], to: mp4) { p, label in
                        progressB.wrappedValue = p; labelB.wrappedValue = label
                    }
                    if ok {
                        try? FileManager.default.removeItem(at: dest)
                        dest = mp4
                        note += "（ts 已转 mp4）" + why
                    } else {
                        albumEligible = false
                        note += "（ts 转 mp4 失败：\(why)，已保存 ts 到文件）"
                    }
                }
            }
            if dest.pathExtension.lowercased() == "ts" { albumEligible = false }
            guard albumEligible else {
                message = "已保存到文件：\(dest.lastPathComponent)" + note
                progress = -1; progressLabel = ""; return
            }
            progressLabel = "保存到相册…"
            let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
            guard status == .authorized || status == .limited else {
                message = "相册权限没开，视频已保存到文件：\(dest.lastPathComponent)" + note; progress = -1; return
            }
            do {
                try await PHPhotoLibrary.shared().performChanges {
                    PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: dest)
                }
                message = "已保存到相册 ✅" + note
            } catch {
                // 相册拒绝时明示原因，文件留在文件里
                message = "存相册失败：\(error.localizedDescription)，已保存到文件：\(dest.lastPathComponent)" + note
            }
        } catch is CancellationError {
            message = "已取消下载"
        } catch {
            message = "下载失败：\(error.localizedDescription)"
        }
        progress = -1; progressLabel = ""
    }
}

final class Downloader: NSObject, URLSessionDownloadDelegate {
    static let shared = Downloader()
    private var cont: CheckedContinuation<URL, Error>?
    private var onProgress: (@MainActor (Double) -> Void)?
    func download(_ url: URL, progress: @escaping @MainActor (Double) -> Void) async throws -> URL {
        onProgress = progress
        return try await withCheckedThrowingContinuation { c in
            cont = c
            let session = URLSession(configuration: .default, delegate: self, delegateQueue: nil)
            session.downloadTask(with: url).resume()
        }
    }
    func urlSession(_ s: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData written: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite expected: Int64) {
        if expected > 0 { let cb = onProgress, v = Double(totalBytesWritten) / Double(expected); Task { @MainActor in cb?(v) } }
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
                    Button("\(r == 1.0 ? "1" : String(format: "%g", r))x") { withAnimation(.orangeSpring) { rate = r } }
                        .font(.caption.bold())
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .background(rate == r ? Theme.accent : Color(.secondarySystemBackground))
                        .scaleEffect(rate == r ? 1.08 : 1)
                        .animation(.orangePress, value: rate)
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

// m3u8 下载：解析主/媒体播放列表，逐段下载分片合并。
// 支持 AES-128 加密分片（IV 显式或按 media sequence 推导）、EXT-X-MAP 初始化段（fMP4）、
// EXT-X-BYTERANGE、独立音频轨（下载后混流）。SAMPLE-AES/FairPlay 无法解密，明示报错。
enum HLSDownloader {
    struct Result { var url: URL; var note: String }
    enum HLSError: LocalizedError {
        case badPlaylist(String), http(Int), unsupported(String)
        var errorDescription: String? {
            switch self {
            case .badPlaylist(let m): return "播放列表解析失败：\(m)"
            case .http(let c): return "服务器返回 HTTP \(c)"
            case .unsupported(let m): return m
            }
        }
    }
    private struct Seg { var url: URL; var range: (Int64, Int64)?; var keyURL: URL?; var iv: Data?; var seq: Int }
    private struct Media { var segs: [Seg]; var initSeg: Seg?; var isFMP4: Bool; var live: Bool }

    static func download(_ url: URL, referer: String?,
                         progress: @escaping @MainActor (Double, String) -> Void) async throws -> Result {
        await progress(0.01, "解析播放列表…")
        let (mediaURL, audioURL) = try await resolveMaster(url, referer: referer)
        let media = try await parseMedia(mediaURL, referer: referer)
        guard !media.segs.isEmpty else { throw HLSError.badPlaylist("没有分片") }
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let stamp = Int(Date().timeIntervalSince1970)
        let rawExt = media.isFMP4 ? "mp4" : "ts"
        let raw = docs.appendingPathComponent("lulu-hls-\(stamp).\(rawExt)")
        try await downloadMedia(media, referer: referer, to: raw) { p, label in
            progress(p * 0.85, label)
        }
        var note = media.live ? "（直播流，只下了当前已有分片）" : ""
        // 独立音频轨：下音频分片后混流成 mp4
        if let audioURL {
            await progress(0.87, "下载音频轨…")
            if let audioMedia = try? await parseMedia(audioURL, referer: referer), !audioMedia.segs.isEmpty {
                let audioRaw = docs.appendingPathComponent("lulu-hls-\(stamp)-audio.\(audioMedia.isFMP4 ? "m4a" : "ts")")
                if (try? await downloadMedia(audioMedia, referer: referer, to: audioRaw) { _, _ in }) != nil {
                    await progress(0.93, "ts 转 mp4 中…")
                    let muxed = docs.appendingPathComponent("lulu-hls-\(stamp)-mux.mp4")
                    // 音视频都是 ts：手动 remux 合并转 mp4（系统转封装转不动 ts）
                    if rawExt == "ts" && !audioMedia.isFMP4 {
                        let (ok, why) = await TSRemuxer.convert(inputs: [raw, audioRaw], to: muxed) { p, label in
                            progress(0.93 + p * 0.06, label)
                        }
                        if ok {
                            try? FileManager.default.removeItem(at: raw)
                            try? FileManager.default.removeItem(at: audioRaw)
                            await progress(1, "完成")
                            return Result(url: muxed, note: note + "（ts 已转 mp4）" + why)
                        }
                        note += "（音视频 ts 转 mp4 失败：\(why)）"
                    }
                    let (mok, mwhy) = await mux(video: raw, audio: audioRaw, to: muxed)
                    if mok {
                        try? FileManager.default.removeItem(at: raw)
                        try? FileManager.default.removeItem(at: audioRaw)
                        await progress(1, "完成")
                        return Result(url: muxed, note: note)
                    }
                    note += "（音频混流失败：\(mwhy)，只保存了视频轨）"
                }
            }
        }
        // ts 手动 remux 转 mp4 存相册（系统转封装转不动 ts）；失败明示原因并保留 ts 存文件
        if rawExt == "ts" {
            await progress(0.95, "ts 转 mp4 中…")
            let mp4 = docs.appendingPathComponent("lulu-hls-\(stamp)-final.mp4")
            let (ok, why) = await TSRemuxer.convert(inputs: [raw], to: mp4) { p, label in
                progress(0.95 + p * 0.04, label)
            }
            if ok {
                try? FileManager.default.removeItem(at: raw)
                await progress(1, "完成")
                return Result(url: mp4, note: note + "（ts 已转 mp4）" + why)
            }
            let (eok, ewhy) = await exportMP4(asset: AVURLAsset(url: raw), to: mp4)
            if eok {
                try? FileManager.default.removeItem(at: raw)
                await progress(1, "完成")
                return Result(url: mp4, note: note + "（ts 已转 mp4）")
            }
            note += "（ts 转 mp4 失败：\(why)；系统转封装也失败：\(ewhy)，已保存 ts 到文件）"
        } else if media.isFMP4 {
            await progress(0.95, "转封装 mp4…")
            let mp4 = docs.appendingPathComponent("lulu-hls-\(stamp)-final.mp4")
            let (eok, ewhy) = await exportMP4(asset: AVURLAsset(url: raw), to: mp4)
            if eok {
                try? FileManager.default.removeItem(at: raw)
                await progress(1, "完成")
                return Result(url: mp4, note: note)
            }
            note += "（转 mp4 失败：\(ewhy)，已保存原文件）"
        }
        await progress(1, "完成")
        return Result(url: raw, note: note)
    }

    private static func fetch(_ url: URL, referer: String?, range: (Int64, Int64)? = nil) async throws -> Data {
        var req = URLRequest(url: url)
        req.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1",
                     forHTTPHeaderField: "User-Agent")
        if let referer, !referer.isEmpty { req.setValue(referer, forHTTPHeaderField: "Referer") }
        if let range { req.setValue("bytes=\(range.0)-\(range.0 + range.1 - 1)", forHTTPHeaderField: "Range") }
        req.timeoutInterval = 60
        let (data, resp) = try await URLSession.shared.data(for: req)
        if let http = resp as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw HLSError.http(http.statusCode)
        }
        return data
    }
    private static func attrs(_ line: String) -> [String: String] {
        var out: [String: String] = [:]
        let re = try! NSRegularExpression(pattern: #"([A-Z0-9-]+)=("[^"]*"|[^,]*)"#)
        for m in re.matches(in: line, range: NSRange(line.startIndex..., in: line)) {
            guard let kr = Range(m.range(at: 1), in: line), let vr = Range(m.range(at: 2), in: line) else { continue }
            out[String(line[kr])] = String(line[vr]).trimmingCharacters(in: CharacterSet(charactersIn: "\""))
        }
        return out
    }
    private static func resolveMaster(_ url: URL, referer: String?) async throws -> (URL, URL?) {
        let text = String(data: try await fetch(url, referer: referer), encoding: .utf8) ?? ""
        guard text.contains("#EXTM3U") else { throw HLSError.badPlaylist("不是 m3u8") }
        if !text.contains("#EXT-X-STREAM-INF") { return (url, nil) }
        var best: (Int, URL, String?)?  // bandwidth, url, audio group
        var audioRenditions: [String: URL] = [:]
        let lines = text.components(separatedBy: .newlines)
        for (i, raw) in lines.enumerated() {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("#EXT-X-MEDIA:") {
                let a = attrs(line)
                if a["TYPE"] == "AUDIO", let g = a["GROUP-ID"], let uri = a["URI"],
                   let u = URL(string: uri, relativeTo: url)?.absoluteURL {
                    if audioRenditions[g] == nil || a["DEFAULT"] == "YES" { audioRenditions[g] = u }
                }
            } else if line.hasPrefix("#EXT-X-STREAM-INF:") {
                let a = attrs(line)
                let bw = Int(a["BANDWIDTH"] ?? a["AVERAGE-BANDWIDTH"] ?? "0") ?? 0
                // 下一个非空非注释行是变体地址
                for j in (i + 1)..<lines.count {
                    let v = lines[j].trimmingCharacters(in: .whitespaces)
                    if v.isEmpty || v.hasPrefix("#") { continue }
                    if let u = URL(string: v, relativeTo: url)?.absoluteURL,
                       best == nil || bw > best!.0 { best = (bw, u, a["AUDIO"]) }
                    break
                }
            }
        }
        guard let best else { throw HLSError.badPlaylist("主列表没有可用清晰度") }
        return (best.1, best.2.flatMap { audioRenditions[$0] })
    }
    private static func parseMedia(_ url: URL, referer: String?) async throws -> Media {
        let text = String(data: try await fetch(url, referer: referer), encoding: .utf8) ?? ""
        guard text.contains("#EXTM3U") else { throw HLSError.badPlaylist("不是 m3u8") }
        var segs: [Seg] = []
        var initSeg: Seg?
        var keyURL: URL?
        var keyIV: Data?
        var seq = 0
        var pendingRange: (Int64, Int64)?
        var lastRangeEnd: Int64 = 0
        var live = true
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("#EXT-X-MEDIA-SEQUENCE:") {
                seq = Int(line.dropFirst("#EXT-X-MEDIA-SEQUENCE:".count)) ?? 0
            } else if line.hasPrefix("#EXT-X-ENDLIST") {
                live = false
            } else if line.hasPrefix("#EXT-X-KEY:") {
                let a = attrs(line)
                switch a["METHOD"] ?? "NONE" {
                case "NONE": keyURL = nil; keyIV = nil
                case "AES-128":
                    guard let uri = a["URI"] else { throw HLSError.badPlaylist("加密分片缺密钥地址") }
                    keyURL = URL(string: uri, relativeTo: url)?.absoluteURL
                    keyIV = a["IV"].flatMap { hexData($0) }
                default:
                    throw HLSError.unsupported("此流是 \(a["METHOD"] ?? "未知") 加密（如 FairPlay），无法下载解密，只能在线播放")
                }
            } else if line.hasPrefix("#EXT-X-MAP:") {
                let a = attrs(line)
                if let uri = a["URI"], let u = URL(string: uri, relativeTo: url)?.absoluteURL {
                    initSeg = Seg(url: u, range: a["BYTERANGE"].flatMap { parseRange($0, lastEnd: 0) },
                                  keyURL: keyURL, iv: keyIV, seq: seq)
                }
            } else if line.hasPrefix("#EXT-X-BYTERANGE:") {
                pendingRange = parseRange(String(line.dropFirst("#EXT-X-BYTERANGE:".count)), lastEnd: lastRangeEnd)
                if let r = pendingRange { lastRangeEnd = r.0 + r.1 }
            } else if !line.isEmpty, !line.hasPrefix("#") {
                guard let u = URL(string: line, relativeTo: url)?.absoluteURL else { continue }
                segs.append(Seg(url: u, range: pendingRange, keyURL: keyURL, iv: keyIV, seq: seq))
                pendingRange = nil
                seq += 1
            }
        }
        let fmp4 = initSeg != nil || segs.first.map {
            ["m4s", "mp4", "cmfv", "cmfa"].contains($0.url.pathExtension.lowercased())
        } ?? false
        return Media(segs: segs, initSeg: initSeg, isFMP4: fmp4, live: live)
    }
    private static func parseRange(_ s: String, lastEnd: Int64) -> (Int64, Int64)? {
        let parts = s.split(separator: "@")
        guard let len = Int64(parts[0]) else { return nil }
        let off = parts.count > 1 ? (Int64(parts[1]) ?? lastEnd) : lastEnd
        return (off, len)
    }
    private static func hexData(_ s: String) -> Data? {
        var hex = s.lowercased()
        if hex.hasPrefix("0x") { hex = String(hex.dropFirst(2)) }
        if hex.count % 2 == 1 { hex = "0" + hex }
        var out = Data()
        var i = hex.startIndex
        while i < hex.endIndex {
            let j = hex.index(i, offsetBy: 2)
            guard let b = UInt8(hex[i..<j], radix: 16) else { return nil }
            out.append(b); i = j
        }
        if out.count < 16 { out = Data(repeating: 0, count: 16 - out.count) + out }
        return Data(out.suffix(16))
    }
    private static func downloadMedia(_ media: Media, referer: String?, to dest: URL,
                                      progress: @escaping @MainActor (Double, String) -> Void) async throws {
        FileManager.default.createFile(atPath: dest.path, contents: nil)
        let fh = try FileHandle(forWritingTo: dest)
        defer { try? fh.close() }
        var keyCache: [URL: Data] = [:]
        func write(_ seg: Seg) async throws {
            var data: Data?
            var lastErr: Error?
            for attempt in 0..<3 {
                do { data = try await fetch(seg.url, referer: referer, range: seg.range); break }
                catch { lastErr = error; if attempt < 2 { try await Task.sleep(nanoseconds: 600_000_000) } }
            }
            guard var chunk = data else { throw lastErr ?? HLSError.badPlaylist("分片下载失败") }
            if let keyURL = seg.keyURL {
                if keyCache[keyURL] == nil { keyCache[keyURL] = try await fetch(keyURL, referer: referer) }
                guard let key = keyCache[keyURL], key.count >= 16 else {
                    throw HLSError.unsupported("加密密钥无效，无法解密分片")
                }
                let iv = seg.iv ?? sequenceIV(seg.seq)
                guard let plain = aesDecrypt(chunk, key: Data(key.prefix(16)), iv: iv) else {
                    throw HLSError.unsupported("分片解密失败（密钥/IV 不匹配）")
                }
                chunk = plain
            }
            try fh.write(contentsOf: chunk)
        }
        if let initSeg = media.initSeg { try await write(initSeg) }
        for (i, seg) in media.segs.enumerated() {
            try Task.checkCancellation()
            try await write(seg)
            await progress(Double(i + 1) / Double(media.segs.count),
                     "下载分片 \(i + 1)/\(media.segs.count)（\(Int(Double(i + 1) / Double(media.segs.count) * 100))%）")
        }
    }
    private static func sequenceIV(_ seq: Int) -> Data {
        var iv = Data(repeating: 0, count: 16)
        var v = UInt64(seq)
        for i in stride(from: 15, through: 8, by: -1) { iv[i] = UInt8(v & 0xff); v >>= 8 }
        return iv
    }
    private static func aesDecrypt(_ data: Data, key: Data, iv: Data) -> Data? {
        for options in [CCOptions(kCCOptionPKCS7Padding), CCOptions(0)] {
            var out = Data(count: data.count + kCCBlockSizeAES128)
            let inCount = data.count, outCount = out.count
            let movedPtr = UnsafeMutablePointer<Int>.allocate(capacity: 1)
            movedPtr.initialize(to: 0)
            defer { movedPtr.deinitialize(count: 1); movedPtr.deallocate() }
            let status = out.withUnsafeMutableBytes { outBuf in
                data.withUnsafeBytes { inBuf in
                    key.withUnsafeBytes { keyBuf in
                        iv.withUnsafeBytes { ivBuf in
                            CCCrypt(CCOperation(kCCDecrypt), CCAlgorithm(kCCAlgorithmAES), options,
                                    keyBuf.baseAddress, kCCKeySizeAES128, ivBuf.baseAddress,
                                    inBuf.baseAddress, inCount,
                                    outBuf.baseAddress, outCount, movedPtr)
                        }
                    }
                }
            }
            let moved = movedPtr.pointee
            if status == kCCSuccess, moved > 0 { return Data(out.prefix(moved)) }
        }
        return nil
    }
    // 返回 (是否成功, 失败原因)，依次试转封装/最高画质/中等画质
    private static func exportMP4(asset: AVAsset, to dest: URL) async -> (Bool, String) {
        var lastError = "系统不支持导出 mp4"
        for preset in [AVAssetExportPresetPassthrough, AVAssetExportPresetHighestQuality,
                       AVAssetExportPresetMediumQuality] {
            guard let session = AVAssetExportSession(asset: asset, presetName: preset),
                  session.supportedFileTypes.contains(.mp4) else { continue }
            try? FileManager.default.removeItem(at: dest)
            session.outputURL = dest
            session.outputFileType = .mp4
            session.shouldOptimizeForNetworkUse = true
            nonisolated(unsafe) let s = session
            let ok: Bool = await withCheckedContinuation { cont in
                s.exportAsynchronously { cont.resume(returning: s.status == .completed) }
            }
            let size = (try? FileManager.default.attributesOfItem(atPath: dest.path))?[.size] as? NSNumber
            if ok && (size?.int64Value ?? 0) > 0 { return (true, "") }
            lastError = session.error?.localizedDescription ?? "导出状态 \(session.status.rawValue)"
            try? FileManager.default.removeItem(at: dest)
        }
        return (false, lastError)
    }
    private static func mux(video: URL, audio: URL, to dest: URL) async -> (Bool, String) {
        let comp = AVMutableComposition()
        let vAsset = AVURLAsset(url: video)
        let aAsset = AVURLAsset(url: audio)
        guard let vTrack = try? await vAsset.loadTracks(withMediaType: .video).first,
              let aTrack = try? await aAsset.loadTracks(withMediaType: .audio).first,
              let cv = comp.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid),
              let ca = comp.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
        else { return (false, "系统读不到音视频轨") }
        guard let vDur = try? await vAsset.load(.duration), let aDur = try? await aAsset.load(.duration) else { return (false, "系统读不到时长") }
        let duration = CMTimeMinimum(vDur, aDur)
        do {
            try cv.insertTimeRange(CMTimeRange(start: .zero, duration: duration), of: vTrack, at: .zero)
            try ca.insertTimeRange(CMTimeRange(start: .zero, duration: duration), of: aTrack, at: .zero)
        } catch { return (false, error.localizedDescription) }
        return await exportMP4(asset: comp, to: dest)
    }
}


// MARK: - ts 转 mp4（手动 remux，不重编码）
// iOS 系统 AVAssetExportSession 转封装 MPEG-TS 基本必失败，所以自己解析
// PAT/PMT/PES，抽 H.264/H.265 + AAC ADTS 样本，写标准 MP4（ftyp/moov/mdat，
// avcC/hvcC/esds、stts/ctts/stss/stsz/stsc/co64），转好存相册。
// 样本先流式写临时文件，只记时间戳/大小/偏移，长视频不爆内存。
// 逻辑已用本地原型对 ffmpeg 生成的 H.264/HEVC ts 实测：转出 mp4 可解码播放。
enum TSRemuxer {
    static func isTSFile(_ url: URL) -> Bool {
        guard let h = try? FileHandle(forReadingFrom: url),
              let d = (try? h.read(upToCount: 188 * 3)) ?? nil, d.count >= 188 * 2 + 1 else { return false }
        let b = [UInt8](d)
        return b[0] == 0x47 && b[188] == 0x47
    }
    // 返回 (是否成功, 成功时附注/失败时原因)，失败绝不静默
    static func convert(inputs: [URL], to dest: URL,
                        progress: @escaping @MainActor (Double, String) -> Void) async -> (Bool, String) {
        let job = TSRemuxJob(inputs: inputs, dest: dest, progress: progress)
        do {
            let note = try await job.run()
            // 校验转出的 mp4 真有视频轨，避免把坏文件存进相册
            let asset = AVURLAsset(url: dest)
            let tracks = try? await asset.loadTracks(withMediaType: .video)
            guard let tracks, !tracks.isEmpty else {
                try? FileManager.default.removeItem(at: dest)
                return (false, "转出的 mp4 校验失败（无视频轨）")
            }
            return (true, note)
        } catch {
            try? FileManager.default.removeItem(at: dest)
            return (false, error.localizedDescription)
        }
    }
}

private struct TSRemuxError: LocalizedError {
    var msg: String
    var errorDescription: String? { msg }
    init(_ m: String) { msg = m }
}

private struct TSSample { var dts: Int64; var pts: Int64; var offset: Int64; var size: Int; var key: Bool }

private final class TSTrack {
    var kind: String          // video / audio
    var codec: String         // h264 / hevc / aac
    var samples: [TSSample] = []
    var sps: [UInt8]?; var pps: [UInt8]?; var vps: [UInt8]?
    var asc: [UInt8]?; var sampleRate = 0; var channels = 0
    var width = 0; var height = 0
    var lastDTS: Int64?; var tsOffset: Int64 = 0; var lastDur: Int64
    init(kind: String, codec: String) {
        self.kind = kind; self.codec = codec
        self.lastDur = kind == "video" ? 3000 : 2048
    }
}

private struct BitReader {
    var bytes: [UInt8]; var pos = 0
    mutating func bit() -> Int {
        guard pos / 8 < bytes.count else { pos += 1; return 0 }
        let v = Int((bytes[pos / 8] >> UInt8(7 - pos % 8)) & 1); pos += 1; return v
    }
    mutating func bits(_ n: Int) -> Int {
        var v = 0; for _ in 0..<n { v = (v << 1) | bit() }; return v
    }
    mutating func bits64(_ n: Int) -> UInt64 {
        var v: UInt64 = 0; for _ in 0..<n { v = (v << 1) | UInt64(bit()) }; return v
    }
    mutating func ue() -> Int {
        var z = 0
        while bit() == 0 { z += 1; if z > 31 { return 0 } }
        return (1 << z) - 1 + bits(z)
    }
    mutating func se() -> Int {
        let v = ue(); return v % 2 == 1 ? (v + 1) / 2 : -v / 2
    }
}

private func rbsp(_ nal: [UInt8]) -> [UInt8] {
    var out: [UInt8] = []; var i = 0
    while i < nal.count {
        if i + 2 < nal.count && nal[i] == 0 && nal[i + 1] == 0 && nal[i + 2] == 3 {
            out.append(0); out.append(0); i += 3
        } else { out.append(nal[i]); i += 1 }
    }
    return out
}

private final class TSRemuxJob {
    let inputs: [URL]; let dest: URL
    let progress: @MainActor (Double, String) -> Void
    var video: TSTrack?; var audio: TSTrack?
    var unsupportedAudio = ""
    var tempURL: URL; var tempHandle: FileHandle?; var tempOffset: Int64 = 0
    var totalBytes: Int64 = 1; var processedBytes: Int64 = 0; var lastProgressAt: Int64 = 0
    // 每文件重置的解析状态
    var streamTypes: [Int: Int] = [:]; var pmtPID: Int?
    final class PESBuf {
        var pts: Int64?; var dts: Int64?; var streamType: Int; var data: [UInt8]
        init(pts: Int64?, dts: Int64?, streamType: Int, data: [UInt8]) {
            self.pts = pts; self.dts = dts; self.streamType = streamType; self.data = data
        }
    }
    var pes: [Int: PESBuf] = [:]

    init(inputs: [URL], dest: URL, progress: @escaping @MainActor (Double, String) -> Void) {
        self.inputs = inputs; self.dest = dest; self.progress = progress
        self.tempURL = dest.appendingPathExtension("mdat.tmp")
    }

    func run() async throws -> String {
        for u in inputs {
            if let size = (try? FileManager.default.attributesOfItem(atPath: u.path))?[.size] as? NSNumber {
                totalBytes += size.int64Value
            }
        }
        try? FileManager.default.removeItem(at: tempURL)
        FileManager.default.createFile(atPath: tempURL.path, contents: nil)
        tempHandle = try FileHandle(forWritingTo: tempURL)
        defer {
            try? tempHandle?.close()
            try? FileManager.default.removeItem(at: tempURL)
        }
        for u in inputs { try await parseFile(u) }
        try? tempHandle?.close(); tempHandle = nil
        return try finalize()
    }

    // MARK: 解析 ts
    func parseFile(_ url: URL) async throws {
        streamTypes = [:]; pmtPID = nil; pes = [:]
        let fh = try FileHandle(forReadingFrom: url)
        defer { try? fh.close() }
        var buf: [UInt8] = []
        var bufStart = 0
        var stride = 188; var headerSkip = 0; var detected = false
        while true {
            let chunk = try fh.read(upToCount: 188 * 4096) ?? Data()
            if chunk.isEmpty { break }
            buf.append(contentsOf: chunk)
            if !detected {
                // 探测包长：188 普通 / 192 M2TS（4 字节头）/ 204（16 字节 FEC 尾）
                var best = (188, 0, -1)
                for (s, skip) in [(188, 0), (192, 4), (204, 0)] {
                    var count = 0; var i = skip
                    while i < buf.count { if buf[i] == 0x47 { count += 1 }; i += s }
                    if count > best.2 { best = (s, skip, count) }
                }
                stride = best.0; headerSkip = best.1; detected = true
                if best.2 < 2 { throw TSRemuxError("不是 ts 文件（找不到同步字节）") }
            }
            while buf.count - bufStart >= stride {
                try processPacket(buf, start: bufStart + headerSkip)
                bufStart += stride; processedBytes += Int64(stride)
                if processedBytes - lastProgressAt >= 2 * 1024 * 1024 {
                    lastProgressAt = processedBytes
                    let p = min(0.99, Double(processedBytes) / Double(totalBytes))
                    await progress(p, "ts 转 mp4 中… \(Int(p * 100))%")
                }
            }
            if bufStart > 1024 * 1024 { buf.removeFirst(bufStart); bufStart = 0 }
        }
        for pid in Array(pes.keys) { try flush(pid) }
    }

    func processPacket(_ buf: [UInt8], start: Int) throws {
        guard start + 188 <= buf.count, buf[start] == 0x47 else { return }
        let pusi = (buf[start + 1] >> 6) & 1 == 1
        let pid = (Int(buf[start + 1] & 0x1F) << 8) | Int(buf[start + 2])
        let afc = (buf[start + 3] >> 4) & 3
        var pos = start + 4
        if afc == 2 || afc == 3 { pos += 1 + Int(buf[start + 4]) }
        if afc == 0 || afc == 2 || pos >= start + 188 || pid == 0x1FFF { return }
        let payload = Array(buf[pos..<(start + 188)])
        if pid == 0 { parsePAT(payload, pusi: pusi); return }
        if pid == pmtPID { parsePMT(payload, pusi: pusi); return }
        guard let st = streamTypes[pid] else { return }
        if pusi {
            try flush(pid)
            guard payload.count >= 9, payload[0] == 0, payload[1] == 0, payload[2] == 1 else { return }
            let sid = payload[3]
            var pts: Int64?; var dts: Int64?; var hdrLen = 6
            if ![0xBC, 0xBE, 0xBF, 0xF0, 0xF1, 0xFF, 0xF2, 0xF8].contains(sid) {
                let ptsdts = (payload[7] >> 6) & 3
                func ts33(_ o: Int) -> Int64 {
                    (Int64((payload[o] >> 1) & 7) << 30) | (Int64(payload[o + 1]) << 22)
                        | (Int64((payload[o + 2] >> 1) & 0x7F) << 15) | (Int64(payload[o + 3]) << 7)
                        | Int64((payload[o + 4] >> 1) & 0x7F)
                }
                if (ptsdts == 2 || ptsdts == 3) && payload.count >= 14 { pts = ts33(9) }
                if ptsdts == 3 && payload.count >= 19 { dts = ts33(14) }
                hdrLen = 9 + Int(payload[8])
            }
            guard hdrLen <= payload.count else { return }
            pes[pid] = PESBuf(pts: pts, dts: dts, streamType: st, data: Array(payload[hdrLen...]))
        } else if pes[pid] != nil {
            pes[pid]?.data.append(contentsOf: payload)
        }
    }

    func section(_ payload: [UInt8], pusi: Bool) -> [UInt8]? {
        guard pusi, !payload.isEmpty else { return nil }
        let start = 1 + Int(payload[0])
        guard start + 3 <= payload.count else { return nil }
        let secLen = (Int(payload[start + 1] & 0x0F) << 8) | Int(payload[start + 2])
        let end = min(payload.count, start + 3 + secLen)
        guard end > start + 8 else { return nil }
        return Array(payload[start..<end])
    }
    func parsePAT(_ payload: [UInt8], pusi: Bool) {
        guard let p = section(payload, pusi: pusi) else { return }
        var j = 8
        while j + 4 <= p.count - 4 {
            let prog = (Int(p[j]) << 8) | Int(p[j + 1])
            let ppid = (Int(p[j + 2] & 0x1F) << 8) | Int(p[j + 3])
            if prog != 0 { pmtPID = ppid }
            j += 4
        }
    }
    func parsePMT(_ payload: [UInt8], pusi: Bool) {
        guard let p = section(payload, pusi: pusi), p.count >= 12 else { return }
        let progInfoLen = (Int(p[10] & 0x0F) << 8) | Int(p[11])
        var j = 12 + progInfoLen
        while j + 5 <= p.count - 4 {
            let st = Int(p[j])
            let epid = (Int(p[j + 1] & 0x1F) << 8) | Int(p[j + 2])
            let esLen = (Int(p[j + 3] & 0x0F) << 8) | Int(p[j + 4])
            streamTypes[epid] = st
            switch st {
            case 0x1B: if video == nil { video = TSTrack(kind: "video", codec: "h264") }
            case 0x24: if video == nil { video = TSTrack(kind: "video", codec: "hevc") }
            case 0x0F: if audio == nil { audio = TSTrack(kind: "audio", codec: "aac") }
            case 0x03, 0x04, 0x06, 0x11, 0x81, 0x87:
                if unsupportedAudio.isEmpty {
                    unsupportedAudio = "音频编码不支持（stream_type \(String(format: "0x%02X", st))），已去掉音频只转视频"
                }
            default: break
            }
            j += 5 + esLen
        }
    }

    func flush(_ pid: Int) throws {
        guard let p = pes.removeValue(forKey: pid) else { return }
        switch p.streamType {
        case 0x1B, 0x24: try flushVideo(p)
        case 0x0F: try flushAudio(p)
        default: break
        }
    }
    func flushVideo(_ p: PESBuf) throws {
        guard let track = video else { return }
        let payload = p.data
        var starts: [(Int, Int)] = []
        var i = 0
        while i + 3 <= payload.count {
            if payload[i] == 0 && payload[i + 1] == 0 && payload[i + 2] == 1 {
                starts.append((i, 3)); i += 3
            } else if i + 4 <= payload.count && payload[i] == 0 && payload[i + 1] == 0
                        && payload[i + 2] == 0 && payload[i + 3] == 1 {
                starts.append((i, 4)); i += 4
            } else { i += 1 }
        }
        var out: [UInt8] = []; var key = false
        for (idx, s) in starts.enumerated() {
            let end = idx + 1 < starts.count ? starts[idx + 1].0 : payload.count
            var nal = Array(payload[(s.0 + s.1)..<end])
            while nal.count > 1 && nal.last == 0 { nal.removeLast() }
            guard !nal.isEmpty else { continue }
            if p.streamType == 0x24 {
                switch (nal[0] >> 1) & 0x3F {
                case 32: track.vps = nal; continue
                case 33: track.sps = nal; continue
                case 34: track.pps = nal; continue
                case 35: continue
                case 19, 20: key = true
                default: break
                }
            } else {
                switch nal[0] & 0x1F {
                case 7: track.sps = nal; continue
                case 8: track.pps = nal; continue
                case 9: continue
                case 5: key = true
                default: break
                }
            }
            out.append(contentsOf: be32(UInt32(nal.count)))
            out.append(contentsOf: nal)
        }
        if !out.isEmpty { try addSample(track, rawDTS: p.dts, rawPTS: p.pts, data: out, key: key) }
    }
    func flushAudio(_ p: PESBuf) throws {
        guard let track = audio else { return }
        let payload = p.data
        let rates = [96000, 88200, 64000, 48000, 44100, 32000, 24000, 22050, 16000, 12000, 11025, 8000, 7350]
        var i = 0; var idx: Int64 = 0
        while i + 7 <= payload.count {
            guard payload[i] == 0xFF && (payload[i + 1] & 0xF0) == 0xF0 else { break }
            let profile = Int(payload[i + 2] >> 6) + 1
            let sri = Int((payload[i + 2] >> 2) & 0x0F)
            let chn = (Int(payload[i + 2] & 1) << 2) | Int(payload[i + 3] >> 6)
            let flen = (Int(payload[i + 3] & 3) << 11) | (Int(payload[i + 4]) << 3) | Int(payload[i + 5] >> 5)
            let hdr = (payload[i + 1] & 1) == 1 ? 7 : 9
            guard sri < rates.count, flen > hdr, i + flen <= payload.count else { break }
            track.sampleRate = rates[sri]; track.channels = chn
            track.asc = [UInt8((profile << 3) | (sri >> 1)), UInt8(((sri & 1) << 7) | (chn << 3))]
            let frame = Array(payload[(i + hdr)..<(i + flen)])
            let t = p.pts.map { $0 + idx * 1024 * 90000 / Int64(rates[sri]) }
            try addSample(track, rawDTS: t, rawPTS: t, data: frame, key: true)
            i += flen; idx += 1
        }
    }
    func addSample(_ track: TSTrack, rawDTS: Int64?, rawPTS: Int64?, data: [UInt8], key: Bool) throws {
        var dts: Int64; var pts: Int64
        if let rawDTS { dts = rawDTS + track.tsOffset } else if let rawPTS { dts = rawPTS + track.tsOffset }
        else { dts = (track.lastDTS ?? 0) + track.lastDur }
        if let last = track.lastDTS {
            if dts < last - (1 << 32) {           // 33 位时间戳回绕
                track.tsOffset += 1 << 33; dts += 1 << 33
            } else if dts < last {                 // 分片时间戳重置/不连续，整体平移保持单调
                let shift = last - dts + max(track.lastDur, 1)
                track.tsOffset += shift; dts += shift
            }
            if dts > last { track.lastDur = min(dts - last, 90000 * 2) }
        }
        if let rawPTS {
            pts = rawPTS + track.tsOffset
            if pts < dts - (1 << 32) { pts += 1 << 33 }
            if pts < dts { pts = dts }
        } else { pts = dts }
        track.lastDTS = dts
        guard let fh = tempHandle else { throw TSRemuxError("临时文件写入失败") }
        try fh.write(contentsOf: Data(data))
        track.samples.append(TSSample(dts: dts, pts: pts, offset: tempOffset, size: data.count, key: key))
        tempOffset += Int64(data.count)
    }

    // MARK: 写 mp4
    func be16(_ v: UInt16) -> [UInt8] { [UInt8(v >> 8), UInt8(v & 0xFF)] }
    func be32(_ v: UInt32) -> [UInt8] { [UInt8(v >> 24), UInt8((v >> 16) & 0xFF), UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)] }
    func be64(_ v: UInt64) -> [UInt8] { be32(UInt32(v >> 32)) + be32(UInt32(v & 0xFFFF_FFFF)) }
    func box(_ type: String, _ payload: Data) -> Data {
        var d = Data(be32(UInt32(8 + payload.count))); d.append(Data(type.utf8)); d.append(payload); return d
    }
    func fullBox(_ type: String, _ version: UInt8, _ flags: UInt32, _ payload: Data) -> Data {
        var p = Data([version, UInt8((flags >> 16) & 0xFF), UInt8((flags >> 8) & 0xFF), UInt8(flags & 0xFF)])
        p.append(payload); return box(type, p)
    }
    func u32(_ v: Int64) -> UInt32 { UInt32(max(0, min(v, Int64(UInt32.max)))) }

    func finalize() throws -> String {
        guard let video, !video.samples.isEmpty else {
            throw TSRemuxError("没找到 H.264/H.265 视频轨（不是 ts 或编码不支持）")
        }
        guard let sps = video.sps, let pps = video.pps else {
            throw TSRemuxError("缺 SPS/PPS 参数集，无法转 mp4")
        }
        if video.codec == "hevc" && video.vps == nil { throw TSRemuxError("缺 VPS 参数集，无法转 mp4") }
        var tracks = [video]
        var note = ""
        if let audio, !audio.samples.isEmpty, audio.asc != nil, audio.sampleRate > 0 {
            tracks.append(audio)
        } else if !unsupportedAudio.isEmpty {
            note = "（\(unsupportedAudio)）"
        }
        // 时间轴归一：以最早 DTS 为 0，保留音视频相对偏移
        let base = tracks.compactMap { $0.samples.first?.dts }.min() ?? 0
        var durations: [[Int64]] = []
        var trackDur: [Int64] = []
        for tr in tracks {
            for i in tr.samples.indices { tr.samples[i].dts -= base; tr.samples[i].pts -= base }
            var durs: [Int64] = []
            for i in tr.samples.indices {
                if i + 1 < tr.samples.count {
                    let d = tr.samples[i + 1].dts - tr.samples[i].dts
                    durs.append(d > 0 && d <= 90000 * 2 ? d : (durs.last ?? tr.lastDur))
                } else { durs.append(durs.last ?? tr.lastDur) }
            }
            durations.append(durs)
            trackDur.append((tr.samples.last?.dts ?? 0) + (durs.last ?? 0))
        }
        let ftyp = box("ftyp", Data("isom".utf8) + Data(be32(0x200)) + Data("isomiso2avc1mp41".utf8))
        let moov0 = try makeMoov(tracks: tracks, durations: durations, trackDur: trackDur,
                                 sps: sps, pps: pps, mdatStart: 0)
        let mdatStart = Int64(ftyp.count + moov0.count + 16)
        let moov = try makeMoov(tracks: tracks, durations: durations, trackDur: trackDur,
                                sps: sps, pps: pps, mdatStart: mdatStart)
        try? FileManager.default.removeItem(at: dest)
        FileManager.default.createFile(atPath: dest.path, contents: nil)
        let out = try FileHandle(forWritingTo: dest)
        defer { try? out.close() }
        try out.write(contentsOf: ftyp)
        try out.write(contentsOf: moov)
        var mdatHeader = Data(be32(1)); mdatHeader.append(Data("mdat".utf8))
        mdatHeader.append(Data(be64(UInt64(16 + tempOffset))))
        try out.write(contentsOf: mdatHeader)
        let tmp = try FileHandle(forReadingFrom: tempURL)
        defer { try? tmp.close() }
        while let chunk = try tmp.read(upToCount: 1024 * 1024), !chunk.isEmpty {
            try out.write(contentsOf: chunk)
        }
        return note
    }

    func makeMoov(tracks: [TSTrack], durations: [[Int64]], trackDur: [Int64],
                  sps: [UInt8], pps: [UInt8], mdatStart: Int64) throws -> Data {
        func rle(_ vals: [Int64]) -> [(Int, Int64)] {
            var out: [(Int, Int64)] = []
            for v in vals {
                if out.last?.1 == v { out[out.count - 1].0 += 1 } else { out.append((1, v)) }
            }
            return out
        }
        var traks = Data()
        for (ti, tr) in tracks.enumerated() {
            let entry: Data
            if tr.kind == "video" {
                let w: Int; let h: Int; let cfg: Data; let entryType: String
                if tr.codec == "hevc" {
                    guard let info = hevcInfo(sps) else { throw TSRemuxError("H.265 SPS 解析失败") }
                    w = info.w; h = info.h; entryType = "hvc1"
                    cfg = box("hvcC", makeHvcC(vps: tr.vps ?? [], sps: sps, pps: pps, info: info))
                } else {
                    guard let dims = h264Dims(sps) else { throw TSRemuxError("H.264 SPS 解析失败") }
                    w = dims.0; h = dims.1; entryType = "avc1"
                    var avcc = Data([1, sps.count > 1 ? sps[1] : 0x64, sps.count > 2 ? sps[2] : 0,
                                     sps.count > 3 ? sps[3] : 0x1F, 0xFF, 0xE1])
                    avcc.append(Data(be16(UInt16(sps.count)))); avcc.append(Data(sps))
                    avcc.append(Data([1])); avcc.append(Data(be16(UInt16(pps.count)))); avcc.append(Data(pps))
                    cfg = box("avcC", avcc)
                }
                var e = Data(repeating: 0, count: 6); e.append(Data(be16(1)))
                e.append(Data(repeating: 0, count: 16))
                e.append(Data(be16(UInt16(min(w, 65535))))); e.append(Data(be16(UInt16(min(h, 65535)))))
                e.append(Data(be32(0x0048_0000))); e.append(Data(be32(0x0048_0000)))
                e.append(Data(repeating: 0, count: 4)); e.append(Data(be16(1)))
                e.append(Data(repeating: 0, count: 32))
                e.append(Data(be16(0x18))); e.append(Data(be16(0xFFFF)))
                e.append(cfg)
                entry = box(entryType, e)
                tr.width = w; tr.height = h
            } else {
                var esdsPayload = Data([0x03, 0x19, 0, 2, 0, 0x04, 0x11, 0x40, 0x15])
                esdsPayload.append(Data(repeating: 0, count: 12))
                esdsPayload.append(Data([0x05, 0x02])); esdsPayload.append(Data(tr.asc ?? [0x12, 0x08]))
                esdsPayload.append(Data([0x06, 0x01, 0x02]))
                var e = Data(repeating: 0, count: 6); e.append(Data(be16(1)))
                e.append(Data(repeating: 0, count: 8))
                e.append(Data(be16(UInt16(max(tr.channels, 1))))); e.append(Data(be16(16)))
                e.append(Data(be16(0))); e.append(Data(be16(0)))
                e.append(Data(be32(UInt32(tr.sampleRate) << 16)))
                e.append(fullBox("esds", 0, 0, esdsPayload))
                entry = box("mp4a", e)
            }
            let stsd = fullBox("stsd", 0, 0, Data(be32(1)) + entry)
            var sttsPayload = Data(be32(UInt32(rle(durations[ti]).count)))
            for (c, d) in rle(durations[ti]) { sttsPayload.append(Data(be32(UInt32(c)))); sttsPayload.append(Data(be32(u32(d)))) }
            let stts = fullBox("stts", 0, 0, sttsPayload)
            var ctts = Data()
            let offs = tr.samples.map { max(Int64(0), $0.pts - $0.dts) }
            if offs.contains(where: { $0 > 0 }) {
                var p = Data(be32(UInt32(rle(offs).count)))
                for (c, d) in rle(offs) { p.append(Data(be32(UInt32(c)))); p.append(Data(be32(u32(d)))) }
                ctts = fullBox("ctts", 0, 0, p)
            }
            var stss = Data()
            let keys = tr.samples.indices.filter { tr.samples[$0].key }.map { $0 + 1 }
            if tr.kind == "video" && keys.count < tr.samples.count && !keys.isEmpty {
                var p = Data(be32(UInt32(keys.count)))
                for k in keys { p.append(Data(be32(UInt32(k)))) }
                stss = fullBox("stss", 0, 0, p)
            }
            let stsc = fullBox("stsc", 0, 0, Data(be32(1) + be32(1) + be32(1) + be32(1)))
            var stszPayload = Data(be32(0) + be32(UInt32(tr.samples.count)))
            for s in tr.samples { stszPayload.append(Data(be32(UInt32(s.size)))) }
            let stsz = fullBox("stsz", 0, 0, stszPayload)
            var co64Payload = Data(be32(UInt32(tr.samples.count)))
            for s in tr.samples { co64Payload.append(Data(be64(UInt64(mdatStart + s.offset)))) }
            let co64 = fullBox("co64", 0, 0, co64Payload)
            let stbl = box("stbl", stsd + stts + ctts + stss + stsc + stsz + co64)
            let mediaHeader = tr.kind == "video"
                ? fullBox("vmhd", 0, 1, Data(be16(0) + be16(0) + be16(0) + be16(0)))
                : fullBox("smhd", 0, 0, Data(be16(0) + be16(0)))
            let dinf = box("dinf", fullBox("dref", 0, 0, Data(be32(1)) + fullBox("url ", 0, 1, Data())))
            let minf = box("minf", mediaHeader + dinf + stbl)
            var mdhdPayload = Data(be32(0) + be32(0) + be32(90000) + be32(u32(trackDur[ti])))
            mdhdPayload.append(Data(be16(0x55C4))); mdhdPayload.append(Data(be16(0)))
            let mdhd = fullBox("mdhd", 0, 0, mdhdPayload)
            var hdlrPayload = Data(be32(0)); hdlrPayload.append(Data((tr.kind == "video" ? "vide" : "soun").utf8))
            hdlrPayload.append(Data(repeating: 0, count: 12))
            hdlrPayload.append(Data((tr.kind == "video" ? "VideoHandler" : "SoundHandler").utf8)); hdlrPayload.append(Data([0]))
            let hdlr = fullBox("hdlr", 0, 0, hdlrPayload)
            let mdia = box("mdia", mdhd + hdlr + minf)
            var tkhdPayload = Data(be32(0) + be32(0) + be32(UInt32(ti + 1)) + be32(0)
                                   + be32(u32(trackDur[ti] * 1000 / 90000)))
            tkhdPayload.append(Data(repeating: 0, count: 8))
            tkhdPayload.append(Data(be16(0))); tkhdPayload.append(Data(be16(0)))
            tkhdPayload.append(Data(be16(tr.kind == "audio" ? 0x0100 : 0))); tkhdPayload.append(Data(be16(0)))
            for v in [0x0001_0000, 0, 0, 0, 0x0001_0000, 0, 0, 0, 0x4000_0000] as [UInt32] {
                tkhdPayload.append(Data(be32(v)))
            }
            tkhdPayload.append(Data(be32(UInt32(tr.width) << 16)))
            tkhdPayload.append(Data(be32(UInt32(tr.height) << 16)))
            let tkhd = fullBox("tkhd", 0, 7, tkhdPayload)
            traks.append(box("trak", tkhd + mdia))
        }
        let movieDur = (trackDur.max() ?? 0) * 1000 / 90000
        var mvhdPayload = Data(be32(0) + be32(0) + be32(1000) + be32(u32(movieDur)))
        mvhdPayload.append(Data(be32(0x0001_0000))); mvhdPayload.append(Data(be16(0x0100)))
        mvhdPayload.append(Data(repeating: 0, count: 10))
        for v in [0x0001_0000, 0, 0, 0, 0x0001_0000, 0, 0, 0, 0x4000_0000] as [UInt32] {
            mvhdPayload.append(Data(be32(v)))
        }
        mvhdPayload.append(Data(repeating: 0, count: 24))
        mvhdPayload.append(Data(be32(UInt32(tracks.count + 1))))
        return box("moov", fullBox("mvhd", 0, 0, mvhdPayload) + traks)
    }

    // MARK: SPS 解析
    func h264Dims(_ sps: [UInt8]) -> (Int, Int)? {
        var r = BitReader(bytes: rbsp(sps))
        _ = r.bits(8); let profile = r.bits(8); _ = r.bits(16); _ = r.ue()
        var chroma = 1
        if [100, 110, 122, 244, 44, 83, 86, 118, 128, 138, 139, 134, 135].contains(profile) {
            chroma = r.ue()
            if chroma == 3 { _ = r.bit() }
            _ = r.ue(); _ = r.ue(); _ = r.bit()
            if r.bit() == 1 {
                for k in 0..<12 where r.bit() == 1 {
                    let size = k < 6 ? 16 : 64
                    var last = 8; var next = 8
                    for _ in 0..<size {
                        if next != 0 { next = (last + r.se() + 256) % 256 }
                        last = next != 0 ? next : last
                    }
                }
            }
        }
        _ = r.ue(); let poc = r.ue()
        if poc == 0 { _ = r.ue() }
        else if poc == 1 {
            _ = r.bit(); _ = r.se(); _ = r.se()
            let n = r.ue(); for _ in 0..<n { _ = r.se() }
        }
        _ = r.ue(); _ = r.bit()
        let w = r.ue() + 1; let h = r.ue() + 1
        let frameMbsOnly = r.bit()
        if frameMbsOnly == 0 { _ = r.bit() }
        _ = r.bit()
        var crop = (0, 0, 0, 0)
        if r.bit() == 1 { crop = (r.ue(), r.ue(), r.ue(), r.ue()) }
        let cw: Int; let ch: Int
        switch chroma {
        case 0: cw = 1; ch = 2 - frameMbsOnly
        case 2: cw = 2; ch = 2 - frameMbsOnly
        case 3: cw = 1; ch = 1
        default: cw = 2; ch = 2 * (2 - frameMbsOnly)
        }
        let width = w * 16 - (crop.0 + crop.1) * cw
        let height = (2 - frameMbsOnly) * h * 16 - (crop.2 + crop.3) * ch
        guard width > 0, height > 0 else { return nil }
        return (width, height)
    }
    struct HEVCInfo {
        var w: Int; var h: Int; var profileSpace: Int; var tier: Int; var profileIDC: Int
        var compat: UInt32; var constraint: UInt64; var level: Int
        var chroma: Int; var bitLuma: Int; var bitChroma: Int; var maxSub: Int
    }
    func hevcInfo(_ sps: [UInt8]) -> HEVCInfo? {
        var r = BitReader(bytes: rbsp(sps))
        _ = r.bits(16); _ = r.bits(4)
        let maxSub = r.bits(3); _ = r.bit()
        let profileSpace = r.bits(2); let tier = r.bit(); let profileIDC = r.bits(5)
        let compat = UInt32(r.bits(32)); let constraint = r.bits64(48); let level = r.bits(8)
        var subProfile: [Int] = []; var subLevel: [Int] = []
        for _ in 0..<maxSub { subProfile.append(r.bit()); subLevel.append(r.bit()) }
        if maxSub > 0 { for _ in maxSub..<8 { _ = r.bits(2) } }
        for i in 0..<maxSub {
            if subProfile[i] == 1 { _ = r.bits(2); _ = r.bit(); _ = r.bits(5); _ = r.bits(32); _ = r.bits64(48) }
            if subLevel[i] == 1 { _ = r.bits(8) }
        }
        _ = r.ue(); let chroma = r.ue(); let w = r.ue(); let h = r.ue()
        var crop = (0, 0, 0, 0)
        if r.bit() == 1 { crop = (r.ue(), r.ue(), r.ue(), r.ue()) }
        let bitLuma = r.ue(); let bitChroma = r.ue()
        let subW = chroma == 1 || chroma == 2 ? 2 : 1
        let subH = chroma == 1 ? 2 : 1
        let width = w - (crop.0 + crop.1) * subW
        let height = h - (crop.2 + crop.3) * subH
        guard width > 0, height > 0 else { return nil }
        return HEVCInfo(w: width, h: height, profileSpace: profileSpace, tier: tier,
                        profileIDC: profileIDC, compat: compat, constraint: constraint, level: level,
                        chroma: chroma, bitLuma: bitLuma, bitChroma: bitChroma, maxSub: maxSub)
    }
    func makeHvcC(vps: [UInt8], sps: [UInt8], pps: [UInt8], info: HEVCInfo) -> Data {
        var out = Data([1, UInt8((info.profileSpace << 6) | (info.tier << 5) | info.profileIDC)])
        out.append(Data(be32(info.compat)))
        out.append(Data(be64(info.constraint).suffix(6)))
        out.append(Data([UInt8(info.level)]))
        out.append(Data(be16(0xF000)))
        out.append(Data([0xFC, UInt8(0xFC | info.chroma),
                         UInt8(0xF8 | info.bitLuma), UInt8(0xF8 | info.bitChroma)]))
        out.append(Data(be16(0)))
        out.append(Data([UInt8(((info.maxSub + 1) << 3) | (1 << 2) | 3)]))
        let arrays: [(UInt8, [UInt8])] = [(32, vps), (33, sps), (34, pps)]
        out.append(Data([UInt8(arrays.count)]))
        for (t, nal) in arrays {
            out.append(Data([0x80 | t]))
            out.append(Data(be16(1)))
            out.append(Data(be16(UInt16(nal.count))))
            out.append(Data(nal))
        }
        return out
    }
}
