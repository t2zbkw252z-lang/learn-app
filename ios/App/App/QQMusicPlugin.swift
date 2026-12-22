import Foundation
import UIKit
import WebKit
import Capacitor

/// Curio App 内 QQ 音乐：登录页在 App 内打开（不跳 QQ 音乐 App），
/// 登录态只存 App 本地（UserDefaults），点歌时原生带登录态向 QQ 接口
/// 取播放地址，返回给网页小球播放器在 App 内直放。
@objc(QQMusicPlugin)
public class QQMusicPlugin: CAPPlugin, CAPBridgedPlugin {
    public let identifier = "QQMusicPlugin"
    public let jsName = "QQMusic"
    public let pluginMethods: [CAPPluginMethod] = [
        CAPPluginMethod(name: "login", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "status", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "getPlayUrl", returnType: CAPPluginReturnPromise),
    ]

    private static let cookieKey = "curio_qq_cookie"
    private static let uinKey = "curio_qq_uin"
    private var loginCall: CAPPluginCall?
    private var pollTimer: Timer?
    private weak var loginVC: UIViewController?

    // MARK: - 登录态

    private func savedCookie() -> String {
        UserDefaults.standard.string(forKey: Self.cookieKey) ?? ""
    }
    private func savedUin() -> String {
        UserDefaults.standard.string(forKey: Self.uinKey) ?? "0"
    }

    /// 从 WebView cookie 里抓 QQ 登录态；抓到 qm_keyst/qqmusic_key 才算登录成功
    private func captureCookies(_ done: @escaping (Bool) -> Void) {
        WKWebsiteDataStore.default().httpCookieStore.getAllCookies { cookies in
            let qq = cookies.filter { $0.domain.contains("qq.com") }
            let names = Set(qq.map { $0.name })
            let loggedIn = names.contains("qm_keyst") || names.contains("qqmusic_key")
            if loggedIn {
                let header = qq.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
                var uin = "0"
                if let c = qq.first(where: { $0.name == "uin" }) {
                    uin = c.value.replacingOccurrences(of: "o", with: "")
                }
                UserDefaults.standard.set(header, forKey: Self.cookieKey)
                UserDefaults.standard.set(uin, forKey: Self.uinKey)
            }
            done(loggedIn)
        }
    }

    @objc func status(_ call: CAPPluginCall) {
        captureCookies { [weak self] fresh in
            let has = fresh || !(self?.savedCookie().isEmpty ?? true)
            call.resolve(["loggedIn": has, "uin": self?.savedUin() ?? "0"])
        }
    }

    // MARK: - App 内登录页

    @objc func login(_ call: CAPPluginCall) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { call.reject("插件未就绪"); return }
            self.loginCall = call
            let vc = QQLoginViewController()
            vc.onClose = { [weak self] in self?.finishLogin() }
            let nav = UINavigationController(rootViewController: vc)
            nav.modalPresentationStyle = .pageSheet
            self.loginVC = nav
            self.bridge?.viewController?.present(nav, animated: true)
            // 轮询 cookie，登录成功自动关页回网页
            self.pollTimer?.invalidate()
            self.pollTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
                self?.captureCookies { ok in
                    if ok { DispatchQueue.main.async { self?.finishLogin() } }
                }
            }
        }
    }

    private func finishLogin() {
        pollTimer?.invalidate()
        pollTimer = nil
        let call = loginCall
        loginCall = nil
        captureCookies { [weak self] ok in
            DispatchQueue.main.async {
                self?.loginVC?.dismiss(animated: true)
                self?.loginVC = nil
                let has = ok || !(self?.savedCookie().isEmpty ?? true)
                call?.resolve(["loggedIn": has, "uin": self?.savedUin() ?? "0"])
            }
        }
    }

    // MARK: - 取播放地址（带本人会员登录态）

    @objc func getPlayUrl(_ call: CAPPluginCall) {
        let mid = call.getString("mid") ?? ""
        let mediaMid = call.getString("mediaMid") ?? mid
        guard !mid.isEmpty else { call.reject("缺少歌曲 mid"); return }
        captureCookies { [weak self] _ in
            guard let self = self else { call.reject("插件未就绪"); return }
            let cookie = self.savedCookie()
            if cookie.isEmpty {
                call.reject("未登录QQ音乐")
                return
            }
            self.fetchVkey(mid: mid, mediaMid: mediaMid, cookie: cookie, uin: self.savedUin()) { result in
                switch result {
                case .success(let url): call.resolve(["url": url])
                case .failure(let err): call.reject(err.localizedDescription)
                }
            }
        }
    }

    private func fetchVkey(mid: String, mediaMid: String, cookie: String, uin: String,
                           done: @escaping (Result<String, Error>) -> Void) {
        // 先试 C400 m4a（会员常用），不行再 M500 mp3
        let candidates = ["C400\(mediaMid).m4a", "M500\(mediaMid).mp3", "C400\(mid).m4a"]
        func attempt(_ i: Int) {
            if i >= candidates.count {
                done(.failure(NSError(domain: "QQMusic", code: 2,
                    userInfo: [NSLocalizedDescriptionKey: "没拿到播放地址（会员可能到期或登录失效）"])))
                return
            }
            let payload: [String: Any] = [
                "comm": ["cv": 4747474, "ct": 24, "format": "json", "inCharset": "utf-8",
                         "outCharset": "utf-8", "notice": 0, "platform": "yqq.json",
                         "needNewCode": 1, "uin": uin, "g_tk_new_20200303": 5381, "g_tk": 5381],
                "req_1": ["module": "music.vkey.GetVkey", "method": "UrlGetVkey",
                          "param": ["guid": "1234567890", "songmid": [mid], "songtype": [0],
                                    "uin": uin, "loginflag": 1, "platform": "20",
                                    "filename": [candidates[i]]]],
            ]
            var req = URLRequest(url: URL(string: "https://u6.y.qq.com/cgi-bin/musicu.fcg")!)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue("https://y.qq.com/", forHTTPHeaderField: "Referer")
            req.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1",
                         forHTTPHeaderField: "User-Agent")
            req.setValue(cookie, forHTTPHeaderField: "Cookie")
            req.httpBody = try? JSONSerialization.data(withJSONObject: payload)
            URLSession.shared.dataTask(with: req) { data, _, error in
                if let error = error { done(.failure(error)); return }
                guard let data = data,
                      let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let req1 = root["req_1"] as? [String: Any],
                      let d = req1["data"] as? [String: Any],
                      let info = (d["midurlinfo"] as? [[String: Any]])?.first,
                      let purl = info["purl"] as? String, !purl.isEmpty else {
                    attempt(i + 1)
                    return
                }
                let sip = (d["sip"] as? [String])?.first ?? "https://ws.stream.qqmusic.qq.com/"
                done(.success(sip + purl))
            }.resume()
        }
        attempt(0)
    }
}

/// App 内 QQ 音乐登录页：同 App 的 WebView 数据存储，登录态不出 App
final class QQLoginViewController: UIViewController {
    var onClose: (() -> Void)?
    private var webView: WKWebView!

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "登录QQ音乐"
        view.backgroundColor = .systemBackground
        navigationItem.leftBarButtonItem = UIBarButtonItem(
            title: "关闭", style: .plain, target: self, action: #selector(closeTapped))
        presentationController?.preferredCornerRadius = 18
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = .default()
        webView = WKWebView(frame: view.bounds, configuration: cfg)
        webView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        webView.customUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"
        view.addSubview(webView)
        if let url = URL(string: "https://y.qq.com/n/ryqq_v2/profile/like/playlist") {
            webView.load(URLRequest(url: url))
        }
    }

    @objc private func closeTapped() { onClose?() }
}

/// 注册本地插件
@objc(MainViewController)
class MainViewController: CAPBridgeViewController {
    override func capacitorDidLoad() {
        bridge?.registerPluginInstance(QQMusicPlugin())
    }
}
