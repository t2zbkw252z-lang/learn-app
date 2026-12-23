import Foundation
import Capacitor
import Network

/// Curio QQ 音频流代理：
/// 1) 原生 URLSession 带 Referer/UA 下载 QQ 音频到本地 Caches/QQAudio；
/// 2) 起一个本机 127.0.0.1 的 HTTP 服务把缓存音频提供给 WKWebView 的 <audio> 播放
///    （WKWebView 页面是 capacitor://localhost，不能直接读 file:// 的沙盒路径，必须走 http）。
@objc(QQStreamPlugin)
public class QQStreamPlugin: CAPPlugin, CAPBridgedPlugin {
    public let identifier = "QQStreamPlugin"
    public let jsName = "QQStream"
    public let pluginMethods: [CAPPluginMethod] = [
        CAPPluginMethod(name: "prefetch", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "clearCache", returnType: CAPPluginReturnPromise),
    ]

    private let referer = "https://y.qq.com/"
    private let ua = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"
    private var server: LocalAudioServer?

    private func cacheDir() -> URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("QQAudio", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func ensureServer() -> LocalAudioServer {
        if let s = server { return s }
        let s = LocalAudioServer(root: cacheDir())
        try? s.start()
        server = s
        return s
    }

    @objc func prefetch(_ call: CAPPluginCall) {
        guard let urlStr = call.getString("url"), !urlStr.isEmpty else {
            call.reject("缺少 url"); return
        }
        let key = (call.getString("key") ?? UUID().uuidString).replacingOccurrences(of: "/", with: "_")
        Task {
            do {
                let file = try await self.download(urlStr, key: key)
                let srv = self.ensureServer()
                let name = file.lastPathComponent
                call.resolve(["path": srv.url(for: name).absoluteString, "url": srv.url(for: name).absoluteString])
            } catch {
                call.reject("音频下载失败：\(error.localizedDescription)")
            }
        }
    }

    private func download(_ urlStr: String, key: String) async throws -> URL {
        let dir = cacheDir()
        let ext = urlStr.contains(".m4a") ? "m4a" : (urlStr.contains(".flac") ? "flac" : "mp3")
        let dest = dir.appendingPathComponent("\(key).\(ext)")
        if FileManager.default.fileExists(atPath: dest.path),
           (try? dest.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0 > 10000 {
            return dest
        }
        // 旧缓存（可能是之前错误文件名下载到的坏文件）直接删掉重下
        try? FileManager.default.removeItem(at: dest)
        guard let url = URL(string: urlStr) else { throw NSError(domain: "QQStream", code: 1, userInfo: [NSLocalizedDescriptionKey: "url 无效"]) }
        var req = URLRequest(url: url)
        req.setValue(referer, forHTTPHeaderField: "Referer")
        req.setValue(ua, forHTTPHeaderField: "User-Agent")
        let cfg = URLSessionConfiguration.default
        cfg.httpCookieStorage = nil
        cfg.httpShouldSetCookies = false
        cfg.timeoutIntervalForRequest = 30
        cfg.timeoutIntervalForResource = 300
        let (data, resp) = try await URLSession(configuration: cfg).data(for: req)
        if let http = resp as? HTTPURLResponse, http.statusCode >= 400 {
            throw NSError(domain: "QQStream", code: http.statusCode, userInfo: [NSLocalizedDescriptionKey: "音频请求 HTTP \(http.statusCode)"])
        }
        try data.write(to: dest, options: .atomic)
        return dest
    }

    @objc func clearCache(_ call: CAPPluginCall) {
        let dir = cacheDir()
        if let items = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
            for u in items { try? FileManager.default.removeItem(at: u) }
        }
        call.resolve(["ok": true])
    }
}

/// 极简本机 HTTP 文件服务器：只服务 QQAudio 目录，支持 Range，供 WKWebView audio 播放。
final class LocalAudioServer {
    private let root: URL
    private var listener: NWListener?
    var port: UInt16 = 0

    init(root: URL) { self.root = root }

    func url(for name: String) -> URL {
        URL(string: "http://127.0.0.1:\(port)/\(name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? name)")!
    }

    func start() throws {
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        let l = try NWListener(using: params, on: .any)
        l.newConnectionHandler = { [weak self] conn in
            conn.start(queue: .global())
            self?.receive(conn, buffer: Data())
        }
        l.stateUpdateHandler = { [weak self] state in
            if case .ready = state, let p = l.port?.rawValue {
                self?.port = p
            }
        }
        l.start(queue: .global())
        listener = l
        // 等端口就绪（最多 2 秒）
        for _ in 0..<40 where port == 0 { usleep(50_000) }
    }

    private func receive(_ conn: NWConnection, buffer: Data) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            var buf = buffer
            if let data { buf.append(data) }
            if let range = buf.range(of: Data("\r\n\r\n".utf8)) {
                let header = String(data: buf[..<range.lowerBound], encoding: .utf8) ?? ""
                self.respond(conn, header: header)
                return
            }
            if error != nil || isComplete { conn.cancel(); return }
            self.receive(conn, buffer: buf)
        }
    }

    private func respond(_ conn: NWConnection, header: String) {
        let lines = header.split(separator: "\r\n").map(String.init)
        let pathPart = lines.first?.split(separator: " ").dropFirst().first.map(String.init) ?? "/"
        let name = (pathPart.removingPercentEncoding ?? pathPart).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let file = root.appendingPathComponent((name as NSString).lastPathComponent)
        guard FileManager.default.fileExists(atPath: file.path),
              let data = try? Data(contentsOf: file) else {
            let body = Data("not found".utf8)
            send(conn, "HTTP/1.1 404 Not Found\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n", body)
            return
        }
        var start = 0, end = data.count - 1
        var status = "200 OK"
        for line in lines where line.lowercased().hasPrefix("range:") {
            let v = line.split(separator: "=", maxSplits: 1).last.map(String.init)?.trimmingCharacters(in: .whitespaces) ?? ""
            let parts = v.split(separator: "-")
            if parts.count == 2 {
                if let s = Int(parts[0]) { start = max(0, s) }
                if let e = Int(parts[1]), e >= start { end = min(e, data.count - 1) }
            }
            status = "206 Partial Content"
        }
        let chunk = start <= end ? data.subdata(in: start..<(end + 1)) : Data()
        var h = "HTTP/1.1 \(status)\r\nContent-Type: audio/mpeg\r\nAccept-Ranges: bytes\r\nContent-Length: \(chunk.count)\r\nContent-Range: bytes \(start)-\(end)/\(data.count)\r\nConnection: close\r\n\r\n"
        if status.hasPrefix("200") { h = "HTTP/1.1 \(status)\r\nContent-Type: audio/mpeg\r\nAccept-Ranges: bytes\r\nContent-Length: \(chunk.count)\r\nConnection: close\r\n\r\n" }
        send(conn, h, chunk)
    }

    private func send(_ conn: NWConnection, _ header: String, _ body: Data) {
        var out = Data(header.utf8)
        out.append(body)
        conn.send(content: out, completion: .contentProcessed { _ in conn.cancel() })
    }
}
