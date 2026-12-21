# 学习库 App（可自签 IPA 工程）

2026-12-21 网页版冻结打包，线上网页版不受影响。

## 结构
- `www/` 本地打包四页（全部/奶龙/小鱼/DSH）+ 图标，入口 index.html（=全部页）
- 音乐 mp3 远程流式（dl.yuwan2026.online），不占 IPA 体积
- 震动：@capacitor/haptics，点击球中震、按钮轻震（网页版做不到，App 内生效）
- 后台音频：Info.plist UIBackgroundModes=audio + AppDelegate AVAudioSession .playback，退出继续放
- 灵动岛歌名：网页 MediaMetadata 已设置

## 本地 vs 远程
- 本地（当前）：离线可开、版本冻结；新卡片要重新打包
- 远程：capacitor.config.js 取消 server.url 注释，卡片永远最新；没网打不开、线上改版直接影响 App

## 出 IPA（无 Mac）
1. 把本目录推到 GitHub 仓库（不要带 node_modules）
2. Actions 里手动运行 Build unsigned IPA
3. 下载 artifact learn-app-unsigned.ipa，用自己的证书/工具自签安装

## 后续 App 版（另开，不影响此版）
登录注册、设置、个人中心、点赞收藏同步、分类筛选、推送、详情页、评论、分享、离线缓存。

## APK（安卓直接装）
- android/ Capacitor Android 工程，图标已换，震动权限 VIBRATE 已加
- 本机无 Java 无法本地编；推 GitHub 后 Actions 运行 Build APK，
  下载 app-debug.apk（debug 签名）安卓机直接安装
- 安卓后台音频：WebView 切后台可能被系统暂停，需前台服务插件，后续 App 版补
