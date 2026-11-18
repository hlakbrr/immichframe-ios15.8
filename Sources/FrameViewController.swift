import UIKit
import WebKit

/// 对齐安卓 MainActivity 的 WebView 模式（useWebView=true，安卓默认值）：
/// 全屏 WKWebView 加载 ImmichFrame 服务端网页，黑底、常亮、断线报错页 + 5 秒重试。
final class FrameViewController: UIViewController {

    private var webView: WKWebView!
    private var retryTimer: Timer?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        AppDelegate.frameVC = self

        let configuration = WKWebViewConfiguration()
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

    /// 看门狗 uiopen 拉起时调用：已配置则重载页面（NAS 恢复后自动回到相框）
    func handleDeepLink() {
        if Settings.serverURL == nil {
            openSettings()
        } else {
            loadFrame()
        }
    }

    func loadFrame() {
        retryTimer?.invalidate()
        retryTimer = nil

        guard let url = Settings.authenticatedURL() else {
            showSettingsHint()
            return
        }

        let request = URLRequest(url: url,
                                 cachePolicy: .reloadIgnoringLocalCacheData,
                                 timeoutInterval: 15)
        webView.load(request)
    }

    // MARK: - 错误处理（对齐安卓 error_page.html + 5 秒自动重试）

    private func handleLoadFailure(code: Int, description: String) {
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
        </style></head>
        <body>
            <h2>连不上服务器</h2>
            <p>无法加载相框页面。请检查 NAS 是否开机、ImmichFrame 服务端是否在运行。</p>
            <p>5 秒后自动重试…</p>
            <div class="details">
                <p><strong>错误代码：</strong>\(code)</p>
                <p><strong>说明：</strong>\(safeDescription)</p>
            </div>
        </body>
        </html>
        """
        webView.loadHTMLString(html, baseURL: nil)

        retryTimer?.invalidate()
        retryTimer = Timer.scheduledTimer(withTimeInterval: 5.0, repeats: false) { [weak self] _ in
            self?.loadFrame()
        }
    }

    private func showSettingsHint() {
        let html = """
        <!DOCTYPE html>
        <html lang="zh">
        <head><meta name="viewport" content="width=device-width, initial-scale=1.0">
        <style>body { background-color: #121212; color: #fff; font-family: -apple-system, sans-serif;
        padding: 20px; text-align: center; }</style></head>
        <body><h2>还没有配置服务器地址</h2><p>请填入 ImmichFrame 服务端地址。</p></body></html>
        """
        webView.loadHTMLString(html, baseURL: nil)
    }

    // MARK: - 设置页

    @objc private func openSettings() {
        retryTimer?.invalidate()
        retryTimer = nil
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

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        let nsError = error as NSError
        handleLoadFailure(code: nsError.code, description: nsError.localizedDescription)
    }

    func webView(
        _ webView: WKWebView,
        didFailProvisionalNavigation navigation: WKNavigation!,
        withError error: Error
    ) {
        let nsError = error as NSError
        handleLoadFailure(code: nsError.code, description: nsError.localizedDescription)
    }
}
