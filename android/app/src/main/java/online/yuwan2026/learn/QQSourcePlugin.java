package online.yuwan2026.learn;

import android.content.Context;
import android.content.SharedPreferences;
import com.getcapacitor.JSObject;
import com.getcapacitor.Plugin;
import com.getcapacitor.PluginCall;
import com.getcapacitor.PluginMethod;
import com.getcapacitor.annotation.CapacitorPlugin;
import org.json.JSONArray;
import org.json.JSONObject;

import java.io.BufferedReader;
import java.io.InputStream;
import java.io.InputStreamReader;
import java.io.OutputStream;
import java.net.HttpURLConnection;
import java.net.URL;
import java.net.URLEncoder;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.Iterator;
import java.util.List;
import java.util.Map;
import java.util.Random;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

/**
 * Android 版 Curio QQ 音乐音源插件：与 iOS QQSourcePlugin 同 JS 接口。
 * 扫码登录（ptlogin2 互联）拿 cookie；老搜索接口返回 songmid+media_mid；vkey 取播放地址。
 */
@CapacitorPlugin(name = "QQSource")
public class QQSourcePlugin extends Plugin {
    private static final String DESKTOP_UA = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36";
    private static final String MOBILE_UA = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1";
    private SharedPreferences prefs() { return getContext().getSharedPreferences("curio_qq", Context.MODE_PRIVATE); }
    private String savedCookie() { return prefs().getString("cookie", ""); }
    private String savedUin() { return prefs().getString("uin", "0"); }
    private String guid() {
        String g = prefs().getString("guid", "");
        if (g != null && !g.isEmpty()) return g;
        Random r = new Random();
        StringBuilder sb = new StringBuilder();
        for (int i = 0; i < 10; i++) sb.append(i == 0 ? (1 + r.nextInt(9)) : r.nextInt(10));
        g = sb.toString();
        prefs().edit().putString("guid", g).apply();
        return g;
    }
    private static String cookieValue(String name, String cookie) {
        for (String part : cookie.split(";")) {
            int i = part.indexOf('=');
            if (i > 0 && part.substring(0, i).trim().equals(name)) return part.substring(i + 1).trim();
        }
        return null;
    }
    private static String uinFromCookie(String cookie) {
        String raw = cookieValue("uin", cookie);
        if (raw == null) raw = cookieValue("p_uin", cookie);
        if (raw == null) raw = cookieValue("wxuin", cookie);
        if (raw == null) return "0";
        raw = raw.trim();
        if (raw.startsWith("o") || raw.startsWith("O")) raw = raw.substring(1);
        return raw.isEmpty() ? "0" : raw;
    }
    private static boolean hasLoginCookie(String c) { return c != null && !c.isEmpty() && (c.contains("qm_keyst") || c.contains("qqmusic_key")); }
    private static long hash33(String s, long seed) {
        long h = seed;
        for (int i = 0; i < s.length(); i++) h = ((h << 5) + h + s.charAt(i)) & 0x7fffffffL;
        return h;
    }

    private static class Resp {
        byte[] data; int status; Map<String, String> headers;
    }
    private Resp request(String urlStr, String method, Map<String, String> headers, String body, String contentType) throws Exception {
        HttpURLConnection c = (HttpURLConnection) new URL(urlStr).openConnection();
        c.setInstanceFollowRedirects(false);
        c.setRequestMethod(method);
        c.setConnectTimeout(15000); c.setReadTimeout(20000);
        c.setRequestProperty("User-Agent", DESKTOP_UA);
        if (headers != null) for (Map.Entry<String, String> e : headers.entrySet()) c.setRequestProperty(e.getKey(), e.getValue());
        if (body != null) {
            c.setDoOutput(true);
            if (contentType != null) c.setRequestProperty("Content-Type", contentType);
            try (OutputStream os = c.getOutputStream()) { os.write(body.getBytes(StandardCharsets.UTF_8)); }
        }
        Resp r = new Resp();
        r.status = c.getResponseCode();
        InputStream is = r.status >= 400 ? c.getErrorStream() : c.getInputStream();
        r.data = is == null ? new byte[0] : is.readAllBytes();
        r.headers = new HashMap<>();
        Map<String, List<String>> hs = c.getHeaderFields();
        if (hs != null) for (Map.Entry<String, List<String>> e : hs.entrySet()) {
            if (e.getKey() != null) r.headers.put(e.getKey().toLowerCase(), String.join(", ", e.getValue()));
        }
        return r;
    }
    private static String urlEncode(String s) { try { return URLEncoder.encode(s, "UTF-8"); } catch (Exception e) { return s; } }
    private static Map<String, String> mapOf(String... kv) { Map<String, String> m = new HashMap<>(); for (int i = 0; i + 1 < kv.length; i += 2) m.put(kv[i], kv[i + 1]); return m; }

    private String pendingQrsig = "";

    @PluginMethod
    public void startLogin(PluginCall call) {
        new Thread(() -> {
            try {
                String url = "https://ssl.ptlogin2.qq.com/ptqrshow?appid=716027609&e=2&l=M&s=3&d=72&v=4&t=" + Math.random() + "&daid=383&pt_3rd_aid=100497308";
                Resp r = request(url, "GET", mapOf("Referer", "https://xui.ptlogin2.qq.com/"), null, null);
                String sc = r.headers.get("set-cookie");
                String sig = null;
                if (sc != null) { Matcher m = Pattern.compile("qrsig=([^;]+)").matcher(sc); if (m.find()) sig = m.group(1); }
                if (r.status != 200 || r.data == null || r.data.length == 0 || sig == null) { call.reject("二维码获取失败（HTTP " + r.status + "）"); return; }
                pendingQrsig = sig;
                JSObject ret = new JSObject();
                ret.put("qrsig", sig);
                ret.put("imageBase64", android.util.Base64.encodeToString(r.data, android.util.Base64.NO_WRAP));
                call.resolve(ret);
            } catch (Exception e) { call.reject("二维码获取失败：" + e.getMessage()); }
        }).start();
    }

    @PluginMethod
    public void pollLogin(PluginCall call) {
        String sig = pendingQrsig;
        if (sig == null || sig.isEmpty()) { call.reject("没有进行中的二维码"); return; }
        new Thread(() -> {
            try {
                String url = "https://ssl.ptlogin2.qq.com/ptqrlogin?u1=https%3A%2F%2Fgraph.qq.com%2Foauth2.0%2Flogin_jump"
                        + "&ptqrtoken=" + hash33(sig, 0) + "&ptredirect=0&h=1&t=1&g=1&from_ui=1&ptlang=2052"
                        + "&action=0-0-" + System.currentTimeMillis() + "&js_ver=20102616&js_type=1&pt_uistyle=40"
                        + "&aid=716027609&daid=383&pt_3rd_aid=100497308&has_onekey=1";
                Resp r = request(url, "GET", mapOf("Referer", "https://xui.ptlogin2.qq.com/", "Cookie", "qrsig=" + sig), null, null);
                String text = new String(r.data, StandardCharsets.UTF_8);
                List<String> args = parsePtui(text);
                JSObject ret = new JSObject();
                if (args.isEmpty()) { ret.put("status", "failed"); ret.put("message", "状态解析失败"); call.resolve(ret); return; }
                int code = Integer.parseInt(args.get(0).trim());
                if (code == 66) { ret.put("status", "waiting"); call.resolve(ret); return; }
                if (code == 67) { ret.put("status", "scanned"); call.resolve(ret); return; }
                if (code == 65) { ret.put("status", "expired"); call.resolve(ret); return; }
                if (code != 0) { ret.put("status", "failed"); ret.put("message", args.size() > 4 ? args.get(4) : "登录失败（" + code + "）"); call.resolve(ret); return; }
                if (args.size() < 3) { ret.put("status", "failed"); ret.put("message", "登录成功但凭据解析失败"); call.resolve(ret); return; }
                String uin = capture("uin=(.+?)&service", args.get(2));
                String sigx = capture("ptsigx=(.+?)&s_url", args.get(2));
                if (uin == null || sigx == null) { ret.put("status", "failed"); ret.put("message", "登录成功但凭据解析失败"); call.resolve(ret); return; }
                String cookie = authorize(uin, sigx);
                String u = uinFromCookie(cookie);
                prefs().edit().putString("cookie", cookie).putString("uin", u).apply();
                pendingQrsig = "";
                ret.put("status", "done"); ret.put("loggedIn", true); ret.put("uin", u);
                call.resolve(ret);
            } catch (Exception e) {
                JSObject ret = new JSObject(); ret.put("status", "failed"); ret.put("message", "登录状态检查失败：" + e.getMessage()); call.resolve(ret);
            }
        }).start();
    }

    private String authorize(String uin, String sigx) throws Exception {
        String checkUrl = "https://ssl.ptlogin2.graph.qq.com/check_sig?uin=" + urlEncode(uin) + "&pttype=1&service=ptqrlogin&nodirect=0&ptsigx=" + urlEncode(sigx)
                + "&s_url=https%3A%2F%2Fgraph.qq.com%2Foauth2.0%2Flogin_jump&ptlang=2052&ptredirect=100&aid=716027609&daid=383"
                + "&j_later=0&low_login_hour=0&regmaster=0&pt_login_type=3&pt_aid=0&pt_aaid=16&pt_light=0&pt_3rd_aid=100497308";
        Resp check = request(checkUrl, "GET", mapOf("Referer", "https://xui.ptlogin2.qq.com/"), null, null);
        String sc = check.headers.get("set-cookie");
        String pSkey = null;
        if (sc != null) { Matcher m = Pattern.compile("p_skey=([^;]+)").matcher(sc); if (m.find()) pSkey = m.group(1); }
        if (pSkey == null || pSkey.isEmpty()) throw new Exception("换票失败：没拿到 p_skey（HTTP " + check.status + "）");
        String authUrl = "https://graph.qq.com/oauth2.0/authorize";
        String form = "response_type=code&client_id=100497308&redirect_uri=" + urlEncode("https://y.qq.com/portal/wx_redirect.html?login_type=1&surl=https://y.qq.com/")
                + "&scope=" + urlEncode("get_user_info,get_app_friends") + "&state=state&switch=&from_ptlogin=1&src=1&update_auth=1&openapi=1010_1030"
                + "&g_tk=" + hash33(pSkey, 5381) + "&auth_time=" + System.currentTimeMillis() + "&ui=" + java.util.UUID.randomUUID();
        Resp auth = request(authUrl, "POST", mapOf("Referer", "https://xui.ptlogin2.qq.com/", "Cookie", sc == null ? "" : sc), form, "application/x-www-form-urlencoded");
        String location = auth.headers.get("location");
        String code = location == null ? null : capture("code=(.+?)(?:&|$)", location);
        if (code == null) throw new Exception("换票失败：没拿到 code（HTTP " + auth.status + "）");
        JSONObject comm = new JSONObject();
        comm.put("ct", 24); comm.put("cv", 4747474); comm.put("format", "json"); comm.put("inCharset", "utf-8"); comm.put("outCharset", "utf-8");
        comm.put("notice", 0); comm.put("platform", "yqq.json"); comm.put("needNewCode", 1); comm.put("uin", "0"); comm.put("g_tk", 5381); comm.put("tmeLoginType", 2);
        JSONObject param = new JSONObject(); param.put("code", code);
        JSONObject req1 = new JSONObject(); req1.put("module", "QQConnectLogin.LoginServer"); req1.put("method", "QQLogin"); req1.put("param", param);
        JSONObject payload = new JSONObject(); payload.put("comm", comm); payload.put("req_1", req1);
        Resp lr = request("https://u.y.qq.com/cgi-bin/musicu.fcg", "POST", mapOf("Referer", "https://y.qq.com/"), payload.toString(), "application/json");
        JSONObject root = new JSONObject(new String(lr.data, StandardCharsets.UTF_8));
        JSONObject rq = root.optJSONObject("req_1");
        if (rq == null) throw new Exception("QQLogin 响应异常");
        if (rq.optInt("code", 0) != 0) throw new Exception("QQLogin 返回 code=" + rq.optInt("code"));
        JSONObject data = rq.optJSONObject("data");
        if (data == null) throw new Exception("QQLogin 响应异常");
        String musickey = data.optString("musickey", "");
        if (musickey.isEmpty()) throw new Exception("QQLogin 没返回 musickey");
        String musicid = data.has("musicid") ? String.valueOf(data.opt("musicid")) : data.optString("str_musicid", uin);
        StringBuilder sb = new StringBuilder();
        sb.append("uin=o").append(musicid).append("; qm_keyst=").append(musickey).append("; qqmusic_key=").append(musickey).append("; login_type=2");
        if (!data.optString("openid", "").isEmpty()) sb.append("; psrf_qqopenid=").append(data.optString("openid"));
        if (!data.optString("refresh_token", "").isEmpty()) sb.append("; psrf_qqrefresh_token=").append(data.optString("refresh_token"));
        if (!data.optString("access_token", "").isEmpty()) sb.append("; psrf_qqaccess_token=").append(data.optString("access_token"));
        return sb.toString();
    }

    private static List<String> parsePtui(String text) {
        List<String> out = new ArrayList<>();
        int s = text.indexOf('('), e = text.lastIndexOf(')');
        if (s < 0 || e <= s) return out;
        String inner = text.substring(s + 1, e);
        StringBuilder cur = new StringBuilder(); boolean q = false, esc = false;
        for (int i = 0; i < inner.length(); i++) {
            char ch = inner.charAt(i);
            if (esc) { cur.append(ch); esc = false; }
            else if (ch == '\\') esc = true;
            else if (ch == '\'') q = !q;
            else if (ch == ',' && !q) { out.add(cur.toString()); cur.setLength(0); }
            else cur.append(ch);
        }
        out.add(cur.toString());
        return out;
    }
    private static String capture(String pattern, String text) {
        Matcher m = Pattern.compile(pattern).matcher(text);
        return m.find() ? m.group(1) : null;
    }

    @PluginMethod
    public void status(PluginCall call) {
        JSObject ret = new JSObject();
        ret.put("loggedIn", hasLoginCookie(savedCookie()));
        ret.put("uin", savedUin());
        call.resolve(ret);
    }
    @PluginMethod
    public void logout(PluginCall call) {
        prefs().edit().remove("cookie").remove("uin").apply();
        JSObject ret = new JSObject(); ret.put("loggedIn", false); call.resolve(ret);
    }
    @PluginMethod
    public void setCookie(PluginCall call) {
        String raw = call.getString("cookie", "").trim();
        if (!hasLoginCookie(raw)) { call.reject("cookie 里没找到 qm_keyst / qqmusic_key"); return; }
        String u = uinFromCookie(raw);
        prefs().edit().putString("cookie", raw).putString("uin", u).apply();
        JSObject ret = new JSObject(); ret.put("loggedIn", true); ret.put("uin", u); call.resolve(ret);
    }

    private JSONObject qqPost(JSONObject payload, String cookie) throws Exception {
        Map<String, String> h = new HashMap<>();
        h.put("Referer", "https://y.qq.com/");
        h.put("User-Agent", MOBILE_UA);
        if (cookie != null && !cookie.isEmpty()) h.put("Cookie", cookie);
        Resp r = request("https://u6.y.qq.com/cgi-bin/musicu.fcg", "POST", h, payload.toString(), "application/json");
        if (r.status == 403) throw new Exception("Cookie 已失效（403），重新登录 QQ 音乐");
        return new JSONObject(new String(r.data, StandardCharsets.UTF_8));
    }

    @PluginMethod
    public void getPlayUrl(PluginCall call) {
        String mid = call.getString("mid", "");
        String mediaMid = call.getString("mediaMid", mid);
        if (mid == null || mid.isEmpty()) { call.reject("缺少歌曲 mid"); return; }
        String cookie = savedCookie();
        if (!hasLoginCookie(cookie)) { call.reject("未登录 QQ 音乐"); return; }
        String uin = savedUin();
        new Thread(() -> {
            try {
                String url = resolveVkey(mid, mediaMid, cookie, uin);
                JSObject ret = new JSObject(); ret.put("url", url); call.resolve(ret);
            } catch (Exception e) { call.reject(e.getMessage()); }
        }).start();
    }

    private String resolveVkey(String mid, String mediaMid, String cookie, String uin) throws Exception {
        String[][] candidates = {{"M800", "mp3"}, {"M500", "mp3"}, {"C400", "m4a"}};
        String lastMsg = "没拿到播放地址（可能是会员歌或 cookie 已失效）";
        for (String[] c : candidates) {
            String filename = c[0] + mediaMid + "." + c[1];
            JSONObject comm = new JSONObject();
            comm.put("cv", 4747474); comm.put("ct", 24); comm.put("format", "json"); comm.put("inCharset", "utf-8"); comm.put("outCharset", "utf-8");
            comm.put("notice", 0); comm.put("platform", "yqq.json"); comm.put("needNewCode", 1); comm.put("uin", uin);
            comm.put("g_tk_new_20200303", 5381); comm.put("g_tk", 5381);
            JSONObject param = new JSONObject();
            param.put("guid", guid()); param.put("songmid", new JSONArray().put(mid)); param.put("songtype", new JSONArray().put(0));
            param.put("uin", uin); param.put("loginflag", 1); param.put("platform", "20"); param.put("filename", new JSONArray().put(filename));
            JSONObject req1 = new JSONObject(); req1.put("module", "music.vkey.GetVkey"); req1.put("method", "UrlGetVkey"); req1.put("param", param);
            JSONObject payload = new JSONObject(); payload.put("comm", comm); payload.put("req_1", req1);
            JSONObject root = qqPost(payload, cookie);
            JSONObject r1 = root.optJSONObject("req_1");
            if (r1 == null) continue;
            JSONObject d = r1.optJSONObject("data");
            if (d != null) {
                JSONArray info = d.optJSONArray("midurlinfo");
                if (info != null && info.length() > 0) {
                    JSONObject i0 = info.optJSONObject(0);
                    String purl = i0 == null ? "" : i0.optString("purl", "");
                    if (!purl.isEmpty()) {
                        JSONArray sip = d.optJSONArray("sip");
                        String host = (sip != null && sip.length() > 0) ? sip.optString(0) : "https://ws.stream.qqmusic.qq.com/";
                        return host + purl;
                    }
                }
            }
            StringBuilder sb = new StringBuilder();
            if (r1.has("code")) sb.append("code=").append(r1.optInt("code")).append(" ");
            String msg = r1.optString("msg", "");
            if (!msg.isEmpty()) sb.append(msg).append(" ");
            String et = r1.optString("errtype", "");
            if (!et.isEmpty()) sb.append("errtype=").append(et).append(" ");
            if (d != null && d.has("retcode")) sb.append("retcode=").append(d.opt("retcode"));
            if (sb.length() > 0) lastMsg = "vkey 失败：" + sb.toString().trim();
        }
        throw new Exception(lastMsg);
    }

    @PluginMethod
    public void search(PluginCall call) {
        String q = call.getString("query", "").trim();
        if (q.isEmpty()) { call.reject("缺少搜索词"); return; }
        new Thread(() -> {
            try {
                JSONArray items = searchLegacy(q);
                if (items.length() == 0) items = searchSmartbox(q);
                JSObject ret = new JSObject(); ret.put("items", items); call.resolve(ret);
            } catch (Exception e) { call.reject("搜索失败：" + e.getMessage()); }
        }).start();
    }

    private JSONArray searchLegacy(String q) throws Exception {
        String url = "https://c.y.qq.com/soso/fcgi-bin/client_search_cp?w=" + urlEncode(q) + "&format=json&n=30&p=1";
        Resp r = request(url, "GET", mapOf("Referer", "https://y.qq.com/", "User-Agent", MOBILE_UA), null, null);
        JSONArray items = new JSONArray();
        if (r.status != 200) return items;
        JSONObject root = new JSONObject(new String(r.data, StandardCharsets.UTF_8));
        JSONObject d = root.optJSONObject("data");
        JSONObject song = d == null ? null : d.optJSONObject("song");
        JSONArray list = song == null ? null : song.optJSONArray("list");
        if (list == null) return items;
        for (int i = 0; i < list.length(); i++) {
            JSONObject x = list.optJSONObject(i);
            if (x == null) continue;
            String mid = x.optString("songmid", "");
            if (mid.isEmpty()) continue;
            int s320 = x.optInt("size320", 0), sogg = x.optInt("sizeogg", 0);
            if (s320 <= 0 && sogg <= 0) continue;
            String mediaMid = x.optString("strMediaMid", x.optString("media_mid", mid));
            StringBuilder artist = new StringBuilder();
            JSONArray singers = x.optJSONArray("singer");
            if (singers != null) for (int j = 0; j < singers.length(); j++) {
                JSONObject s = singers.optJSONObject(j);
                if (s == null) continue;
                if (artist.length() > 0) artist.append(" / ");
                artist.append(s.optString("name", ""));
            }
            JSONObject it = new JSONObject();
            it.put("name", x.optString("songname", "未知歌曲"));
            it.put("artist", artist.toString());
            it.put("mid", mid);
            it.put("mediaMid", mediaMid);
            items.put(it);
        }
        return items;
    }

    private JSONArray searchSmartbox(String q) throws Exception {
        String url = "https://c.y.qq.com/splcloud/fcgi-bin/smartbox_new.fcg?key=" + urlEncode(q) + "&format=json";
        Resp r = request(url, "GET", mapOf("Referer", "https://y.qq.com/", "User-Agent", MOBILE_UA), null, null);
        JSONArray items = new JSONArray();
        if (r.status != 200) return items;
        JSONObject root = new JSONObject(new String(r.data, StandardCharsets.UTF_8));
        JSONObject d = root.optJSONObject("data");
        JSONObject song = d == null ? null : d.optJSONObject("song");
        JSONArray list = song == null ? null : song.optJSONArray("itemlist");
        if (list == null) return items;
        for (int i = 0; i < list.length(); i++) {
            JSONObject x = list.optJSONObject(i);
            if (x == null) continue;
            String mid = x.optString("mid", "");
            if (mid.isEmpty()) continue;
            String name = x.optString("name", "未知歌曲");
            String mediaMid = mid;
            try {
                JSONArray lg = searchLegacy(name);
                for (int j = 0; j < lg.length(); j++) {
                    JSONObject it = lg.optJSONObject(j);
                    if (it != null && it.optString("mid").equals(mid)) { mediaMid = it.optString("mediaMid", mid); break; }
                }
            } catch (Exception ignored) {}
            JSONObject it = new JSONObject();
            it.put("name", name);
            it.put("artist", x.optString("singer", ""));
            it.put("mid", mid);
            it.put("mediaMid", mediaMid);
            items.put(it);
        }
        return items;
    }
}
