import SwiftUI
import WebKit

/// 画面の近くにある間だけWebViewを持つ、リワード広告用のビュー。
/// WKWebViewは1つごとに別プロセスでメモリを使うため、件数が多くても同時に持つ数を抑える。
@available(iOS 13.0, *)
struct RewardWebView: UIViewRepresentable {
    let ad: Reward
    let adVm: AdViewModel

    func makeUIView(context: Context) -> RewardWebViewContainer {
        RewardWebViewContainer(ad: ad, adVm: adVm)
    }

    func updateUIView(_ uiView: RewardWebViewContainer, context: Context) {
    }

    static func dismantleUIView(_ uiView: RewardWebViewContainer, coordinator: ()) {
        uiView.tearDown()
    }
}

/// 広告の位置から、WebViewを持つべきかを決める
enum WebViewRetention {
    /// 表示領域の外側、この倍率の距離に入ったら読み込む
    static let loadMargin: CGFloat = 0.5
    /// 表示領域の外側、この倍率の距離を超えたら解放する。
    /// 境界付近で作成と解放を繰り返さないよう、loadMarginより広くする。
    static let releaseMargin: CGFloat = 1.0
    /// 1秒あたり、表示領域のこの倍率より速いスクロール中は新しく読み込まない。
    /// 通り過ぎるだけの広告のためにWebViewを作らないようにする。
    static let maxLoadingSpeed: CGFloat = 2.0
    /// 速いスクロールで見送ったあと、再判定するまでの秒数
    static let recheckInterval: TimeInterval = 0.1

    static func isScrollingFast(
        from previous: CGPoint,
        to current: CGPoint,
        elapsed: TimeInterval,
        viewport: CGSize
    ) -> Bool {
        guard elapsed > 0 else { return false }
        let limit = maxLoadingSpeed * CGFloat(elapsed)
        return abs(current.x - previous.x) > viewport.width * limit
            || abs(current.y - previous.y) > viewport.height * limit
    }

    static func shouldHoldWebView(itemFrame: CGRect, viewport: CGRect, isHolding: Bool) -> Bool {
        let margin = isHolding ? releaseMargin : loadMargin
        return viewport
            .insetBy(dx: -viewport.width * margin, dy: -viewport.height * margin)
            .intersects(itemFrame)
    }
}

@available(iOS 13.0, *)
final class RewardWebViewContainer: UIView {
    private let ad: Reward
    private let adVm: AdViewModel

    private var webViewVM: BaseWebViewVM?
    // WebViewのdelegateは弱参照なので、ここで保持する
    private var coordinator: SwiftUIWebView.Coordinator?

    private weak var scrollView: UIScrollView?
    private var observations: [NSKeyValueObservation] = []
    private var isUpdateScheduled = false
    private var isTornDown = false
    private var positions: [(offset: CGPoint, time: TimeInterval)] = []

    init(ad: Reward, adVm: AdViewModel) {
        self.ad = ad
        self.adVm = adVm
        super.init(frame: .zero)
        backgroundColor = .clear
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        // モーダル表示中などで一時的に画面から外れても、WebViewは保持する
        guard window != nil else { return }
        observeEnclosingScrollView()
        scheduleUpdate()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        webViewVM?.webView.frame = bounds
        scheduleUpdate()
    }

    func tearDown() {
        isTornDown = true
        observations.removeAll()
        releaseWebView()
    }

    // MARK: - 位置の監視

    private func observeEnclosingScrollView() {
        let enclosing = sequence(first: superview, next: { $0?.superview })
            .lazy.compactMap { $0 as? UIScrollView }.first
        guard enclosing !== scrollView || observations.isEmpty else { return }

        scrollView = enclosing
        positions.removeAll()
        observations.removeAll()
        guard let enclosing else { return }

        observations = [
            enclosing.observe(\.contentOffset) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.scheduleUpdate() }
            },
            enclosing.observe(\.contentSize) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.scheduleUpdate() }
            },
            enclosing.observe(\.bounds) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.scheduleUpdate() }
            }
        ]
    }

    /// レイアウト途中の位置で判定しないよう、次のループでまとめて1回だけ判定する
    private func scheduleUpdate() {
        guard !isUpdateScheduled, !isTornDown else { return }
        isUpdateScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.isUpdateScheduled = false
            self.updateWebViewRetention()
        }
    }

    private func updateWebViewRetention() {
        guard !isTornDown, window != nil, !bounds.isEmpty else { return }

        // スクロールビューの中にない場合は、常に表示対象とみなす
        guard let scrollView else {
            holdWebView()
            return
        }
        guard !scrollView.bounds.isEmpty else { return }

        let shouldHold = WebViewRetention.shouldHoldWebView(
            itemFrame: convert(bounds, to: scrollView),
            viewport: scrollView.bounds,
            isHolding: webViewVM != nil
        )
        let isScrollingFast = updateScrollSpeed(of: scrollView)
        if !shouldHold {
            releaseWebView()
        } else if webViewVM == nil, isScrollingFast {
            // スクロールが止まると通知が来なくなるため、時間を置いて判定し直す
            DispatchQueue.main.asyncAfter(deadline: .now() + WebViewRetention.recheckInterval) { [weak self] in
                self?.scheduleUpdate()
            }
        } else {
            holdWebView()
        }
    }

    private func updateScrollSpeed(of scrollView: UIScrollView) -> Bool {
        let now = CACurrentMediaTime()
        positions.append((offset: scrollView.contentOffset, time: now))
        // 直前の1回だけと比べると、コマの間に判定したとき停止と誤認するため、一定時間前の位置と比べる
        while positions.count > 1, now - positions[1].time >= WebViewRetention.recheckInterval {
            positions.removeFirst()
        }
        let base = positions[0]
        return WebViewRetention.isScrollingFast(
            from: base.offset,
            to: scrollView.contentOffset,
            elapsed: now - base.time,
            viewport: scrollView.bounds.size
        )
    }

    // MARK: - WebViewの作成と解放

    private func holdWebView() {
        guard webViewVM == nil else { return }

        let vm = BaseWebViewVM(ad: ad, rewardVm: adVm)
        let coordinator = SwiftUIWebView.Coordinator(viewModel: vm)
        SwiftUIWebView.configure(vm.webView, coordinator: coordinator)

        webViewVM = vm
        self.coordinator = coordinator

        vm.webView.frame = bounds
        addSubview(vm.webView)

        vm.enableImpTracking(adType: .REWARD)
        vm.loadWebPageOnce(webResource: ad.webview_url.contents)
    }

    private func releaseWebView() {
        guard let vm = webViewVM else { return }
        vm.stopTracking()
        vm.webView.stopLoading()
        vm.webView.removeFromSuperview()
        webViewVM = nil
        coordinator = nil
    }
}
