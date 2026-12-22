/** @type {import('@capacitor/cli').CapacitorConfig} */
const config = {
  appId: 'online.yuwan2026.learn',
  appName: 'Curio',
  webDir: 'www',
  // 实时更新模式（v1.3）：App 启动先拉 dl.yuwan2026.online 最新 learn 页面，
  // 成功就用服务器版（新卡片不用重打包），失败/没网用包内页兜底。
  // loader 在 www 各页头部 curio-realtime 脚本；下拉刷新也拉服务器最新。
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
