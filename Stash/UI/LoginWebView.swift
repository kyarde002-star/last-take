import SwiftUI
import WebKit

/// In-app sign-in, as the Android `SpotifyLoginWebView` / `YouTubeLoginWebView` do: the listener
/// signs in on the service's own page, and the session cookie it sets is captured.
/// Each sign-in uses a fresh, non-persistent web store, so nothing lingers in a shared jar.
struct LoginWebView: UIViewRepresentable {
    enum Service {
        case spotify, youtube

        var startURL: URL {
            switch self {
            case .spotify: return URL(string: "https://accounts.spotify.com/login?continue=https%3A%2F%2Fopen.spotify.com%2F")!
            case .youtube: return URL(string: "https://m.youtube.com/")!
            }
        }
    }

    let service: Service
    /// Spotify: the `sp_dc` value. YouTube: a full `name=value; …` cookie header for youtube.com.
    let onCaptured: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let web = WKWebView(frame: .zero, configuration: config)
        web.navigationDelegate = context.coordinator
        // Mobile Safari's own UA: Google refuses sign-in from agents it reads as embedded.
        web.customUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_3 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.3 Mobile/15E148 Safari/604.1"
        web.load(URLRequest(url: service.startURL))
        context.coordinator.startPolling(web)
        return web
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    static func dismantleUIView(_ uiView: WKWebView, coordinator: Coordinator) { coordinator.stop() }

    final class Coordinator: NSObject, WKNavigationDelegate {
        let parent: LoginWebView
        private var timer: Timer?
        private var done = false

        init(_ parent: LoginWebView) { self.parent = parent }

        func startPolling(_ web: WKWebView) {
            timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self, weak web] _ in
                guard let web else { return }
                self?.check(web)
            }
        }

        func stop() { timer?.invalidate(); timer = nil }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { check(webView) }

        private func check(_ web: WKWebView) {
            guard !done else { return }
            web.configuration.websiteDataStore.httpCookieStore.getAllCookies { [weak self] cookies in
                guard let self, !self.done else { return }
                switch self.parent.service {
                case .spotify:
                    if let spDc = cookies.first(where: { $0.name == "sp_dc" && $0.domain.hasSuffix("spotify.com") })?.value, !spDc.isEmpty {
                        self.finish(spDc)
                    }
                case .youtube:
                    let yt = cookies.filter { $0.domain.hasSuffix("youtube.com") }
                    let names = Set(yt.map(\.name))
                    guard (names.contains("SAPISID") || names.contains("__Secure-3PAPISID")), names.contains("LOGIN_INFO") else { return }
                    var seen = Set<String>()
                    let header = yt.filter { seen.insert($0.name).inserted }.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
                    self.finish(header)
                }
            }
        }

        private func finish(_ value: String) {
            done = true
            stop()
            DispatchQueue.main.async { self.parent.onCaptured(value) }
        }
    }
}
