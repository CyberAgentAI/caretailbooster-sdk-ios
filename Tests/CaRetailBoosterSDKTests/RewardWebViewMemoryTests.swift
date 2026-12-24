import SwiftUI
import WebKit
import XCTest
@testable import CaRetailBoosterSDK

@MainActor
final class RewardWebViewMemoryTests: XCTestCase {
    private var window: UIWindow!

    override func setUp() async throws {
        window = UIWindow(frame: CGRect(x: 0, y: 0, width: 375, height: 667))
        window.isHidden = false
    }

    override func tearDown() async throws {
        window.rootViewController = nil
        window.isHidden = true
        window = nil
    }

    // MARK: - WebViewの数

    func testOnlyAdsNearViewportHaveWebViewsAtStart() async {
        let scrollView = await showAds(count: 30)

        XCTAssertTrue(hasWebView(ad: 1, in: scrollView))
        XCTAssertTrue(hasWebView(ad: 2, in: scrollView))
        XCTAssertLessThanOrEqual(webViews(in: scrollView).count, 5)
    }

    func testWebViewsStayBoundedWhileScrollingThroughAllAds() async {
        let scrollView = await showAds(count: 30)

        for ad in 1...30 {
            await scroll(scrollView, toAd: ad)
            XCTAssertTrue(hasWebView(ad: ad, in: scrollView), "ad \(ad) has no WebView while visible")
            XCTAssertLessThanOrEqual(webViews(in: scrollView).count, 8, "too many WebViews at ad \(ad)")
        }
    }

    func testAdsPassedByFastScrollDoNotCreateWebViews() async {
        let scrollView = await showAds(count: 30)
        // 解放済みのアドレスが再利用されて数え漏れないよう、作られたWebViewを保持しておく
        var created = webViews(in: scrollView)
        let maxX = scrollView.contentSize.width - scrollView.bounds.width

        // 1フレームに約40pt = 約2400pt/秒で最後まで流す
        while scrollView.contentOffset.x < maxX {
            scrollView.contentOffset.x = min(scrollView.contentOffset.x + 40, maxX)
            try? await Task.sleep(nanoseconds: 16_000_000)
            for webView in webViews(in: scrollView) where !created.contains(where: { $0 === webView }) {
                created.append(webView)
            }
        }
        await settle(0.5)

        XCTAssertTrue(hasWebView(ad: 30, in: scrollView))
        XCTAssertLessThanOrEqual(created.count, 10)
    }

    func testWebViewsReleasedByScrollAreDeallocated() async {
        let scrollView = await showAds(count: 30)
        let created = WeakWebViews([])

        for ad in 1...30 {
            await scroll(scrollView, toAd: ad)
            created.add(webViews(in: scrollView))
        }
        await waitUntil { created.aliveCount <= 8 }

        XCTAssertLessThanOrEqual(created.aliveCount, 8)
    }

    func testReleasedAdGetsWebViewAgainWhenScrolledBack() async {
        let scrollView = await showAds(count: 30)
        await scroll(scrollView, toAd: 30)
        XCTAssertFalse(hasWebView(ad: 1, in: scrollView))

        await scroll(scrollView, toAd: 1)
        XCTAssertTrue(hasWebView(ad: 1, in: scrollView))
    }

    func testSmallScrollDoesNotRecreateWebView() async {
        let scrollView = await showAds(count: 30)
        let before = webViews(in: scrollView).min { x($0, in: scrollView) < x($1, in: scrollView) }

        await scroll(scrollView, toAd: 3)
        await scroll(scrollView, toAd: 1)

        let after = webViews(in: scrollView).min { x($0, in: scrollView) < x($1, in: scrollView) }
        XCTAssertNotNil(before)
        XCTAssertTrue(before === after)
    }

    func testAdOutsideScrollViewGetsWebView() async {
        let adVm = makeAdViewModel()
        window.rootViewController = UIHostingController(
            rootView: RewardAd(ad: makeReward(id: 1)).environmentObject(adVm)
        )
        await settle()

        XCTAssertEqual(webViews(in: window).count, 1)
    }

    // MARK: - 解放

    func testWebViewIsReleasedAfterRemovedFromScreen() async {
        let adVm = makeAdViewModel()
        weak var weakVm: BaseWebViewVM?
        weak var weakWebView: WKWebView?
        let host = UIHostingController(rootView: AnyView(EmptyView()))
        window.rootViewController = host

        autoreleasepool {
            let vm = BaseWebViewVM(ad: makeReward(id: 1), rewardVm: adVm)
            weakVm = vm
            weakWebView = vm.webView
            host.rootView = AnyView(SwiftUIWebView(viewModel: vm))
            host.view.layoutIfNeeded()
        }
        await settle()
        XCTAssertNotNil(weakWebView?.window)

        host.rootView = AnyView(EmptyView())
        await settle()
        // SwiftUIは直前のビューを次の更新まで保持するため、もう一度更新する
        host.rootView = AnyView(Text(""))
        await waitUntil { weakWebView == nil && weakVm == nil }

        XCTAssertNil(weakVm)
        XCTAssertNil(weakWebView)
    }

    func testRewardWebViewsAreReleasedAfterRemovedFromScreen() async {
        let scrollView = await showAds(count: 5)
        let released = WeakWebViews(webViews(in: scrollView))
        XCTAssertGreaterThan(released.aliveCount, 0)

        (window.rootViewController as? UIHostingController<AnyView>)?.rootView = AnyView(EmptyView())
        await waitUntil { released.aliveCount == 0 }

        XCTAssertEqual(released.aliveCount, 0)
    }

    func testWebViewVMDoesNotRetainAdViewModel() {
        var adVm: AdViewModel? = makeAdViewModel()
        weak var weakAdVm = adVm
        let vm = BaseWebViewVM(ad: makeReward(id: 1), rewardVm: adVm!)

        adVm = nil

        XCTAssertNil(weakAdVm)
        XCTAssertNotNil(vm)
    }

    // MARK: - インプレッション

    func testImpressionIsNotMarkedForAdNeverSeen() async {
        let adVm = makeAdViewModel()
        _ = await showAds(count: 30, adVm: adVm)

        XCTAssertFalse(adVm.hasImpressionBeenSent(for: 30))
    }

    func testImpressionIsMarkedOnlyAfterVisibleForOneSecond() async {
        let adVm = makeAdViewModel()
        _ = await showAds(count: 30, adVm: adVm)
        XCTAssertFalse(adVm.hasImpressionBeenSent(for: 1))

        await waitUntil(timeout: 15) { adVm.hasImpressionBeenSent(for: 1) }

        XCTAssertTrue(adVm.hasImpressionBeenSent(for: 1))
        XCTAssertFalse(adVm.hasImpressionBeenSent(for: 4))
    }

    func testAdSeenAfterRefetchIsMarked() async {
        let adVm = makeAdViewModel()
        _ = await showAds(count: 30, adVm: adVm, generation: "a")
        // 再取得: 同じad_idで、paramとidだけが変わる
        let scrollView = await showAds(count: 30, adVm: adVm, generation: "b")

        await scroll(scrollView, toAd: 10)
        await waitUntil(timeout: 15) { adVm.hasImpressionBeenSent(for: 10) }

        XCTAssertTrue(adVm.hasImpressionBeenSent(for: 10))
        XCTAssertFalse(adVm.hasImpressionBeenSent(for: 20))
    }

    // MARK: - Helpers

    private let itemWidth: CGFloat = 173
    private let spacing: CGFloat = 8

    private func makeAdViewModel() -> AdViewModel {
        AdViewModel(mediaId: "m", userId: "u", crypto: "c", tagGroupId: "t", runMode: .local)
    }

    private func makeReward(id: Int, generation: String = "a") -> Reward {
        let page = "data:text/html,<html><head></head><body>\(id)</body></html>"
            .addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed)!
        return Reward(
            ad_id: id, index: id, tag_id: "t_\(id)", format_type: "VIDEO", video_type: "STANDARD",
            is_granted: false,
            webview_url: AdWebViewUrl(contents: page, getting: "", interruption: ""),
            // 誰も待ち受けていないポート
            imp_url: "http://127.0.0.1:9/imp", view_url: "", param: "\(id)-\(generation)"
        )
    }

    /// Flutterプラグインと同じく、ScrollView + HStack に並べて表示する
    private func showAds(count: Int, adVm: AdViewModel? = nil, generation: String = "a") async -> UIScrollView {
        let adVm = adVm ?? makeAdViewModel()
        let ads = (1...count).map { id in
            AnyView(
                RewardAd(ad: makeReward(id: id, generation: generation))
                    .environmentObject(adVm)
                    .id("reward_\(id)_\(generation)")
            )
        }
        let root = AnyView(
            ScrollView(.horizontal) {
                HStack(spacing: spacing) {
                    ForEach(0..<ads.count, id: \.self) { ads[$0] }
                }
            }
        )
        if let host = window.rootViewController as? UIHostingController<AnyView> {
            host.rootView = root
        } else {
            window.rootViewController = UIHostingController(rootView: root)
        }
        await settle()
        return descendants(of: window).compactMap { $0 as? UIScrollView }
            .first { !($0.superview is WKWebView) && $0.contentSize.width > 0 }!
    }

    private func scroll(_ scrollView: UIScrollView, toAd ad: Int) async {
        let maxX = scrollView.contentSize.width - scrollView.bounds.width
        scrollView.contentOffset.x = min(CGFloat(ad - 1) * (itemWidth + spacing), maxX)
        await settle(0.3)
    }

    private func x(_ view: UIView, in scrollView: UIScrollView) -> CGFloat {
        view.convert(view.bounds, to: scrollView).minX
    }

    private func hasWebView(ad: Int, in scrollView: UIScrollView) -> Bool {
        let expected = CGFloat(ad - 1) * (itemWidth + spacing)
        return webViews(in: scrollView).contains { abs(x($0, in: scrollView) - expected) < 2 }
    }

    private func webViews(in view: UIView) -> [WKWebView] {
        descendants(of: view).compactMap { $0 as? WKWebView }
    }

    private func descendants(of view: UIView) -> [UIView] {
        view.subviews.flatMap { [$0] + descendants(of: $0) }
    }

    private func settle(_ seconds: Double = 0.3) async {
        window.layoutIfNeeded()
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }

    private func waitUntil(timeout: TimeInterval = 5, _ condition: () -> Bool) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
    }
}

@MainActor
private final class WeakWebViews {
    private let table = NSHashTable<WKWebView>.weakObjects()

    init(_ webViews: [WKWebView]) {
        add(webViews)
    }

    func add(_ webViews: [WKWebView]) {
        webViews.forEach(table.add)
    }

    var aliveCount: Int { table.allObjects.count }
}
