/** @type {import('@capacitor/cli').CapacitorConfig} */
const config = {
  appId: 'online.yuwan2026.learn',
  appName: 'Curio',
  webDir: 'www',
  // 本地打包模式（当前）：四页 HTML 打进 App，离线可开、版本冻结为 2026-12-21 版；
  // 缺点：新卡片要重新打包才有。音乐 mp3 走远程流式，不占 IPA 体积。
  // 远程模式（备选）：取消下面 server.url 注释，App 直接开线上 learn-all.html，
  // 卡片永远最新，但没网打不开、且线上改版会直接影响 App。
  server: {
    // url: 'https://dl.yuwan2026.online/learn-all.html',
    allowNavigation: ['dl.yuwan2026.online'],
  },
  ios: {
    // never: WebView 顶到状态栏下，页面用 env(safe-area-inset-top) 自己控制，
    // 避免 automatic 内边距 + 页面 padding 双重叠加大白块；顶框保持透明
    contentInset: 'never',
    backgroundColor: '#f5f5f7',
  },
  android: {
    allowMixedContent: true,
  },
  plugins: {
    SplashScreen: {
      launchShowDuration: 600,
      backgroundColor: '#f5f5f7',
      showSpinner: false,
    },
    StatusBar: {
      style: 'DEFAULT',
      overlaysWebView: true,
    },
  },
};

module.exports = config;
