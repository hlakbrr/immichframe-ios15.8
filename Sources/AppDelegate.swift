import UIKit

@main
final class AppDelegate: UIResponder, UIApplicationDelegate {

    var window: UIWindow?
    static weak var frameVC: FrameViewController?

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        let window = UIWindow(frame: UIScreen.main.bounds)
        let nav = UINavigationController(rootViewController: FrameViewController())
        nav.setNavigationBarHidden(true, animated: false)
        window.rootViewController = nav
        window.backgroundColor = .black
        window.makeKeyAndVisible()
        self.window = window
        return true
    }

    func application(
        _ app: UIApplication,
        open url: URL,
        options: [UIApplication.OpenURLOptionsKey: Any] = [:]
    ) -> Bool {
        Self.handleDeepLink(url)
        return true
    }

    /// 看门狗通过 uiopen immichframe://open 拉起（对齐安卓深链）
    static func handleDeepLink(_ url: URL) {
        guard url.scheme?.lowercased() == "immichframe" else { return }
        frameVC?.handleDeepLink()
    }
}
