package online.yuwan2026.learn;

import android.content.Context;
import android.util.Base64;
import com.getcapacitor.JSObject;
import com.getcapacitor.Plugin;
import com.getcapacitor.PluginCall;
import com.getcapacitor.PluginMethod;
import com.getcapacitor.annotation.CapacitorPlugin;

import java.io.BufferedInputStream;
import java.io.File;
import java.io.FileInputStream;
import java.io.IOException;
import java.io.OutputStream;
import java.net.HttpURLConnection;
import java.net.InetAddress;
import java.net.ServerSocket;
import java.net.Socket;
import java.net.URL;
import java.nio.charset.StandardCharsets;

/**
 * Android 版 QQ 音频流代理：带 Referer 下载 QQ 音频到应用缓存，再用本机 http://127.0.0.1:port/ 提供给 WebView <audio> 播放。
 */
@CapacitorPlugin(name = "QQStream")
public class QQStreamPlugin extends Plugin {
    private static final String UA = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1";
    private LocalServer server;

    private File cacheDir() {
        File dir = new File(getContext().getCacheDir(), "QQAudio");
        if (!dir.exists()) dir.mkdirs();
        return dir;
    }

    private LocalServer ensureServer() {
        if (server == null) {
            server = new LocalServer(cacheDir());
            server.start();
        }
        return server;
    }

    @PluginMethod
    public void prefetch(PluginCall call) {
        String urlStr = call.getString("url", "");
        if (urlStr.isEmpty()) { call.reject("缺少 url"); return; }
        String key = call.getString("key", "");
        if (key == null || key.isEmpty()) key = String.valueOf(System.currentTimeMillis());
        key = key.replace("/", "_");
        final String fkey = key;
        new Thread(() -> {
            try {
                File file = download(urlStr, fkey);
                LocalServer srv = ensureServer();
                String url = srv.urlFor(file.getName());
                JSObject ret = new JSObject(); ret.put("path", url); ret.put("url", url); call.resolve(ret);
            } catch (Exception e) { call.reject("音频下载失败：" + e.getMessage()); }
        }).start();
    }

    private File download(String urlStr, String key) throws Exception {
        File dir = cacheDir();
        String ext = urlStr.contains(".m4a") ? "m4a" : (urlStr.contains(".flac") ? "flac" : "mp3");
        File dest = new File(dir, key + "." + ext);
        if (dest.exists() && dest.length() > 10000) return dest;
        if (dest.exists()) dest.delete();
        HttpURLConnection c = (HttpURLConnection) new URL(urlStr).openConnection();
        c.setConnectTimeout(15000); c.setReadTimeout(30000);
        c.setRequestProperty("Referer", "https://y.qq.com/");
        c.setRequestProperty("User-Agent", UA);
        int status = c.getResponseCode();
        if (status >= 400) throw new Exception("音频请求 HTTP " + status);
        try (java.io.InputStream in = c.getInputStream(); java.io.FileOutputStream out = new java.io.FileOutputStream(dest)) {
            in.transferTo(out);
        }
        return dest;
    }

    @PluginMethod
    public void clearCache(PluginCall call) {
        File dir = cacheDir();
        File[] files = dir.listFiles();
        if (files != null) for (File f : files) f.delete();
        JSObject ret = new JSObject(); ret.put("ok", true); call.resolve(ret);
    }

    @Override
    protected void handleOnDestroy() {
        super.handleOnDestroy();
        if (server != null) server.stop();
    }

    /** 极简本机 HTTP 文件服务器（支持 Range，单线程可并发处理）。 */
    static class LocalServer {
        private final File root;
        private ServerSocket socket;
        private volatile int port = 0;
        private volatile boolean running = true;

        LocalServer(File root) { this.root = root; }

        void start() {
            try {
                socket = new ServerSocket(0, 50, InetAddress.getByName("127.0.0.1"));
                port = socket.getLocalPort();
                Thread t = new Thread(() -> {
                    while (running) {
                        try {
                            Socket s = socket.accept();
                            new Thread(() -> handle(s)).start();
                        } catch (IOException e) { if (!running) break; }
                    }
                });
                t.setDaemon(true); t.start();
            } catch (IOException e) { port = 0; }
        }
        void stop() { running = false; try { if (socket != null) socket.close(); } catch (IOException ignored) {} }
        int port() { return port; }
        String urlFor(String name) {
            return "http://127.0.0.1:" + port + "/" + name;
        }
        private void handle(Socket s) {
            try (Socket sock = s) {
                BufferedInputStream in = new BufferedInputStream(sock.getInputStream());
                StringBuilder sb = new StringBuilder();
                int b, last = 0, last2 = 0;
                while ((b = in.read()) != -1) {
                    sb.append((char) b);
                    if (b == '\n' && last == '\r' && last2 == '\n') break;
                    last2 = last; last = b;
                }
                String header = sb.toString();
                String first = header.split("\r\n", -1)[0];
                String path = "/";
                if (first.contains(" ")) { String[] p = first.split(" "); if (p.length > 1) path = p[1]; }
                String name = new File(path).getName();
                File file = new File(root, name);
                if (!file.exists() || !file.isFile()) {
                    send(sock, "HTTP/1.1 404 Not Found\r\nContent-Length: 9\r\nConnection: close\r\n\r\nnot found".getBytes(StandardCharsets.UTF_8));
                    return;
                }
                long total = file.length();
                long start = 0, end = total - 1;
                String status = "200 OK";
                int ri = header.toLowerCase().indexOf("range:");
                if (ri >= 0) {
                    String line = header.substring(ri).split("\r\n", 2)[0];
                    String v = line.substring(line.indexOf('=') + 1).trim();
                    String[] parts = v.split("-", -1);
                    try { if (!parts[0].isEmpty()) start = Long.parseLong(parts[0]); } catch (Exception ignored) {}
                    try { if (parts.length > 1 && !parts[1].isEmpty()) end = Math.min(Long.parseLong(parts[1]), total - 1); } catch (Exception ignored) {}
                    status = "206 Partial Content";
                }
                long len = end - start + 1;
                String h = "HTTP/1.1 " + status + "\r\nContent-Type: audio/mpeg\r\nAccept-Ranges: bytes\r\nContent-Length: " + len + "\r\n"
                        + (status.startsWith("206") ? "Content-Range: bytes " + start + "-" + end + "/" + total + "\r\n" : "") + "Connection: close\r\n\r\n";
                OutputStream out = sock.getOutputStream();
                out.write(h.getBytes(StandardCharsets.UTF_8));
                try (FileInputStream fis = new FileInputStream(file)) {
                    fis.skip(start);
                    byte[] buf = new byte[65536]; long left = len;
                    while (left > 0) {
                        int r = fis.read(buf, 0, (int) Math.min(buf.length, left));
                        if (r <= 0) break;
                        out.write(buf, 0, r); left -= r;
                    }
                }
                out.flush();
            } catch (Exception ignored) {}
        }
        private static void send(Socket s, byte[] data) { try { s.getOutputStream().write(data); s.getOutputStream().flush(); } catch (Exception ignored) {} }
    }
}
