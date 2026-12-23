import Foundation
import Capacitor

/// Curio QQ 音频流代理：WKWebView 的 <audio> 不能给请求加 Referer，
/// 而 QQ 的音频直链必须带 Referer: https://y.qq.com/ 才能播。
/// 这里用原生 URLSession 带 Referer 把 QQ 流下载缓存到 App 的 Caches/QQAudio，
/// 返回一个本地 file:// 或本地 HTTP 地址给网页播放器播放。
/// 音频文件名用 mid+quality，缓存可复用；去重清理。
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

    private func cacheDir() -> URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("QQAudio", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// 下载 QQ 音频到本地文件，返回本地路径（file URL 字符串）
    @objc func prefetch(_ call: CAPPluginCall) {
        guard let urlStr = call.getString("url"), !urlStr.isEmpty else {
            call.reject("缺少 url"); return
        }
        let key = (call.getString("key") ?? UUID().uuidString).replacingOccurrences(of: "/", with: "_")
        Task {
            do {
                let local = try await self.download(urlStr, key: key)
                call.resolve(["path": local.absoluteString, "url": local.absoluteString])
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
        var fixed = urlStr
        if fixed.hasPrefix("http://") { fixed = "https://" + fixed.dropFirst("http://".count) }
        guard let url = URL(string: fixed) else { throw NSError(domain: "QQStream", code: 1, userInfo: [NSLocalizedDescriptionKey: "url 无效"]) }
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
