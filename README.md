# ImmichFrame iOS（自制壳客户端）

官方 ImmichFrame 没有 iOS 客户端：App Store 版要求 iOS 17.6，且原生苹果版仓库（ImmichFrame_Apple）闭源无法自行编译。官方安卓客户端（ImmichFrame_Android）本质上是一个**系统 WebView 套壳**——真正的相册界面由 ImmichFrame 服务端自带的网页版提供。本仓库就是它的 iOS 等价物：原生 Swift + WKWebView，无第三方依赖。

## 功能（逐项对齐安卓版 WebView 模式）

- 全屏 WKWebView 加载 ImmichFrame 服务端网页，黑底、隐藏状态栏
- 屏幕常亮（前台期间禁止自动锁屏，对应安卓 FLAG_KEEP_SCREEN_ON）
- **自愈引擎（v1.1.0）**：
  - 导航级失败（连不上 / 超时 / 网关 5xx）→ 退避自动重试 5s → 10s → 30s（循环），错误页带"立即重试""打开设置"按钮
  - **服务器冷启动卡住自愈**：页面已打开但照片接口尚未就绪（HTTP 已通、数据拉不到）时，注入 JS 探针统计页面内请求成败，连续两轮判定失败后自动整页重载，直到服务端恢复——无需再手动刷新
  - 导航 20 秒无响应主动打断（WKWebView 并不理会 `URLRequest.timeoutInterval`，系统级要等 60 秒才报错）
  - 网页内容进程被系统回收（老设备内存紧张）→ 3 秒后自动重载，防白屏卡死
- 每次加载绕过本地缓存（对应安卓 LOAD_NO_CACHE）
- 认证密钥自动追加 `?authsecret=xxx`（对应安卓 loadSettings）
- 站外链接交给 Safari 打开（对应安卓 WebViewClient）
- 深链 `immichframe://open`：拉起/重载页面，供手机上的 launchd 看门狗用 `uiopen immichframe://open` 在 NAS 恢复后自动唤回相框（对应安卓 immichframe://open）
- 进入设置：相框画面下拉，或双指长按 1 秒（对应安卓下拉手势）
- Info.plist 放开 ATS，支持 `http://192.168.x.x` 这类明文 NAS 地址

## 构建（无需 Mac，GitHub Actions 免费云编译）

1. 在 GitHub 新建一个**公开**仓库，把本目录推上去（workflow 已就位：`.github/workflows/build.yml`）。
2. Actions 页面自动开始构建（也可手动 Run workflow），成功后在 run 详情页下载 artifact `ImmichFrame-ipa`（未签名 IPA，用 ldid 假签）。
3. 产物部署目标 iOS 15.0，老设备可用。

## 安装（TrollStore）

本机（6s Plus / iOS 15.8.4）已装 TrollStore Lite。把 IPA 推到手机后用 trollstorehelper 安装：

```sh
scp -i ~/.ssh/nasframe_key ImmichFrame.ipa mobile@<手机IP>:/var/mobile/Documents/
ssh -i ~/.ssh/nasframe_key mobile@<手机IP> \
  "PATH=/var/jb/usr/bin:$PATH /var/jb/Applications/TrollStoreLite.app/trollstorehelper install /var/mobile/Documents/ImmichFrame.ipa && uicache -a"
```

（手机端 deb 包应用目录在 /var/jb/Applications 下，如路径不同以实际为准。）

## 使用

1. 首次启动自动进入设置页，填 ImmichFrame 服务端地址（手机浏览器能打开相框页面的那个地址）和可选认证密钥，点保存。
2. NAS 关机时显示报错页并自动重试；配合 nasframe 看门狗（launchd + curl 探测 + uiopen）实现 NAS 开关机自动切换相框/时钟。

## 目录

- `project.yml` — XcodeGen 工程规格（CI 上用 xcodegen 生成 .xcodeproj）
- `Sources/` — Swift 源码（4 个文件，无依赖）
- `Resources/` — 图标（取自 ImmichFrame 官方 design/AppIcon.png，GPL-3.0）
- `.github/workflows/build.yml` — macOS runner 云编译流水线

## 更新日志

### v1.1.0

- **修复**：Info.plist 放开 ATS（`NSAllowsArbitraryLoads`），纯 `http://` 的 NAS 地址不再被 iOS 拦截（此前会报错误码 -1022）。
- **新增**：服务器冷启动自愈——页面已打开但照片接口尚未就绪时，JS 探针统计页面内请求成败，连续两轮失败自动整页重载，不再卡住几分钟等人手动刷新。
- **新增**：导航失败退避重试 5s → 10s → 30s；网关 5xx（如 nginx 502）按"服务未就绪"处理，不再把网关错误页当相框展示。
- **新增**：20 秒加载超时主动打断（WKWebView 忽略 `URLRequest.timeoutInterval`，实际要等 60 秒）。
- **新增**：网页内容进程被系统回收后 3 秒自动重载，防老设备内存紧张白屏。
- **新增**：错误页"立即重试""打开设置"按钮（WKWebView messageHandler 实现，无第三方依赖）。
