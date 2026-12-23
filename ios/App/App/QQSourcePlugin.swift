import Foundation
import UIKit
import Capacitor

/// Curio QQ 音乐音源：App 内扫码登录（ptlogin2 互联流程）拿 cookie，
/// 用 cookie 调 musicu.fcg 取 vkey，把可播放直链交给 Curio 自己的播放器。
/// 登录态存 UserDefaults，下次打开不用再登。只做音源解析，不打开 QQ 音乐 App。
@objc(QQSourcePlugin)
public class QQSourcePlugin: CAPPlugin, CAPBridgedPlugin, URLSessionTaskDelegate {
    public let identifier = "QQSourcePlugin"
    public let jsName = "QQSource"
    public let pluginMethods: [CAPPluginMethod] = [
        CAPPluginMethod(name: "startLogin", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "pollLogin", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "status", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "logout", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "setCookie", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "search", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "getPlayUrl", returnType: CAPPluginReturnPromise),
    ]

    private static let cookieKey = "curio_qq_cookie"
    private static let uinKey = "curio_qq_uin"
    private static let guidKey = "curio_qq_guid"
    private func guid() -> String {
        if let g = UserDefaults.standard.string(forKey: Self.guidKey), !g.isEmpty { return g }
        var v = ""
        for i in 0..<10 { v += i == 0 ? String(Int.random(in: 1...9)) : String(Int.random(in: 0...9)) }
        UserDefaults.standard.set(v, forKey: Self.guidKey)
        return v
    }

    private static let desktopUA = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36"
    private static let mobileUA = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"

    // MARK: - 登录态

    private func savedCookie() -> String { UserDefaults.standard.string(forKey: Self.cookieKey) ?? "" }
    private func savedUin() -> String { UserDefaults.standard.string(forKey: Self.uinKey) ?? "0" }

    private func cookieValue(_ name: String, in cookie: String) -> String? {
        for part in cookie.split(separator: ";") {
            let kv = part.split(separator: "=", maxSplits: 1)
            if kv.count == 2 && kv[0].trimmingCharacters(in: .whitespaces) == name {
                return String(kv[1]).trimmingCharacters(in: .whitespaces)
            }
        }
        return nil
    }

    private func uinFromCookie(_ cookie: String) -> String {
        let raw = cookieValue("uin", in: cookie) ?? cookieValue("p_uin", in: cookie) ?? cookieValue("wxuin", in: cookie) ?? "0"
        var v = raw.trimmingCharacters(in: .whitespaces)
        if v.hasPrefix("o") || v.hasPrefix("O") { v.removeFirst() }
        return v.isEmpty ? "0" : v
    }

    private func hasLoginCookie(_ cookie: String) -> Bool {
        !cookie.isEmpty && (cookie.contains("qm_keyst") || cookie.contains("qqmusic_key"))
    }

    // MARK: - QQ Cookie 登录（扫码）

    private var qrsig = ""
    private var loginCookies: [String: String] = [:]

    private func hash33(_ s: String, seed: UInt64 = 0) -> UInt64 {
        var h = seed
        for c in s.unicodeScalars { h = (h << 5) &+ h &+ UInt64(c.value) }
        return h & 0x7FFF_FFFF
    }

    private func request(_ url: String, params: [String: String] = [:], method: String = "GET",
                         headers: [String: String] = [:], form: [String: String]? = nil,
                         json: [String: Any]? = nil, cookie: String? = nil) async throws -> (Data, Int, [String: String], [String: String]) {
        var comps = URLComponents(string: url)!
        if !params.isEmpty {
            comps.queryItems = params.map { URLQueryItem(name: $0.key, value: $0.value) }
        }
        var req = URLRequest(url: comps.url!)
        req.httpMethod = method
        req.setValue(Self.desktopUA, forHTTPHeaderField: "User-Agent")
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        if let cookie, !cookie.isEmpty { req.setValue(cookie, forHTTPHeaderField: "Cookie") }
        if let form {
            req.httpBody = form.map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? $0.value)" }
                .joined(separator: "&").data(using: .utf8)
            req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        }
        if let json {
            req.httpBody = try JSONSerialization.data(withJSONObject: json)
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let cfg = URLSessionConfiguration.ephemeral
        cfg.httpCookieStorage = nil
        cfg.httpShouldSetCookies = false
        let session = URLSession(configuration: cfg, delegate: self, delegateQueue: nil)
        let (data, resp) = try await session.data(for: req)
        let http = resp as? HTTPURLResponse
        var hdrs: [String: String] = [:]
        http?.allHeaderFields.forEach { hdrs[String(describing: $0.key)] = String(describing: $0.value) }
        var cookies: [String: String] = [:]
        for (k, v) in hdrs where k.lowercased() == "set-cookie" {
            for part in v.components(separatedBy: ", ") {
                let first = part.split(separator: ";").first.map(String.init) ?? ""
                let kv = first.split(separator: "=", maxSplits: 1)
                if kv.count == 2 {
                    cookies[String(kv[0]).trimmingCharacters(in: .whitespaces)] = String(kv[1])
                }
            }
        }
        return (data, http?.statusCode ?? 0, hdrs, cookies)
    }

    // 登录换票要自己读 Location / Set-Cookie，不能自动跟随跳转，否则拿不到 p_skey
    public func urlSession(_ session: URLSession, task: URLSessionTask,
                           willPerformHTTPRedirection response: HTTPURLResponse,
                           newRequest request: URLRequest,
                           completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    @objc func startLogin(_ call: CAPPluginCall) {
        Task {
            do {
                let (data, status, _, cookies) = try await request(
                    "https://ssl.ptlogin2.qq.com/ptqrshow",
                    params: ["appid": "716027609", "e": "2", "l": "M", "s": "3", "d": "72", "v": "4",
                             "t": String(Double.random(in: 0..<1)), "daid": "383", "pt_3rd_aid": "100497308"],
                    headers: ["Referer": "https://xui.ptlogin2.qq.com/"])
                guard status == 200, !data.isEmpty, let sig = cookies["qrsig"], !sig.isEmpty else {
                    call.reject("二维码获取失败（HTTP \(status)）"); return
                }
                self.qrsig = sig
                self.loginCookies = cookies
                call.resolve(["qrsig": sig, "imageBase64": data.base64EncodedString()])
            } catch {
                call.reject("二维码获取失败：\(error.localizedDescription)")
            }
        }
    }

    private func parsePtui(_ text: String) -> [String] {
        guard let s = text.firstIndex(of: "("), let e = text.lastIndex(of: ")") else { return [] }
        let inner = String(text[text.index(after: s)..<e])
        var out: [String] = [], cur = "", q = false, esc = false
        for ch in inner {
            if esc { cur.append(ch); esc = false }
            else if ch == "\\" { esc = true }
            else if ch == "'" { q.toggle() }
            else if ch == "," && !q { out.append(cur); cur = "" }
            else { cur.append(ch) }
        }
        out.append(cur)
        return out
    }

    @objc func pollLogin(_ call: CAPPluginCall) {
        let sig = self.qrsig
        guard !sig.isEmpty else { call.reject("没有进行中的二维码"); return }
        Task {
            do {
                let (data, _, _, _) = try await request(
                    "https://ssl.ptlogin2.qq.com/ptqrlogin",
                    params: ["u1": "https://graph.qq.com/oauth2.0/login_jump",
                             "ptqrtoken": String(self.hash33(sig)),
                             "ptredirect": "0", "h": "1", "t": "1", "g": "1", "from_ui": "1",
                             "ptlang": "2052", "action": "0-0-\(Int(Date().timeIntervalSince1970 * 1000))",
                             "js_ver": "20102616", "js_type": "1", "pt_uistyle": "40",
                             "aid": "716027609", "daid": "383", "pt_3rd_aid": "100497308", "has_onekey": "1"],
                    headers: ["Referer": "https://xui.ptlogin2.qq.com/"],
                    cookie: "qrsig=\(sig)")
                let args = self.parsePtui(String(data: data, encoding: .utf8) ?? "")
                guard let code = Int(args.first ?? "") else {
                    call.resolve(["status": "failed", "message": "状态解析失败"]); return
                }
                switch code {
                case 66: call.resolve(["status": "waiting"])
                case 67: call.resolve(["status": "scanned"])
                case 65: call.resolve(["status": "expired"])
                case 0:
                    guard args.count >= 3,
                          let uin = self.capture("uin=(.+?)&service", in: args[2]),
                          let sigx = self.capture("ptsigx=(.+?)&s_url", in: args[2]) else {
                        call.resolve(["status": "failed", "message": "登录成功但凭据解析失败"]); return
                    }
                    let cookie = try await self.authorize(uin: uin, sigx: sigx)
                    let u = self.uinFromCookie(cookie)
                    UserDefaults.standard.set(cookie, forKey: Self.cookieKey)
                    UserDefaults.standard.set(u, forKey: Self.uinKey)
                    self.qrsig = ""
                    call.resolve(["status": "done", "loggedIn": true, "uin": u])
                default:
                    call.resolve(["status": "failed", "message": args.count > 4 ? args[4] : "登录失败（\(code)）"])
                }
            } catch {
                call.resolve(["status": "failed", "message": "登录状态检查失败：\(error.localizedDescription)"])
            }
        }
    }

    private func capture(_ pattern: String, in text: String) -> String? {
        guard let re = try? NSRegularExpression(pattern: pattern),
              let m = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              m.numberOfRanges > 1, let r = Range(m.range(at: 1), in: text) else { return nil }
        return String(text[r])
    }

    private func cookieHeader(_ cookies: [String: String]) -> String {
        cookies.map { "\($0.key)=\($0.value)" }.joined(separator: "; ")
    }

    private func authorize(uin: String, sigx: String) async throws -> String {
        let (_, status, _, cookies) = try await request(
            "https://ssl.ptlogin2.graph.qq.com/check_sig",
            params: ["uin": uin, "pttype": "1", "service": "ptqrlogin", "nodirect": "0",
                     "ptsigx": sigx, "s_url": "https://graph.qq.com/oauth2.0/login_jump",
                     "ptlang": "2052", "ptredirect": "100", "aid": "716027609", "daid": "383",
                     "j_later": "0", "low_login_hour": "0", "regmaster": "0",
                     "pt_login_type": "3", "pt_aid": "0", "pt_aaid": "16", "pt_light": "0",
                     "pt_3rd_aid": "100497308"],
            headers: ["Referer": "https://xui.ptlogin2.qq.com/"])
        guard let pSkey = cookies["p_skey"], !pSkey.isEmpty else {
            throw NSError(domain: "QQSource", code: 1, userInfo: [NSLocalizedDescriptionKey: "换票失败：没拿到 p_skey（HTTP \(status)）"])
        }
        // oauth authorize 拿 code（不跟随重定向）
        let auth = try await request(
            "https://graph.qq.com/oauth2.0/authorize", method: "POST",
            headers: ["Referer": "https://xui.ptlogin2.qq.com/"],
            form: ["response_type": "code", "client_id": "100497308",
                   "redirect_uri": "https://y.qq.com/portal/wx_redirect.html?login_type=1&surl=https://y.qq.com/",
                   "scope": "get_user_info,get_app_friends", "state": "state", "switch": "",
                   "from_ptlogin": "1", "src": "1", "update_auth": "1", "openapi": "1010_1030",
                   "g_tk": String(hash33(pSkey, seed: 5381)),
                   "auth_time": String(Int(Date().timeIntervalSince1970 * 1000)),
                   "ui": UUID().uuidString],
            cookie: cookieHeader(cookies))
        var location = ""
        for (k, v) in auth.2 where k.lowercased() == "location" { location = v }
        guard let code = capture("code=(.+?)(?:&|$)", in: location) else {
            throw NSError(domain: "QQSource", code: 2, userInfo: [NSLocalizedDescriptionKey: "换票失败：没拿到 code（HTTP \(auth.1)）"])
        }
        let payload: [String: Any] = [
            "comm": ["ct": 24, "cv": 4747474, "format": "json", "inCharset": "utf-8",
                     "outCharset": "utf-8", "notice": 0, "platform": "yqq.json",
                     "needNewCode": 1, "uin": "0", "g_tk": 5381, "tmeLoginType": 2],
            "req_1": ["module": "QQConnectLogin.LoginServer", "method": "QQLogin",
                      "param": ["code": code]],
        ]
        let (ld, _, _, _) = try await request("https://u.y.qq.com/cgi-bin/musicu.fcg",
                                              method: "POST", headers: ["Referer": "https://y.qq.com/"],
                                              json: payload)
        guard let root = try? JSONSerialization.jsonObject(with: ld) as? [String: Any],
              let req = root["req_1"] as? [String: Any],
              let data = req["data"] as? [String: Any] else {
            throw NSError(domain: "QQSource", code: 3, userInfo: [NSLocalizedDescriptionKey: "QQLogin 响应异常"])
        }
        if let c = req["code"] as? Int, c != 0 {
            throw NSError(domain: "QQSource", code: 4, userInfo: [NSLocalizedDescriptionKey: "QQLogin 返回 code=\(c)"])
        }
        let musickey = data["musickey"] as? String ?? ""
        let musicid = (data["musicid"] as? Int).map(String.init) ?? (data["str_musicid"] as? String) ?? uin
        guard !musickey.isEmpty else {
            throw NSError(domain: "QQSource", code: 5, userInfo: [NSLocalizedDescriptionKey: "QQLogin 没返回 musickey"])
        }
        var parts = ["uin=o\(musicid)", "qm_keyst=\(musickey)", "qqmusic_key=\(musickey)", "login_type=2"]
        if let v = data["openid"] as? String, !v.isEmpty { parts.append("psrf_qqopenid=\(v)") }
        if let v = data["refresh_token"] as? String, !v.isEmpty { parts.append("psrf_qqrefresh_token=\(v)") }
        if let v = data["access_token"] as? String, !v.isEmpty { parts.append("psrf_qqaccess_token=\(v)") }
        if let v = data["musickeyCreateTime"] as? Int { parts.append("psrf_musickey_createtime=\(v)") }
        if let v = data["expired_at"] as? Int { parts.append("psrf_access_token_expiresAt=\(v)") }
        return parts.joined(separator: "; ")
    }

    // MARK: - 状态 / 登出 / 手动 cookie

    @objc func status(_ call: CAPPluginCall) {
        let c = savedCookie()
        call.resolve(["loggedIn": hasLoginCookie(c), "uin": savedUin()])
    }

    @objc func logout(_ call: CAPPluginCall) {
        UserDefaults.standard.removeObject(forKey: Self.cookieKey)
        UserDefaults.standard.removeObject(forKey: Self.uinKey)
        call.resolve(["loggedIn": false])
    }

    @objc func setCookie(_ call: CAPPluginCall) {
        let raw = (call.getString("cookie") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard hasLoginCookie(raw) else {
            call.reject("cookie 里没找到 qm_keyst / qqmusic_key"); return
        }
        let u = uinFromCookie(raw)
        UserDefaults.standard.set(raw, forKey: Self.cookieKey)
        UserDefaults.standard.set(u, forKey: Self.uinKey)
        call.resolve(["loggedIn": true, "uin": u])
    }

    // MARK: - 播放地址（QQ vkey，带 cookie）

    private func qqPost(_ payload: [String: Any], cookie: String) async throws -> [String: Any] {
        var req = URLRequest(url: URL(string: "https://u6.y.qq.com/cgi-bin/musicu.fcg")!)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("https://y.qq.com/", forHTTPHeaderField: "Referer")
        req.setValue(Self.mobileUA, forHTTPHeaderField: "User-Agent")
        req.setValue(cookie, forHTTPHeaderField: "Cookie")
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)
        let cfg = URLSessionConfiguration.ephemeral
        cfg.httpCookieStorage = nil
        cfg.httpShouldSetCookies = false
        let (data, resp) = try await URLSession(configuration: cfg).data(for: req)
        if let h = resp as? HTTPURLResponse, h.statusCode == 403 {
            throw NSError(domain: "QQSource", code: 403, userInfo: [NSLocalizedDescriptionKey: "Cookie 已失效（403），重新登录 QQ 音乐"])
        }
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw NSError(domain: "QQSource", code: 6, userInfo: [NSLocalizedDescriptionKey: "接口返回不是 JSON"])
        }
        return root
    }

    @objc func getPlayUrl(_ call: CAPPluginCall) {
        let mid = call.getString("mid") ?? ""
        let mediaMid = call.getString("mediaMid") ?? mid
        guard !mid.isEmpty else { call.reject("缺少歌曲 mid"); return }
        let cookie = savedCookie()
        guard hasLoginCookie(cookie) else { call.reject("未登录 QQ 音乐"); return }
        let uin = savedUin()
        Task {
            do {
                let url = try await self.resolveVkey(mid: mid, mediaMid: mediaMid, cookie: cookie, uin: uin)
                call.resolve(["url": url])
            } catch {
                call.reject(error.localizedDescription)
            }
        }
    }

    private func resolveVkey(mid: String, mediaMid: String, cookie: String, uin: String) async throws -> String {
        // 参考 MusicPlayer 已验证的 filename 前缀：M800=320k mp3, M500=128k mp3
        let candidates: [(String, String)] = [
            ("M800", "mp3"), ("M500", "mp3"), ("C400", "m4a")
        ]
        var lastMsg = "没拿到播放地址（可能是会员歌或 cookie 已失效）"
        for (prefix, ext) in candidates {
            let filename = prefix + mediaMid + "." + ext
            let payload: [String: Any] = [
                "comm": ["cv": 4747474, "ct": 24, "format": "json", "inCharset": "utf-8",
                         "outCharset": "utf-8", "notice": 0, "platform": "yqq.json",
                         "needNewCode": 1, "uin": uin, "g_tk_new_20200303": 5381, "g_tk": 5381],
                "req_1": ["module": "music.vkey.GetVkey", "method": "UrlGetVkey",
                          "param": ["guid": guid(), "songmid": [mid], "songtype": [0],
                                    "uin": uin, "loginflag": 1, "platform": "20",
                                    "filename": [filename]]],
            ]
            let root = try await qqPost(payload, cookie: cookie)
            guard let r1 = root["req_1"] as? [String: Any] else { continue }
            if let d = r1["data"] as? [String: Any],
               let info = (d["midurlinfo"] as? [[String: Any]])?.first,
               let purl = info["purl"] as? String, !purl.isEmpty {
                let sip = (d["sip"] as? [String])?.first ?? "https://ws.stream.qqmusic.qq.com/"
                return sip + purl
            }
            var parts: [String] = []
            if let c = r1["code"] as? Int { parts.append("code=\(c)") }
            if let msg = r1["msg"] as? String, !msg.isEmpty { parts.append(msg) }
            if let et = r1["errtype"] as? String, !et.isEmpty { parts.append("errtype=\(et)") }
            if let ret = (r1["data"] as? [String: Any])?["retcode"] { parts.append("retcode=\(ret)") }
            if !parts.isEmpty { lastMsg = "vkey 失败：\(parts.joined(separator: " "))" }
        }
        throw NSError(domain: "QQSource", code: 7, userInfo: [NSLocalizedDescriptionKey: lastMsg])
    }

    // MARK: - 搜歌（歌名 -> mid/mediaMid）

    @objc func search(_ call: CAPPluginCall) {
        let q = (call.getString("query") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { call.reject("缺少搜索词"); return }
        Task {
            do {
                var items: [[String: Any]] = []
                // 首选老搜索接口：song.list 里有 songmid + strMediaMid/media_mid（vkey 文件名要 media_mid，不能拿 songmid 顶）
                if let list = try? await self.searchLegacy(q), !list.isEmpty {
                    items = list
                } else {
                    items = (try? await self.searchSmartbox(q)) ?? []
                }
                call.resolve(["items": items])
            } catch {
                call.reject("搜索失败：\(error.localizedDescription)")
            }
        }
    }

    private func searchLegacy(_ q: String) async throws -> [[String: Any]] {
        var comps = URLComponents(string: "https://c.y.qq.com/soso/fcgi-bin/client_search_cp")!
        comps.queryItems = [
            URLQueryItem(name: "w", value: q),
            URLQueryItem(name: "format", value: "json"),
            URLQueryItem(name: "n", value: "30"),
            URLQueryItem(name: "p", value: "1"),
        ]
        var req = URLRequest(url: comps.url!)
        req.setValue("https://y.qq.com/", forHTTPHeaderField: "Referer")
        req.setValue(Self.mobileUA, forHTTPHeaderField: "User-Agent")
        let cfg = URLSessionConfiguration.ephemeral
        cfg.httpCookieStorage = nil
        cfg.httpShouldSetCookies = false
        let (data, _) = try await URLSession(configuration: cfg).data(for: req)
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let d = root["data"] as? [String: Any],
              let song = d["song"] as? [String: Any],
              let list = song["list"] as? [[String: Any]] else { return [] }
        var items: [[String: Any]] = []
        for x in list {
            guard let mid = x["songmid"] as? String, !mid.isEmpty else { continue }
            let s320 = (x["size320"] as? Int) ?? 0
            let sogg = (x["sizeogg"] as? Int) ?? 0
            if s320 <= 0 && sogg <= 0 { continue }
            let mediaMid = (x["strMediaMid"] as? String) ?? (x["media_mid"] as? String) ?? mid
            var artist = ""
            if let singers = x["singer"] as? [[String: Any]] {
                artist = singers.compactMap { $0["name"] as? String }.joined(separator: " / ")
            }
            items.append(["name": x["songname"] as? String ?? "未知歌曲", "artist": artist, "mid": mid, "mediaMid": mediaMid])
        }
        return items
    }

    private func searchSmartbox(_ q: String) async throws -> [[String: Any]] {
        var comps = URLComponents(string: "https://c.y.qq.com/splcloud/fcgi-bin/smartbox_new.fcg")!
        comps.queryItems = [
            URLQueryItem(name: "key", value: q),
            URLQueryItem(name: "format", value: "json"),
        ]
        var req = URLRequest(url: comps.url!)
        req.setValue("https://y.qq.com/", forHTTPHeaderField: "Referer")
        req.setValue(Self.mobileUA, forHTTPHeaderField: "User-Agent")
        let cfg = URLSessionConfiguration.ephemeral
        cfg.httpCookieStorage = nil
        cfg.httpShouldSetCookies = false
        let (data, _) = try await URLSession(configuration: cfg).data(for: req)
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let d = root["data"] as? [String: Any],
              let song = d["song"] as? [String: Any],
              let list = song["itemlist"] as? [[String: Any]] else { return [] }
        var items: [[String: Any]] = []
        for x in list {
            guard let mid = x["mid"] as? String, !mid.isEmpty else { continue }
            // smartbox 只有 songmid；再查一次 legacy 拿真实 media_mid
            let media = (try? await self.mediaMidLookup(name: x["name"] as? String ?? "", mid: mid)) ?? mid
            items.append([
                "name": x["name"] as? String ?? "未知歌曲",
                "artist": x["singer"] as? String ?? "",
                "mid": mid,
                "mediaMid": media,
            ])
        }
        return items
    }

    private func mediaMidLookup(name: String, mid: String) async throws -> String {
        if name.isEmpty { return mid }
        let list = try await searchLegacy(name)
        for x in list where (x["mid"] as? String) == mid {
            if let m = x["mediaMid"] as? String, !m.isEmpty { return m }
        }
        return mid
    }
}
