import SwiftUI
import WebKit
import AVFoundation
import Security

@main
struct SongjianApp: App {
    var body: some Scene {
        WindowGroup {
            ZStack {
                Color(red: 246/255, green: 245/255, blue: 238/255).ignoresSafeArea()
                PlayerView()
            }
        }
    }
}

private enum Vault {
    static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: Bundle.main.bundleIdentifier! + ".session",
         kSecAttrAccount as String: "music"]
    }

    static func read() throws -> String {
        var q = query
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var value: CFTypeRef?
        let result = SecItemCopyMatching(q as CFDictionary, &value)
        if result == errSecItemNotFound { return "" }
        guard result == errSecSuccess, let data = value as? Data else { throw Failure.storage }
        return String(decoding: data, as: UTF8.self)
    }

    static func save(_ raw: String) throws {
        let q = query
        if raw.isEmpty {
            let result = SecItemDelete(q as CFDictionary)
            guard result == errSecSuccess || result == errSecItemNotFound else { throw Failure.storage }
            return
        }
        let fields: [String: Any] = [
            kSecValueData as String: Data(raw.utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        var result = SecItemUpdate(q as CFDictionary, fields as CFDictionary)
        if result == errSecItemNotFound {
            result = SecItemAdd(q.merging(fields) { _, new in new } as CFDictionary, nil)
        }
        guard result == errSecSuccess else { throw Failure.storage }
    }
}

private enum Failure: Error { case storage, request }

private final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

private struct PlayerView: UIViewRepresentable {
    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        configuration.allowsInlineMediaPlayback = true
        configuration.mediaTypesRequiringUserActionForPlayback = []
        configuration.userContentController.addScriptMessageHandler(context.coordinator, contentWorld: .page, name: "songjian")
        let web = WKWebView(frame: .zero, configuration: configuration)
        web.navigationDelegate = context.coordinator
        web.isOpaque = false
        web.backgroundColor = .clear
        web.scrollView.backgroundColor = .clear
        web.scrollView.contentInsetAdjustmentBehavior = .never
        web.scrollView.bounces = false
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
        context.coordinator.load(web)
        return web
    }

    func updateUIView(_ view: WKWebView, context: Context) {}

    static func dismantleUIView(_ view: WKWebView, coordinator: Coordinator) {
        view.configuration.userContentController.removeScriptMessageHandler(forName: "songjian", contentWorld: .page)
        view.navigationDelegate = nil
    }

    @MainActor final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandlerWithReply {
        private let sound = SoundEngine()
        let home = Bundle.main.url(forResource: "index", withExtension: "html")!
        private var storeURL: URL?
        private let session = URLSession(configuration: .ephemeral)

        func load(_ web: WKWebView) {
            web.loadFileURL(home, allowingReadAccessTo: home)
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            load(webView)
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            let local = action.targetFrame?.isMainFrame == true && action.request.url == home
            decisionHandler(local ? .allow : .cancel)
        }

        @MainActor
        func userContentController(_ userContentController: WKUserContentController,
                                   didReceive message: WKScriptMessage,
                                   replyHandler: @escaping (Any?, String?) -> Void) {
            guard message.frameInfo.isMainFrame, message.frameInfo.request.url == home,
                  let args = message.body as? [String: String] else {
                replyHandler(nil, "仅允许应用内页面访问")
                return
            }
            Task { @MainActor in
                do {
                    switch args["action"] {
                    case "read":
                        replyHandler(try Vault.read(), nil)
                    case "save":
                        guard let raw = args["raw"], raw.utf8.count < 4096 else { throw Failure.storage }
                        try Vault.save(raw)
                        replyHandler(true, nil)
                    case "sleep", "begin", "append", "finish", "abort", "remove", "load", "play", "pause", "seek", "rate":
                        replyHandler(try self.sound.command(args, web: message.webView), nil)
                    case "api":
                        let data = try await self.request(args)
                        replyHandler(String(decoding: data, as: UTF8.self), nil)
                    case "version":
                        let version = try await self.lookup()
                        replyHandler(version, nil)
                    case "store":
                        guard let url = self.storeURL else { throw Failure.request }
                        UIApplication.shared.open(url, options: [:]) { ok in
                            replyHandler(ok, ok ? nil : "无法打开 App Store")
                        }
                    default: throw Failure.request
                    }
                } catch { replyHandler(nil, "操作未完成") }
            }
        }

        private func request(_ args: [String: String]) async throws -> Data {
            let routes = ["login":"POST","register":"POST","me":"GET","library":"PUT",
                          "profile":"PUT","password":"PUT","logout":"POST"]
            guard let path = args["path"], let method = routes[path], method == args["method"],
                  let url = URL(string: "https://music.zhiqiyf.com/music/" + path) else { throw Failure.request }
            var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12)
            req.httpMethod = method
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            if let token = args["token"], !token.isEmpty {
                req.setValue(token, forHTTPHeaderField: "X-Music-Token")
            }
            if method != "GET", let body = args["body"] { req.httpBody = Data(body.utf8) }
            let (data, response) = try await session.data(for: req, delegate: NoRedirect())
            guard let res = response as? HTTPURLResponse, (200..<300).contains(res.statusCode) else { throw Failure.request }
            return data
        }

        private struct Lookup: Decodable {
            struct Entry: Decodable { let bundleId: String; let version: String; let trackId: Int }
            let results: [Entry]
        }

        @MainActor private func lookup() async throws -> String {
            let id = Bundle.main.bundleIdentifier!
            guard let url = URL(string: "https://itunes.apple.com/lookup?country=cn&bundleId=" + id) else { throw Failure.request }
            let (data, _) = try await session.data(from: url)
            let result = try JSONDecoder().decode(Lookup.self, from: data)
            guard let item = result.results.first(where: { $0.bundleId == id }) else { return "" }
            storeURL = URL(string: "https://apps.apple.com/cn/app/id" + String(item.trackId))
            return item.version
        }
    }
}
