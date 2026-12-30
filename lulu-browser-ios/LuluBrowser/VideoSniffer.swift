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
            let dest: URL
            var note = ""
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
                // ts 等相册不收的格式留在文件里，明示
                message = "已保存到文件：\(dest.lastPathComponent)（相册不收此格式）" + note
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
                    await progress(0.93, "混流音视频…")
                    let muxed = docs.appendingPathComponent("lulu-hls-\(stamp)-mux.mp4")
                    if await mux(video: raw, audio: audioRaw, to: muxed) {
                        try? FileManager.default.removeItem(at: raw)
                        try? FileManager.default.removeItem(at: audioRaw)
                        await progress(1, "完成")
                        return Result(url: muxed, note: note)
                    }
                    note += "（音频混流失败，只保存了视频轨）"
                }
            }
        }
        // ts/fMP4 尽量转封装成 mp4 存相册；失败保留原文件存文件
        if rawExt != "mp4" || media.isFMP4 {
            await progress(0.95, "转封装 mp4…")
            let mp4 = docs.appendingPathComponent("lulu-hls-\(stamp)-final.mp4")
            if await exportMP4(asset: AVURLAsset(url: raw), to: mp4) {
                try? FileManager.default.removeItem(at: raw)
                await progress(1, "完成")
                return Result(url: mp4, note: note)
            }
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
    private static func exportMP4(asset: AVAsset, to dest: URL) async -> Bool {
        guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetPassthrough),
              session.supportedFileTypes.contains(.mp4) else { return false }
        try? FileManager.default.removeItem(at: dest)
        session.outputURL = dest
        session.outputFileType = .mp4
        session.shouldOptimizeForNetworkUse = true
        nonisolated(unsafe) let s = session
        return await withCheckedContinuation { cont in
            s.exportAsynchronously { cont.resume(returning: s.status == .completed) }
        }
    }
    private static func mux(video: URL, audio: URL, to dest: URL) async -> Bool {
        let comp = AVMutableComposition()
        let vAsset = AVURLAsset(url: video)
        let aAsset = AVURLAsset(url: audio)
        guard let vTrack = try? await vAsset.loadTracks(withMediaType: .video).first,
              let aTrack = try? await aAsset.loadTracks(withMediaType: .audio).first,
              let cv = comp.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid),
              let ca = comp.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
        else { return false }
        guard let vDur = try? await vAsset.load(.duration), let aDur = try? await aAsset.load(.duration) else { return false }
        let duration = CMTimeMinimum(vDur, aDur)
        do {
            try cv.insertTimeRange(CMTimeRange(start: .zero, duration: duration), of: vTrack, at: .zero)
            try ca.insertTimeRange(CMTimeRange(start: .zero, duration: duration), of: aTrack, at: .zero)
        } catch { return false }
        return await exportMP4(asset: comp, to: dest)
    }
}
