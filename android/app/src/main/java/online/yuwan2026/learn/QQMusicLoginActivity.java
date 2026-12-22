package online.yuwan2026.learn;

import android.app.Activity;
import android.os.Bundle;
import android.webkit.WebView;
import android.webkit.WebViewClient;

/** App 内 QQ 音乐登录页（同 App WebView 数据存储，登录态不出 App）。 */
public class QQMusicLoginActivity extends Activity {
    @Override
    protected void onCreate(Bundle savedInstanceState) {
        super.onCreate(savedInstanceState);
        WebView wv = new WebView(this);
        wv.getSettings().setJavaScriptEnabled(true);
        wv.getSettings().setDomStorageEnabled(true);
        wv.setWebViewClient(new WebViewClient());
        wv.setFocusable(true); wv.requestFocus();
        wv.loadUrl("https://y.qq.com/n/ryqq_v2/profile/like/playlist");
        setContentView(wv);
    }
}
