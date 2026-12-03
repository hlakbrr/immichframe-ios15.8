import UIKit
import WebKit

/// 对齐安卓 MainActivity 的 WebView 模式（useWebView=true，安卓默认值）：
/// 全屏 WKWebView 加载 ImmichFrame 服务端网页，黑底、常亮。
///
/// 自愈引擎（v1.1.0 新增）——解决“服务器刚启动、HTTP 已通但照片接口尚未就绪，
/// 页面卡住几分钟不恢复”的问题：
///   1. 导航级失败（连不上 / 超时 / 网关 5xx）→ 退避重试 5s → 10s → 30s（循环）
///   2. 页面已打开但接口/图片持续失败 → 注入 JS 探针统计页面内请求成败，
///      连续两轮（约 30 秒）判定失败后自动整页重载，直到服务端恢复
///   3. 导航 20 秒无响应 → 主动打断并按失败处理（WKWebView 并不理会
///      URLRequest.timeoutInterval，实测要等系统级 60 秒才报错）
///   4. 网页内容进程被系统回收（老设备内存紧张）→ 自动重载，防白屏
final class FrameViewController: UIViewController {

    // MARK: - 自愈引擎参数

    /// 导航失败退避序列（走完后按最后一档循环）
    private static let backoffDelays: [TimeInterval] = [5, 10, 30]
    /// 页面已打开时的心跳检测周期（秒）
    private static let heartbeatInterval: TimeInterval = 15
    /// 判定“最近持续失败”所需的失败请求数（60 秒窗口内）
    private static let recentFailureThreshold = 3
    /// 连续判定失败多少轮才整页重载（防偶发抖动误重载）
    private static let reloadStrikes = 2
    /// 导航无响应打断阈值（秒）
    private static let loadTimeout: TimeInterval = 20

    private var webView: WKWebView!
    private var retryTimer: Timer?
    private var heartbeatTimer: Timer?
    private var loadTimeoutTimer: Timer?

    /// 连续导航失败次数（决定退避档位；页面成功 commit 后清零）
    private var consecutiveFailures = 0
    /// 心跳连续判定“页面不可用”的轮数
    private var apiFailureStrikes = 0
    /// 最近一次整页导航是否已成功 commit（心跳只在这种状态下工作）
    private var pageLoadedOK = false
    /// 下一个 commit 是本地错误页/提示页（loadHTMLString）：
    /// 它不代表服务器连通，不能清零退避计数
    private var suppressNextCommitReset = false

    // MARK: - 生命周期

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        AppDelegate.frameVC = self

        let configuration = WKWebViewConfiguration()

        // JS 探针：统计页面内 fetch / XHR / <img> / <video> 的成败，
        // 供心跳判断“页面已打开但数据一直拉不到”的场景（服务器冷启动）
        let userController = WKUserContentController()
        userController.addUserScript(
            WKUserScript(
                source: Self.probeInstallScript,
                injectionTime: .atDocumentStart,
                forMainFrameOnly: true
            )
        )
        // 错误页上的按钮回调
        userController.add(self, name: "retryNow")
        userController.add(self, name: "openSettings")
        configuration.userContentController = userController

        webView = WKWebView(frame: view.bounds, configuration: configuration)
        webView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        webView.backgroundColor = .black
        webView.isOpaque = false
        webView.scrollView.isScrollEnabled = false
        webView.scrollView.bounces = false
        webView.navigationDelegate = self
        view.addSubview(webView)

        // 下拉进设置（对齐安卓 SwipeRefreshLayout）
        let swipeDown = UISwipeGestureRecognizer(target: self, action: #selector(openSettings))
        swipeDown.direction = .down
        view.addGestureRecognizer(swipeDown)

        // 双指长按 1 秒进设置（备用手势，防止网页吃掉下拉）
        let longPress = UILongPressGestureRecognizer(target: self, action: #selector(openSettings))
        longPress.numberOfTouchesRequired = 2
        longPress.minimumPressDuration = 1.0
        view.addGestureRecognizer(longPress)

        if Settings.serverURL == nil {
            openSettings()
        } else {
            loadFrame()
        }
    }

    deinit {
        retryTimer?.invalidate()
        heartbeatTimer?.invalidate()
        loadTimeoutTimer?.invalidate()
    }

    /// 看门狗 uiopen 拉起时调用：已配置则重载页面（NAS 恢复后自动回到相框）
    func handleDeepLink() {
        if Settings.serverURL == nil {
            openSettings()
        } else {
            loadFrame()
        }
    }

    // MARK: - 加载

    func loadFrame() {
        retryTimer?.invalidate()
        retryTimer = nil
        heartbeatTimer?.invalidate()
        heartbeatTimer = nil
        loadTimeoutTimer?.invalidate()
        loadTimeoutTimer = nil
        apiFailureStrikes = 0
        pageLoadedOK = false
        suppressNextCommitReset = false

        guard let url = Settings.authenticatedURL() else {
            showSettingsHint()
            return
        }

        let request = URLRequest(url: url,
                                 cachePolicy: .reloadIgnoringLocalCacheData,
                                 timeoutInterval: 15)
        webView.load(request)

        // WKWebView 不理会 URLRequest.timeoutInterval：自己看表，
        // 20 秒还没 commit 就按失败处理，退避重试
        loadTimeoutTimer = Timer.scheduledTimer(withTimeInterval: Self.loadTimeout, repeats: false) { [weak self] _ in
            guard let self = self, !self.pageLoadedOK else { return }
            self.handleLoadFailure(code: -1001,
                                   description: "加载超时（\(Int(Self.loadTimeout)) 秒无响应）")
        }

        // 心跳：页面打开后周期性检查接口/图片是否拉得到，持续失败则整页重载自愈
        heartbeatTimer = Timer.scheduledTimer(withTimeInterval: Self.heartbeatInterval, repeats: true) { [weak self] _ in
            self?.heartbeatTick()
        }
    }

    // MARK: - 心跳自愈（页面已打开但数据拉不到的场景）

    /// 从页面读取探针统计：总请求数 / 失败数 / 最近 60 秒内请求数 / 最近失败数
    private static let probeSummaryJS = #"""
    (window.__ifProbe && window.__ifProbe.events) ? JSON.stringify({
      total: window.__ifProbe.events.length,
      failed: window.__ifProbe.events.filter(function(e) { return e.failed === 1; }).length,
      recentTotal: window.__ifProbe.events.filter(function(e) { return Date.now() - e.t < 60000; }).length,
      recentFailed: window.__ifProbe.events.filter(function(e) { return Date.now() - e.t < 60000 && e.failed === 1; }).length
    }) : null
    """#

    @objc private func heartbeatTick() {
        guard pageLoadedOK else { return }
        webView.evaluateJavaScript(Self.probeSummaryJS) { [weak self] result, _ in
            guard let self = self, self.pageLoadedOK else { return }
            guard let json = result as? String,
                  let data = json.data(using: .utf8),
                  let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
                return // 探针不可用（页面异常/进程刚回收），本轮跳过
            }
            self.evaluateProbeResult(
                total: obj["total"] as? Int ?? 0,
                failed: obj["failed"] as? Int ?? 0,
                recentTotal: obj["recentTotal"] as? Int ?? 0,
                recentFailed: obj["recentFailed"] as? Int ?? 0
            )
        }
    }

    private func evaluateProbeResult(total: Int, failed: Int, recentTotal: Int, recentFailed: Int) {
        // 有“成功”的证据（最近窗口内全部成功，或历史上成功过）→ 页面在正常工作
        if recentFailed == 0 && recentTotal > 0 {
            apiFailureStrikes = 0
            return
        }
        if recentFailed == 0 && failed < total {
            apiFailureStrikes = 0
            return
        }
        if recentFailed == 0 && failed == 0 {
            apiFailureStrikes = 0
            return
        }

        // 两类“卡死”特征：
        // A. 自上次整页加载以来没有任何成功请求 —— 页面从未真正工作过
        //    （服务器冷启动时打开客户端的典型状态）
        let neverWorked = total >= 2 && failed == total
        // B. 最近 60 秒内持续失败 —— 页面原本正常，服务端中途出问题
        let recentlyBroken = recentFailed >= Self.recentFailureThreshold

        guard neverWorked || recentlyBroken else { return }

        apiFailureStrikes += 1
        if apiFailureStrikes >= Self.reloadStrikes {
            apiFailureStrikes = 0
            // 整页重载自愈；若服务端仍未就绪会再次被判失败，循环重载直到恢复
            loadFrame()
        }
    }

    /// 注入到页面的探针：挂钩 fetch / XMLHttpRequest，监听 <img>/<video> 加载事件，
    /// 记录每次请求的时间与成败；12 秒仍未完成的请求先按失败计（比心跳早一步），
    /// 之后若真正完成且成功，会撤销超时标记，避免误判加载慢的大图。
    private static let probeInstallScript = #"""
    (function() {
      if (window.__ifProbe) return;
      var s = { events: [] };
      window.__ifProbe = s;
      function cap() { if (s.events.length > 400) s.events.splice(0, s.events.length - 400); }
      function push(failed, settled) {
        s.events.push({ t: Date.now(), failed: failed ? 1 : 0, settled: settled ? 1 : 0 });
        cap();
      }
      try {
        var origFetch = window.fetch;
        if (origFetch) {
          window.fetch = function(input) {
            var entry = { t: Date.now(), failed: 0, settled: 0 };
            s.events.push(entry); cap();
            return origFetch.apply(this, arguments).then(function(res) {
              entry.settled = 1;
              if (!res || res.status >= 400) entry.failed = 1;
              return res;
            }, function(err) {
              entry.settled = 1; entry.failed = 1;
              throw err;
            });
          };
        }
      } catch (e) {}
      try {
        var origOpen = XMLHttpRequest.prototype.open;
        var origSend = XMLHttpRequest.prototype.send;
        XMLHttpRequest.prototype.open = function(method, url) {
          this.__ifEntry = { t: Date.now(), failed: 0, settled: 0 };
          s.events.push(this.__ifEntry); cap();
          return origOpen.apply(this, arguments);
        };
        XMLHttpRequest.prototype.send = function() {
          var xhr = this;
          var entry = xhr.__ifEntry;
          if (!entry) { return origSend.apply(this, arguments); }
          xhr.addEventListener('loadend', function() {
            entry.settled = 1;
            if (xhr.status === 0 || xhr.status >= 400) entry.failed = 1;
          });
          return origSend.apply(this, arguments);
        };
      } catch (e) {}
      setInterval(function() {
        var now = Date.now();
        for (var i = 0; i < s.events.length; i++) {
          var e = s.events[i];
          if (!e.settled && now - e.t > 12000) { e.settled = 1; e.failed = 1; e.timeout = 1; }
          else if (e.settled && e.timeout && e.failed) { e.settled = 0; e.failed = 0; e.timeout = 0; }
        }
      }, 1000);
      document.addEventListener('error', function(ev) {
        var t = ev.target;
        if (t && (t.tagName === 'IMG' || t.tagName === 'VIDEO')) push(1, 1);
      }, true);
      document.addEventListener('load', function(ev) {
        var t = ev.target;
        if (t && (t.tagName === 'IMG' || t.tagName === 'VIDEO')) push(0, 1);
      }, true);
    })();
    """#

    // MARK: - 错误处理（对齐安卓 error_page.html + 退避自动重试）

    private static func backoffDelay(afterFailures count: Int) -> TimeInterval {
        guard count > 0 else { return backoffDelays[0] }
        let index = min(count - 1, backoffDelays.count - 1)
        return backoffDelays[index]
    }

    private func handleLoadFailure(code: Int, description: String) {
        pageLoadedOK = false
        heartbeatTimer?.invalidate()
        heartbeatTimer = nil
        loadTimeoutTimer?.invalidate()
        loadTimeoutTimer = nil

        consecutiveFailures += 1
        let nextDelay = Self.backoffDelay(afterFailures: consecutiveFailures)

        let safeDescription = description
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
        let html = """
        <!DOCTYPE html>
        <html lang="zh">
        <head><meta name="viewport" content="width=device-width, initial-scale=1.0">
        <style>
            body { background-color: #121212; color: #fff; font-family: -apple-system, sans-serif;
                   padding: 20px; text-align: center; }
            h2 { color: #ff5555; }
            .details { margin-top: 20px; font-size: 14px; color: #bbb; }
            .actions { margin-top: 28px; }
            button { background: #2a2a2a; color: #fff; border: 1px solid #555; border-radius: 8px;
                     padding: 12px 24px; font-size: 16px; margin: 0 8px; }
        </style></head>
        <body>
            <h2>连不上服务器</h2>
            <p>无法加载相框页面。请检查 NAS 是否开机、ImmichFrame 服务端是否在运行。</p>
            <p>\(Int(nextDelay)) 秒后自动重试…</p>
            <div class="actions">
                <button onclick="window.webkit && window.webkit.messageHandlers.retryNow.postMessage(1)">立即重试</button>
                <button onclick="window.webkit && window.webkit.messageHandlers.openSettings.postMessage(1)">打开设置</button>
            </div>
            <div class="details">
                <p><strong>错误代码：</strong>\(code)</p>
                <p><strong>说明：</strong>\(safeDescription)</p>
            </div>
        </body>
        </html>
        """
        webView.loadHTMLString(html, baseURL: nil)
        suppressNextCommitReset = true

        retryTimer?.invalidate()
        retryTimer = Timer.scheduledTimer(withTimeInterval: nextDelay, repeats: false) { [weak self] _ in
            self?.loadFrame()
        }
    }

    private func showSettingsHint() {
        let html = """
        <!DOCTYPE html>
        <html lang="zh">
        <head><meta name="viewport" content="width=device-width, initial-scale=1.0">
        <style>
            body { background-color: #121212; color: #fff; font-family: -apple-system, sans-serif;
                   padding: 20px; text-align: center; }
            .actions { margin-top: 28px; }
            button { background: #2a2a2a; color: #fff; border: 1px solid #555; border-radius: 8px;
                     padding: 12px 24px; font-size: 16px; margin: 0 8px; }
        </style></head>
        <body><h2>还没有配置服务器地址</h2>
        <p>请填入 ImmichFrame 服务端地址。</p>
        <div class="actions">
            <button onclick="window.webkit && window.webkit.messageHandlers.openSettings.postMessage(1)">打开设置</button>
        </div></body></html>
        """
        webView.loadHTMLString(html, baseURL: nil)
        suppressNextCommitReset = true
    }

    // MARK: - 设置页

    @objc private func openSettings() {
        // 已有弹窗（设置页/警告框）时不重复弹出
        guard presentedViewController == nil else { return }
        retryTimer?.invalidate()
        retryTimer = nil
        heartbeatTimer?.invalidate()
        heartbeatTimer = nil
        loadTimeoutTimer?.invalidate()
        loadTimeoutTimer = nil
        let settings = SettingsViewController()
        settings.onSaved = { [weak self] in
            self?.loadFrame()
        }
        let nav = UINavigationController(rootViewController: settings)
        nav.modalPresentationStyle = .fullScreen
        present(nav, animated: true)
    }

    // MARK: - 相框化

    override var prefersStatusBarHidden: Bool { true }
    override var prefersHomeIndicatorAutoHidden: Bool { true }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        // 对齐安卓 FLAG_KEEP_SCREEN_ON：相框在前台时屏幕常亮
        UIApplication.shared.isIdleTimerDisabled = true
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        UIApplication.shared.isIdleTimerDisabled = false
    }
}

extension FrameViewController: WKScriptMessageHandler {
    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage
    ) {
        switch message.name {
        case "retryNow":
            loadFrame()
        case "openSettings":
            openSettings()
        default:
            break
        }
    }
}

extension FrameViewController: WKNavigationDelegate {

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        // 对齐安卓 WebViewClient：站外链接交给 Safari 打开
        if navigationAction.navigationType == .linkActivated,
           let targetURL = navigationAction.request.url,
           let baseString = Settings.serverURL,
           let base = URL(string: baseString),
           let targetHost = targetURL.host,
           targetHost != base.host {
            UIApplication.shared.open(targetURL)
            decisionHandler(.cancel)
            return
        }
        decisionHandler(.allow)
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationResponse: WKNavigationResponse,
        decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void
    ) {
        // 服务器刚启动时，反向代理常先回 5xx：这算“服务未就绪”，
        // 按导航失败走退避重试，而不是把网关的错误页当正常页面展示
        if navigationResponse.isForMainFrame,
           let http = navigationResponse.response as? HTTPURLResponse,
           http.statusCode >= 500 {
            decisionHandler(.cancel)
            handleLoadFailure(code: http.statusCode,
                              description: "服务器返回 HTTP \(http.statusCode)（可能还在启动中）")
            return
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        // 服务器已应答、页面开始渲染：导航层退避清零，超时看表作废。
        // 本地错误页（loadHTMLString）不算连通，跳过清零
        if suppressNextCommitReset {
            suppressNextCommitReset = false
            return
        }
        consecutiveFailures = 0
        loadTimeoutTimer?.invalidate()
        loadTimeoutTimer = nil
        pageLoadedOK = true
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        let nsError = error as NSError
        // 新导航接管旧导航产生的取消错误：静默忽略，避免覆盖正在进行的加载
        if nsError.code == NSURLErrorCancelled { return }
        handleLoadFailure(code: nsError.code, description: nsError.localizedDescription)
    }

    func webView(
        _ webView: WKWebView,
        didFailProvisionalNavigation navigation: WKNavigation!,
        withError error: Error
    ) {
        let nsError = error as NSError
        if nsError.code == NSURLErrorCancelled { return }
        handleLoadFailure(code: nsError.code, description: nsError.localizedDescription)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        // 老设备内存紧张导致网页内容进程被系统回收：短暂等待后自动重载，防白屏卡死
        retryTimer?.invalidate()
        retryTimer = Timer.scheduledTimer(withTimeInterval: 3.0, repeats: false) { [weak self] _ in
            self?.loadFrame()
        }
    }
}
