package online.yuwan2026.learn;

import android.content.Context;
import android.content.SharedPreferences;
import android.webkit.CookieManager;
import org.json.JSONArray;
import org.json.JSONObject;
import java.io.BufferedReader;
import java.io.InputStreamReader;
import java.io.OutputStream;
import java.net.HttpURLConnection;
import java.net.URL;
import java.nio.charset.StandardCharsets;
import com.getcapacitor.JSObject;
import com.getcapacitor.Plugin;
import com.getcapacitor.PluginCall;
import com.getcapacitor.PluginMethod;
import com.getcapacitor.annotation.CapacitorPlugin;

/**
 * Android 版 QQ 音乐流播插件：与 iOS QQMusicPlugin 保持同样的 JS 接口。
 * 登录：打开 QQ 音乐网页登录页，用户扫码/密码登录完成后抓 qm_keyst / qqmusic_key cookie。
 * 播放：用 cookie 调 QQ musicu.fcg 取 vkey，返回直链给网页 Audio 播放。
 */
@CapacitorPlugin(name = "QQMusic")
public class QQMusicPlugin extends Plugin {
    private Context ctx() { return getContext(); }
    private SharedPreferences prefs() { return ctx().getSharedPreferences("curio_qq", Context.MODE_PRIVATE); }

    private String savedCookie() { return prefs().getString("cookie", ""); }
    private String savedUin() { return prefs().getString("uin", "0"); }

    private boolean captureCookies() {
        CookieManager cm = CookieManager.getInstance();
        String url = "https://y.qq.com/";
        String all = cm.getCookie(url);
        if (all == null) all = "";
        String qm = cm.getCookie("https://u6.y.qq.com/");
        if (qm != null) all += "; " + qm;
        if (all.isEmpty()) return false;
        String header = all;
        boolean logged = header.contains("qm_keyst=") || header.contains("qqmusic_key=");
        if (logged) {
            String uin = "0";
            for (String part : header.split(";\\s*")) {
                int i = part.indexOf('=');
                if (i <= 0) continue;
                String k = part.substring(0, i), v = part.substring(i + 1);
                if (k.equals("uin")) uin = v.replace("o", "");
            }
            prefs().edit().putString("cookie", header).putString("uin", uin).apply();
        }
        return logged;
    }

    @PluginMethod
    public void status(PluginCall call) {
        boolean fresh = captureCookies();
        boolean has = fresh || !savedCookie().isEmpty();
        JSObject ret = new JSObject();
        ret.put("loggedIn", has);
        ret.put("uin", savedUin());
        call.resolve(ret);
    }

    @PluginMethod
    public void login(PluginCall call) {
        // 同 App WebView 打开 QQ 音乐登录页；用户登录后返回，status() 会抓到 cookie
        Context c = ctx();
        try {
            android.content.Intent i = new android.content.Intent(c, QQMusicLoginActivity.class);
            i.addFlags(android.content.Intent.FLAG_ACTIVITY_NEW_TASK);
            c.startActivity(i);
        } catch (Exception e) {
            call.reject("无法打开登录页: " + e.getMessage());
            return;
        }
        // 轮询等待登录完成，最长 5 分钟
        new Thread(() -> {
            long deadline = System.currentTimeMillis() + 300000L;
            while (System.currentTimeMillis() < deadline) {
                if (captureCookies()) {
                    JSObject ret = new JSObject();
                    ret.put("loggedIn", true);
                    ret.put("uin", savedUin());
                    call.resolve(ret);
                    return;
                }
                try { Thread.sleep(1000); } catch (InterruptedException ignored) {}
            }
            JSObject ret = new JSObject();
            ret.put("loggedIn", !savedCookie().isEmpty());
            ret.put("uin", savedUin());
            call.resolve(ret);
        }).start();
    }

    @PluginMethod
    public void getPlayUrl(PluginCall call) {
        String mid = call.getString("mid", "");
        String mediaMid = call.getString("mediaMid", mid);
        if (mid == null || mid.isEmpty()) { call.reject("缺少歌曲 mid"); return; }
        if (!captureCookies() && savedCookie().isEmpty()) { call.reject("未登录QQ音乐"); return; }
        final String cookie = savedCookie(), uin = savedUin();
        new Thread(() -> {
            try {
                String[] candidates = { "C400" + mediaMid + ".m4a", "M500" + mediaMid + ".mp3", "C400" + mid + ".m4a" };
                for (String fn : candidates) {
                    String url = fetchVkey(mid, fn, cookie, uin);
                    if (url != null && !url.isEmpty()) {
                        JSObject ret = new JSObject();
                        ret.put("url", url);
                        call.resolve(ret);
                        return;
                    }
                }
                call.reject("没拿到播放地址（会员可能到期或登录失效）");
            } catch (Exception e) {
                call.reject("取播放地址失败: " + e.getMessage());
            }
        }).start();
    }

    private String fetchVkey(String mid, String filename, String cookie, String uin) throws Exception {
        JSONObject comm = new JSONObject();
        comm.put("cv", 4747474); comm.put("ct", 24); comm.put("format", "json");
        comm.put("inCharset", "utf-8"); comm.put("outCharset", "utf-8");
        comm.put("notice", 0); comm.put("platform", "yqq.json"); comm.put("needNewCode", 1);
        comm.put("uin", uin); comm.put("g_tk_new_20200303", 5381); comm.put("g_tk", 5381);
        JSONObject param = new JSONObject();
        param.put("guid", "1234567890");
        param.put("songmid", new JSONArray().put(mid));
        param.put("songtype", new JSONArray().put(0));
        param.put("uin", uin); param.put("loginflag", 1); param.put("platform", "20");
        param.put("filename", new JSONArray().put(filename));
        JSONObject req1 = new JSONObject();
        req1.put("module", "music.vkey.GetVkey"); req1.put("method", "UrlGetVkey"); req1.put("param", param);
        JSONObject root = new JSONObject(); root.put("comm", comm); root.put("req_1", req1);

        URL u = new URL("https://u6.y.qq.com/cgi-bin/musicu.fcg");
        HttpURLConnection c = (HttpURLConnection) u.openConnection();
        c.setRequestMethod("POST"); c.setConnectTimeout(12000); c.setReadTimeout(15000);
        c.setRequestProperty("Content-Type", "application/json");
        c.setRequestProperty("Referer", "https://y.qq.com/");
        c.setRequestProperty("User-Agent", "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1");
        c.setRequestProperty("Cookie", cookie);
        c.setDoOutput(true);
        try (OutputStream os = c.getOutputStream()) { os.write(root.toString().getBytes(StandardCharsets.UTF_8)); }
        StringBuilder sb = new StringBuilder();
        try (BufferedReader br = new BufferedReader(new InputStreamReader(c.getInputStream(), StandardCharsets.UTF_8))) {
            String line; while ((line = br.readLine()) != null) sb.append(line);
        }
        JSONObject res = new JSONObject(sb.toString());
        JSONObject d = res.getJSONObject("req_1").getJSONObject("data");
        JSONArray infos = d.getJSONArray("midurlinfo");
        if (infos.length() == 0) return null;
        String purl = infos.getJSONObject(0).optString("purl", "");
        if (purl == null || purl.isEmpty()) return null;
        String sip = "https://ws.stream.qqmusic.qq.com/";
        JSONArray sips = d.optJSONArray("sip");
        if (sips != null && sips.length() > 0) sip = sips.getString(0);
        return sip + purl;
    }
}
