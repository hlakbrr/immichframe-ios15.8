import Foundation

/// 对齐安卓版 SharedPreferences：webview_url / authSecret
enum Settings {
    private static let defaults = UserDefaults.standard
    private static let urlKey = "webview_url"
    private static let secretKey = "authSecret"

    static var serverURL: String? {
        let raw = defaults.string(forKey: urlKey) ?? ""
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    static var authSecret: String? {
        let raw = defaults.string(forKey: secretKey) ?? ""
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    static func save(url: String, secret: String) {
        var trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()
        // 用户漏写协议头时自动补 http://
        if !trimmed.isEmpty && !lower.hasPrefix("http://") && !lower.hasPrefix("https://") {
            trimmed = "http://" + trimmed
        }
        defaults.set(trimmed, forKey: urlKey)
        defaults.set(secret.trimmingCharacters(in: .whitespacesAndNewlines), forKey: secretKey)
    }

    /// 安卓版行为：地址后追加 ?authsecret=xxx
    static func authenticatedURL() -> URL? {
        guard var urlString = serverURL else { return nil }
        if let secret = authSecret, var components = URLComponents(string: urlString) {
            var items = components.queryItems ?? []
            items.append(URLQueryItem(name: "authsecret", value: secret))
            components.queryItems = items
            if let withAuth = components.url?.absoluteString {
                urlString = withAuth
            }
        }
        return URL(string: urlString)
    }
}
