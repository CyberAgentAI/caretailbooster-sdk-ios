import SwiftUI
import XCTest
@testable import CaRetailBoosterSDK

@MainActor
final class BannerImpressionTests: XCTestCase {
    private var window: UIWindow!

    override func setUp() async throws {
        URLProtocol.registerClass(StubAdServer.self)
        StubAdServer.reset()
        window = UIWindow(frame: CGRect(x: 0, y: 0, width: 375, height: 667))
        window.isHidden = false
    }

    override func tearDown() async throws {
        window.rootViewController = nil
        window.isHidden = true
        window = nil
        URLProtocol.unregisterClass(StubAdServer.self)
    }

    func testImpressionIsSentWhenShownRightAfterFetch() async {
        await showBanner(afterPageLoaded: false)

        await waitForImpression()
        XCTAssertEqual(StubAdServer.impressions, ["banner-1"])
    }

    func testImpressionIsSentWhenShownAfterPageLoaded() async {
        await showBanner(afterPageLoaded: true)

        await waitForImpression()
        XCTAssertEqual(StubAdServer.impressions, ["banner-1"])
    }

    func testImpressionIsNotSentAgainWhenShownAgain() async {
        await showBanner(afterPageLoaded: true)
        await waitForImpression()
        let shown = window.rootViewController

        window.rootViewController = UIViewController()
        await sleep(0.5)
        window.rootViewController = shown
        await sleep(2.5)

        XCTAssertEqual(StubAdServer.impressions, ["banner-1"])
    }

    func testImpressionIsNotSentWhenPageFailedToLoad() async {
        StubAdServer.setWebViewURL("http://localhost:59999/")
        await showBanner(afterPageLoaded: true)
        await sleep(2.5)

        XCTAssertEqual(StubAdServer.impressions, [])
    }

    // MARK: - Helpers

    private func showBanner(afterPageLoaded: Bool) async {
        let adVm = AdViewModel(mediaId: "m", userId: "u", crypto: "c", tagGroupId: "t", runMode: .local)
        await adVm.fetchAdsWithUIUpdate()
        XCTAssertEqual(adVm.bannerAds.count, 1)
        guard let banner = adVm.bannerAds.first else { return }

        if afterPageLoaded {
            // 表示前に読み込みが始まっていれば、終わるまで待つ
            // （最初のWebViewはプロセスの起動に時間がかかるため、上限を長めにとる）
            let webView = adVm.getOrCreateBannerVM(for: banner).webView
            let deadline = Date().addingTimeInterval(30)
            while webView.isLoading, Date() < deadline {
                await sleep(0.1)
            }
            XCTAssertFalse(webView.isLoading)
            await sleep(0.5)
        }

        window.rootViewController = UIHostingController(rootView: BannerAd(ad: banner).environmentObject(adVm))
    }

    private func waitForImpression() async {
        let deadline = Date().addingTimeInterval(15)
        while StubAdServer.impressions.isEmpty, Date() < deadline {
            await sleep(0.1)
        }
        // 二重に送られないことも確認する
        await sleep(1.5)
    }

    private func sleep(_ seconds: Double) async {
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }
}

/// 広告取得とインプレッション送信を受けるスタブ
private final class StubAdServer: URLProtocol {
    private static let lock = NSLock()
    private static let bannerPage = "data:text/html,%3Chtml%3E%3Chead%3E%3C/head%3E%3Cbody%3Ebanner%3C/body%3E%3C/html%3E"
    nonisolated(unsafe) private static var received: [String] = []
    nonisolated(unsafe) private static var webViewURL = bannerPage

    static var impressions: [String] {
        lock.withLock { received }
    }

    static func reset() {
        lock.withLock {
            received = []
            webViewURL = bannerPage
        }
    }

    static func setWebViewURL(_ url: String) {
        lock.withLock { webViewURL = url }
    }

    override class func canInit(with request: URLRequest) -> Bool {
        ["localhost", "stub.test"].contains(request.url?.host)
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let url = request.url!
        var body = Data("{}".utf8)
        if url.path == "/imp" {
            let param = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first?.value ?? ""
            Self.lock.withLock { Self.received.append(param) }
        } else {
            let webViewURL = Self.lock.withLock { Self.webViewURL }
            body = Data("""
            {"ad_type":"BANNER","tag_group":{"length":1},"ads":[{"ad_id":1,"index":1,"tag_id":"t_1",
            "width":320,"height":100,"imp_url":"http://stub.test/imp","param":"banner-1",
            "webview_url":"\(webViewURL)"}]}
            """.utf8)
        }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
